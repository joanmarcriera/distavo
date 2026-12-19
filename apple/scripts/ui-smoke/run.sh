#!/usr/bin/env bash
# run.sh: UI smoke check of the 1.25.0 windows (setup journey, what's new / tour, Show Me, transcript speaker naming,
# day board, launch rule) against a DEBUG build on an INVENTED test home. One line per check:
#   PASS <name>
#   FAIL <name>: <what was seen>
#   SKIP <name>: <why>          (a check that could not run; counted, not a failure)
# Exit status: 0 when nothing FAILed, 1 when something did, 2 on a setup problem (no build, no accessibility).
#
# usage: apple/scripts/ui-smoke/run.sh [-b <Distavo.app>] [-e "<editions>"] [check ...]
#   -b  a Debug build of the Direct edition (default: apple/build-ui/Build/Products/Debug/Distavo.app; build it with
#       cd apple && xcodegen generate && xcodebuild -project Distavo.xcodeproj -scheme Distavo -configuration Debug \
#         -derivedDataPath build-ui CODE_SIGNING_ALLOWED=NO build ; git checkout -- DistavoEmbedded/Package.resolved)
#   -e  extra editions for check k: paths are taken from UI_SMOKE_APPSTORE_APP / UI_SMOKE_SETAPP_APP (Debug builds of
#       the Distavo-AppStore / Distavo-Setapp schemes, same -derivedDataPath style); "appstore setapp" by default
#   check names: a b c d e f g h i j k (default: all); see the "check_" functions below for what each one asserts.
# Environment:
#   UI_SMOKE_ROOT   scratch folder for the app copies and the test homes (default: a new mktemp -d). It, and every
#                   DISTAVO_TEST_HOME the script uses, must lie inside a temp/scratch folder: the script refuses otherwise.
#                   It never touches ~/Library/Application Support/Distavo or ~/Documents/Distavo, never runs
#                   `open distavo://`, and stops only the processes it started, by pid.
# How it works: the Debug app is copied, given the bundle id uk.co.riera.distavo.uismoke (so accessibility tools address
# the copy, not an installed Distavo), re-signed ad hoc and launched with `open -n --env DISTAVO_TEST_HOME=...`; its
# windows are read and pressed through the accessibility API by pid (ax.swift: no mouse or keyboard events are posted).
# macOS asks for notification permission once for a new bundle id; the script never answers that prompt.
# Needs: xcodegen-built Debug app, python3, swiftc, and accessibility permission for the terminal that runs this.
# The windows open on screen (they are real windows); do not use the mouse in them while it runs (a few minutes).

set -u
HERE="$(cd "$(dirname "$0")" && pwd)"
REPO="$(cd "$HERE/../../.." && pwd)"
BASE_ID="uk.co.riera.distavo.uismoke"
APP_SRC="$REPO/apple/build-ui/Build/Products/Debug/Distavo.app"
EDITIONS="appstore setapp"
while getopts "b:e:" o; do case $o in b) APP_SRC="$OPTARG";; e) EDITIONS="$OPTARG";; *) sed -n 2,26p "$0"; exit 2;; esac; done
shift $((OPTIND - 1))
CHECKS="${*:-a b c d e f g h i j k}"

REAL_CFG="$HOME/Library/Application Support/Distavo/watcher-config.json"; M0="$(stat -f %m "$REAL_CFG" 2>/dev/null || echo none)"   # stat only: the file is never read
FAILS=0; PASSES=0; SKIPS=0; PID=""
pass() { echo "PASS $1${2:+ ($2)}"; PASSES=$((PASSES + 1)); }
fail() { echo "FAIL $1: $2"; FAILS=$((FAILS + 1)); }
skip() { echo "SKIP $1: $2"; SKIPS=$((SKIPS + 1)); }
die() { echo "SETUP $*" >&2; exit 2; }

# --- the temp/scratch guard -----------------------------------------------------------------------------------------
is_scratch() {   # $1 = path; true when its real path is under a temp/scratch folder and is not the real data
    local p; p="$(cd "$1" 2>/dev/null && pwd -P)" || return 1
    case "$p" in
        "$HOME"/Library/Application\ Support/Distavo*|"$HOME"/Documents/Distavo*) return 1 ;;
        /private/var/folders/*|/private/tmp/*|/tmp/*|/var/folders/*) return 0 ;;
    esac
    return 1
}
guard_home() { is_scratch "$1" || { echo "REFUSED: DISTAVO_TEST_HOME '$1' is not inside a temp/scratch folder" >&2; exit 2; }; }

ROOT="${UI_SMOKE_ROOT:-$(mktemp -d "${TMPDIR:-/tmp}/ui-smoke.XXXXXX")}"
case "$ROOT" in /private/var/folders/*|/var/folders/*|/private/tmp/*|/tmp/*) ;; *) echo "REFUSED: UI_SMOKE_ROOT '$ROOT' is not inside a temp/scratch folder" >&2; exit 2 ;; esac
mkdir -p "$ROOT"; ROOT="$(cd "$ROOT" && pwd -P)"
guard_home "$ROOT"
[ -d "$APP_SRC" ] || die "no Debug app at $APP_SRC (build it first, see the header)"

# --- tools -------------------------------------------------------------------------------------------------------------
AX="$ROOT/ax"
if [ ! -x "$AX" ]; then swiftc -O -o "$AX" "$HERE/ax.swift" 2>&1 | tail -3; fi
"$AX" trusted || die "the accessibility API is refused for this terminal (System Settings > Privacy & Security > Accessibility); nothing was run"

prepare_app() {   # $1 = name, $2 = source .app, $3 = bundle id; prints the copy's path
    local dir="$ROOT/apps/$1"; rm -rf "$dir"; mkdir -p "$dir"
    cp -R "$2" "$dir/Distavo.app" || die "cannot copy $2"
    /usr/libexec/PlistBuddy -c "Set CFBundleIdentifier $3" "$dir/Distavo.app/Contents/Info.plist" || die "no Info.plist"
    codesign -s - --force --deep "$dir/Distavo.app" >/dev/null 2>&1 || die "codesign failed"
    echo "$dir/Distavo.app"
}
APP="$(prepare_app direct "$APP_SRC" "$BASE_ID")"
DOMAINS="$BASE_ID"

# --- helpers -----------------------------------------------------------------------------------------------------------
HOMES="$ROOT/homes"; mkdir -p "$HOMES"
new_home() {   # $1 = name, $2 = config json (default {}), $3.. = make-home.py flags; prints the home; resets the defaults domain
    local home="$HOMES/$1"; rm -rf "$home"; mkdir -p "$home"
    guard_home "$home"
    local cj="${2-}"; [ -n "$cj" ] || cj='{}'
    python3 "$HERE/make-home.py" "$home" --config "$cj" "${@:3}" >/dev/null || die "make-home.py failed"
    echo "$home"
}
reset_defaults() {   # $1 = bundle id, $2 = "onboarded" | "fresh"
    defaults delete "$1" >/dev/null 2>&1
    [ "$2" = onboarded ] && defaults write "$1" distavo.didOnboard -bool true
    return 0
}
cfg() { echo "$1/Library/Application Support/Distavo/watcher-config.json"; }
sha() { shasum -a 256 "$1" | cut -d' ' -f1; }

launch() {   # $1 = app, $2 = home, rest = KEY=VALUE env; sets PID, waits for the process to exist
    local app="$1" home="$2"; shift 2
    guard_home "$home"
    local envs=(--env "DISTAVO_TEST_HOME=$home") kv
    for kv in "$@"; do envs+=(--env "$kv"); done
    open -n "${envs[@]}" "$app" || { fail launch "open failed"; return 1; }
    local i; PID=""
    for i in $(seq 1 40); do
        PID="$(pgrep -f "^$app/Contents/MacOS/" | head -1)"
        [ -n "$PID" ] && break
        sleep 0.5
    done
    [ -n "$PID" ] || { fail launch "no process for $app"; return 1; }
}
quit_app() {   # stop the process this script started, by pid, and confirm it ended
    [ -n "$PID" ] || return 0
    kill -TERM "$PID" 2>/dev/null
    local i
    for i in $(seq 1 20); do kill -0 "$PID" 2>/dev/null || { PID=""; return 0; }; sleep 0.5; done
    kill -KILL "$PID" 2>/dev/null; sleep 1
    if kill -0 "$PID" 2>/dev/null; then echo "WARN pid $PID did not end" >&2; fi
    PID=""
}
trap 'quit_app' EXIT

wait_until() {   # $1 = seconds, rest = a command; true as soon as it succeeds
    local t="$1" i; shift
    for i in $(seq 1 $((t * 2))); do "$@" && return 0; sleep 0.5; done
    return 1
}
ax_() { "$AX" "$PID" "$@"; }
has_window() { ax_ windows | grep -q "^$1"; }          # title starts with $1
win_frame() { ax_ windows | awk -F'\t' -v t="$1" 'index($1, t) == 1 { print $2; exit }'; }
texts_have() { ax_ texts "$1" | grep -qF -- "$2"; }      # window, text
box() { ax_ list "$1" AXCheckBox "$2" | head -1 | cut -f3; }   # window, label -> 0|1
press() { ax_ press "$1" "$2" "$3" >/dev/null; }        # window, role, label
# Frame "x,y,w,h" inside frame "X,Y,W,H" (a 2 pt tolerance).
inside() { awk -F'[,]' -v a="$1" -v b="$2" 'BEGIN { split(a, i, ","); split(b, o, ","); exit !(i[1] >= o[1] - 2 && i[2] >= o[2] - 2 && i[1] + i[3] <= o[1] + o[3] + 2 && i[2] + i[4] <= o[2] + o[4] + 2) }'; }
# Flatten a JSON file to sorted "dotted.key=json" lines.
flat() { python3 - "$1" <<'PY'
import json, sys
def walk(p, v):
    if isinstance(v, dict):
        for k in v: yield from walk(p + [k], v[k])
    else: yield ".".join(p) + "=" + json.dumps(v, sort_keys=True)
for line in sorted(walk([], json.load(open(sys.argv[1])))): print(line)
PY
}
setup_open() {   # waits for the "Set Up Distavo" window
    wait_until 20 has_window "Set Up Distavo"
}
ticked() { ax_ list "Set Up" AXCheckBox | awk -F'\t' '$3 == "1" { print $4 }' | sort | paste -sd, -; }

# ======================================================================================================================
# a. Setup, first run, nothing on: no row ticked, one preset marked recommended, Continue leaves the config byte-identical
check_a() {
    local home; home="$(new_home a '{}')"; reset_defaults "$BASE_ID" onboarded
    launch "$APP" "$home" DISTAVO_TEST_OPEN=setup DISTAVO_TEST_SETUP_FIRSTRUN=1 || return
    if ! setup_open; then fail a-setup-first-run "Set Up Distavo window did not open"; quit_app; return; fi
    local t; t="$(ticked)"
    [ -z "$t" ] && pass a1-nothing-ticked || fail a1-nothing-ticked "ticked: $t"
    local rec; rec="$(ax_ list "Set Up" AXButton ", recommended" | cut -f4)"
    [ "$(echo "$rec" | grep -c .)" = 1 ] && pass a2-one-recommended-preset || fail a2-one-recommended-preset "recommended buttons: '$rec'"
    local before after; before="$(sha "$(cfg "$home")")"
    press "Set Up" AXButton Continue
    wait_until 5 texts_have "Set Up" "Nothing was changed" && pass a3-continue-shows-nothing-changed || fail a3-continue-shows-nothing-changed "texts: $(ax_ texts 'Set Up' | head -3 | paste -sd'|' -)"
    after="$(sha "$(cfg "$home")")"
    [ "$before" = "$after" ] && pass a4-continue-config-byte-identical || fail a4-continue-config-byte-identical "sha $before -> $after"
    quit_app
}

# b. Setup, first run, voices + day board + vault on: ticked; unticking Voices survives Lightweight; Continue changes only voices
check_b() {
    local cfgjson='{"transcribe":{"voice_profiles":true},"cockpit":{"day_board":true},"notes":{"vault_dir":"@VAULT@"}}'
    local home; home="$(new_home b "$cfgjson")"; reset_defaults "$BASE_ID" onboarded
    local vault="$home/vault"
    launch "$APP" "$home" DISTAVO_TEST_OPEN=setup DISTAVO_TEST_SETUP_FIRSTRUN=1 || return
    if ! setup_open; then fail b-setup "Set Up Distavo window did not open"; quit_app; return; fi
    local t; t="$(ticked)"
    [ "$t" = "Day Board,Obsidian vault copy,Remembered voices" ] && pass b1-three-ticked || fail b1-three-ticked "ticked: $t"
    press "Set Up" AXCheckBox "Remembered voices"; sleep 0.4
    [ "$(box "Set Up" "Remembered voices")" = 0 ] && pass b2-voices-unticks || fail b2-voices-unticks "value $(box 'Set Up' 'Remembered voices')"
    press "Set Up" AXButton Lightweight; sleep 0.6
    [ "$(box "Set Up" "Remembered voices")" = 0 ] && pass b3-lightweight-keeps-voices-off || fail b3-lightweight-keeps-voices-off "voices value $(box 'Set Up' 'Remembered voices'); ticked: $(ticked)"
    local keep; keep="$(ticked)"
    case "$keep" in *"Day Board"*"Obsidian"*|*"Obsidian"*"Day Board"*) pass b4-lightweight-keeps-others-on ;; *) fail b4-lightweight-keeps-others-on "ticked: $keep" ;; esac
    cp "$(cfg "$home")" "$ROOT/b-before.json"
    press "Set Up" AXButton Continue
    wait_until 8 texts_have "Set Up" "Switched off" || wait_until 3 texts_have "Set Up" "All set"
    sleep 0.8
    # Expected: every key of the original config is unchanged except transcribe.voice_profiles (true -> false).
    local bad; bad="$(python3 - "$ROOT/b-before.json" "$(cfg "$home")" "$vault" <<'PY'
import json, sys
def flat(p, v, out):
    if isinstance(v, dict):
        for k in v: flat(p + [k], v[k], out)
    else: out[".".join(p)] = v
a, b = {}, {}
flat([], json.load(open(sys.argv[1])), a); flat([], json.load(open(sys.argv[2])), b)
probs = []
for k, v in a.items():
    if k == "transcribe.voice_profiles":
        if b.get(k) is not False: probs.append(f"{k}: {v} -> {b.get(k)} (wanted false)")
    elif b.get(k) != v: probs.append(f"{k}: {v!r} -> {b.get(k)!r}")
if b.get("notes.vault_dir") != sys.argv[3]: probs.append(f"vault_dir now {b.get('notes.vault_dir')!r}")
print("; ".join(probs))
PY
)"
    [ -z "$bad" ] && pass b5-continue-changes-only-voices || fail b5-continue-changes-only-voices "$bad"
    # Differential: the same save made without clicking Lightweight must be byte-for-byte the same config.
    cp "$(cfg "$home")" "$ROOT/b-with-preset.json"
    quit_app
    local home2; home2="$(new_home b2 "$cfgjson")"
    launch "$APP" "$home2" DISTAVO_TEST_OPEN=setup DISTAVO_TEST_SETUP_FIRSTRUN=1 || return
    if setup_open; then
        press "Set Up" AXCheckBox "Remembered voices"; sleep 0.4
        press "Set Up" AXButton Continue; sleep 1.5
        # The two homes differ only in their folder name (the vault path), which is normalised.
        local d; d="$(diff <(flat "$ROOT/b-with-preset.json" | sed "s#$home#HOME#g") <(flat "$(cfg "$home2")" | sed "s#$home2#HOME#g"))"
        if [ -z "$d" ]; then pass b6-same-save-with-and-without-preset
        else fail b6-same-save-with-and-without-preset "$(echo "$d" | head -4 | paste -sd'|' -)"; fi
    else fail b6-same-save-with-and-without-preset "second launch: no window"; fi
    quit_app
}

# c. Setup re-run (no FIRSTRUN): a preset only adds ticks; Skip All leaves the config byte-identical
check_c() {
    local home; home="$(new_home c '{"notes":{"refresh_people_pages":true},"cockpit":{"day_board":true}}')"; reset_defaults "$BASE_ID" onboarded
    launch "$APP" "$home" DISTAVO_TEST_OPEN=setup || return
    if ! setup_open; then fail c-setup "Set Up Distavo window did not open"; quit_app; return; fi
    local t0 t1; t0="$(ticked)"
    [ "$t0" = "Day Board,People pages" ] && pass c1-starts-from-config || fail c1-starts-from-config "ticked: $t0"
    press "Set Up" AXButton Everything; sleep 0.6
    t1="$(ticked)"
    local missing=""; local piece
    for piece in "Day Board" "People pages"; do case ",$t1," in *",$piece,"*) ;; *) missing="$missing $piece" ;; esac; done
    [ -z "$missing" ] && [ "$t1" != "$t0" ] && pass c2-preset-only-adds-ticks || fail c2-preset-only-adds-ticks "before: $t0; after: $t1; lost:$missing"
    local before; before="$(sha "$(cfg "$home")")"
    press "Set Up" AXButton "Skip All"
    wait_until 5 bash -c "! $AX $PID windows | grep -q '^Set Up'" && pass c3-skip-all-closes || fail c3-skip-all-closes "window still open"
    [ "$before" = "$(sha "$(cfg "$home")")" ] && pass c4-skip-all-config-byte-identical || fail c4-skip-all-config-byte-identical "config changed"
    quit_app
}

# d. Setup at a small size: Continue and Skip All exist and lie inside the window frame
check_d() {
    local home; home="$(new_home d '{}')"; reset_defaults "$BASE_ID" onboarded
    launch "$APP" "$home" DISTAVO_TEST_OPEN=setup DISTAVO_TEST_SETUP_FIRSTRUN=1 DISTAVO_TEST_SETUP_SIZE=600x480 || return
    if ! setup_open; then fail d-setup-small "Set Up Distavo window did not open"; quit_app; return; fi
    local wf cf sf; wf="$(win_frame "Set Up Distavo")"
    cf="$(ax_ list "Set Up" AXButton Continue | head -1 | cut -f6)"; sf="$(ax_ list "Set Up" AXButton "Skip All" | head -1 | cut -f6)"
    local h="${wf##*,}"
    [ "${h:-0}" -le 560 ] && pass d1-window-is-small "frame $wf" || fail d1-window-is-small "frame $wf"
    if [ -n "$cf" ] && inside "$cf" "$wf"; then pass d2-continue-inside-window; else fail d2-continue-inside-window "button '$cf' window '$wf'"; fi
    if [ -n "$sf" ] && inside "$sf" "$wf"; then pass d3-skip-all-inside-window; else fail d3-skip-all-inside-window "button '$sf' window '$wf'"; fi
    quit_app
}

# Steps of the catalogue added in <version> that an edition ships, in order, as "id<TAB>title" lines (read from AppTour.swift).
expected_steps() {   # $1 = version, $2 = direct|appstore|setapp
    python3 - "$REPO/apple/DistavoCore/Sources/DistavoCore/AppTour.swift" "$1" "$2" <<'PY'
import re, sys
src, version, edition = open(sys.argv[1], encoding="utf-8").read(), sys.argv[2], sys.argv[3]
for block in src.split("TourStep(")[1:]:
    m_id = re.search(r'id:\s*"([^"]+)"', block); m_t = re.search(r'title:\s*"([^"]+)"', block)
    m_s = re.search(r'since:\s*"([^"]+)"', block); m_e = re.search(r'editions:\s*\[([^\]]*)\]', block)
    if not (m_id and m_t and m_s) or m_s.group(1) != version: continue
    if m_e and ("." + edition) not in m_e.group(1): continue
    print(m_id.group(1) + "\t" + m_t.group(1).replace("\\u{2026}", "…"))
PY
}
step_title() { ax_ texts "$1" | head -1; }   # the first text of the tour window is the step title

# e. What's New 1.25.0: the 1.25.0 steps (Direct) in order, each with its points list; Next steps through to Done
check_e() {
    local home; home="$(new_home e '{}')"; reset_defaults "$BASE_ID" onboarded
    launch "$APP" "$home" DISTAVO_TEST_OPEN=whatsnew DISTAVO_TEST_TOUR_CURRENT=1.25.0 || return
    if ! wait_until 20 has_window "What's New in Distavo 1.25.0"; then fail e-whatsnew "What's New window did not open; windows: $(ax_ windows | cut -f1 | paste -sd'|' -)"; quit_app; return; fi
    sleep 1
    local want; want="$(expected_steps 1.25.0 direct | cut -f2)"; local n; n="$(echo "$want" | grep -c .)"
    local seen="" missing_points="" vanished="" i title
    local total; total="$(ax_ texts "What's New" | grep -o 'Step [0-9]* of [0-9]*' | head -1 | awk '{print $4}')"
    [ "$total" = "$n" ] && pass e1-step-count "$n steps" || fail e1-step-count "window says $total steps, catalogue has $n"
    for i in $(seq 1 "${total:-$n}"); do
        title="$(step_title "What's New")"; seen="$seen$title"$'\n'
        ax_ texts "What's New" | grep -qx "What you can do here" || missing_points="$missing_points [$title]"
        if [ "$i" -lt "${total:-$n}" ]; then
            press "What's New" AXButton Next || { vanished="$vanished no-Next-at-$i"; break; }
            sleep 0.5
            has_window "What's New in Distavo 1.25.0" || { vanished="$vanished window-gone-after-step-$i"; break; }
        fi
    done
    [ "$(printf '%s' "$seen")" = "$(printf '%s\n' "$want")" ] && pass e2-titles-in-catalogue-order || fail e2-titles-in-catalogue-order "saw: $(echo "$seen" | paste -sd'|' -) wanted: $(echo "$want" | paste -sd'|' -)"
    [ -z "$missing_points" ] && pass e3-every-step-has-points || fail e3-every-step-has-points "no points list on:$missing_points"
    [ -z "$vanished" ] && pass e4-next-reaches-last-step-window-stays || fail e4-next-reaches-last-step-window-stays "$vanished"
    ax_ list "What's New" AXButton Done | grep -q Done && pass e5-last-step-offers-done || fail e5-last-step-offers-done "no Done button on the last step"
    quit_app
}

HINT="Right-click a speaker's name to name them."
open_transcript() {   # $1 = home: launch with the Show Me hook on speaker-colours, wait for the Transcript window
    launch "$APP" "$1" DISTAVO_TEST_OPEN=whatsnew DISTAVO_TEST_TOUR_CURRENT=1.25.0 DISTAVO_TEST_TOUR_STEP=speaker-colours DISTAVO_TEST_TOUR_SHOWME=1 || return 1
    wait_until 20 has_window "Transcript"
}
gone_hint() { ! texts_have "Transcript" "$HINT"; }

# f. Show Me on speaker-colours: a Transcript opens on an invented note, the hint shows and goes by itself; an empty
#    library opens the Notes window instead
check_f() {
    local day; day="$(date +%F)"
    local home; home="$(new_home f '{}')"; reset_defaults "$BASE_ID" onboarded
    if open_transcript "$home"; then
        texts_have "Transcript" "Meeting $day 00.50.00" && pass f1-transcript-opens-on-the-two-speaker-note || fail f1-transcript-opens-on-the-two-speaker-note "texts: $(ax_ texts Transcript | head -2 | paste -sd'|' -)"
        texts_have "Transcript" "$HINT" && pass f2-hint-shown || fail f2-hint-shown "hint text absent"
        local t0 t1; t0=$(date +%s)
        if wait_until 20 gone_hint; then t1=$(( $(date +%s) - t0 )); [ "$t1" -le 14 ] && pass f3-hint-goes-by-itself "after ${t1}s" || fail f3-hint-goes-by-itself "took ${t1}s"
        else fail f3-hint-goes-by-itself "still shown after 20 s"; fi
    else fail f1-transcript-opens-on-the-two-speaker-note "no Transcript window; windows: $(ax_ windows | cut -f1 | paste -sd'|' -)"; fi
    quit_app
    local empty; empty="$(new_home f-empty '{}' --no-notes)"
    launch "$APP" "$empty" DISTAVO_TEST_OPEN=whatsnew DISTAVO_TEST_TOUR_CURRENT=1.25.0 DISTAVO_TEST_TOUR_STEP=speaker-colours DISTAVO_TEST_TOUR_SHOWME=1 || return
    if wait_until 20 has_window "Notes"; then
        has_window "Transcript" && fail f4-empty-library-opens-notes "a Transcript window opened too" || pass f4-empty-library-opens-notes
    else fail f4-empty-library-opens-notes "no Notes window; windows: $(ax_ windows | cut -f1 | paste -sd'|' -)"; fi
    quit_app
}

# g. Show Me on a Settings step with an anchor: Settings opens on the right pane, scrolled to the section heading
# The Settings window is titled "Distavo Settings"; it was once seen titled with the pane's name ("Recording") for the
# whole of a run (1 in ~5), so any of those titles counts and the title seen is reported.
SETTINGS_TITLES='^(Distavo Settings|General|Recording|Transcription|Notes|Summaries|Connections|Updates|About)$'
settings_title() { ax_ windows | awk -F'\t' -v re="$SETTINGS_TITLES" '$1 ~ re { print $1; exit }'; }
has_settings() { [ -n "$(settings_title)" ]; }
settings_heading_in_view() {   # $1 = heading; true when it exists and lies inside the Settings window
    local t hf wf; t="$(settings_title)"; [ -n "$t" ] || return 1
    hf="$(ax_ list "$t" AXHeading "$1" | head -1 | cut -f6)"; wf="$(win_frame "$t")"
    [ -n "$hf" ] && [ -n "$wf" ] && inside "$hf" "$wf"
}
check_g() {
    local step pane heading home
    for spec in "obsidian-days|Obsidian & frontmatter" "day-board|Day board"; do
        step="${spec%%|*}"; heading="${spec#*|}"
        home="$(new_home "g-$step" '{}')"; reset_defaults "$BASE_ID" onboarded
        launch "$APP" "$home" DISTAVO_TEST_OPEN=whatsnew DISTAVO_TEST_TOUR_CURRENT=1.25.0 DISTAVO_TEST_TOUR_STEP="$step" DISTAVO_TEST_TOUR_SHOWME=1 || return
        if ! wait_until 20 has_settings; then fail "g-$step-settings-opens" "no Settings window; windows: $(ax_ windows | cut -f1 | paste -sd'|' -)"; quit_app; continue; fi
        pass "g-$step-settings-opens" "title: $(settings_title)"
        if wait_until 12 settings_heading_in_view "$heading"; then pass "g-$step-heading-in-view" "'$heading'"
        else fail "g-$step-heading-in-view" "heading '$heading': $(ax_ list "$(settings_title)" AXHeading "$heading" | cut -f6 | head -1); window $(win_frame "$(settings_title)"); headings: $(ax_ list "$(settings_title)" AXHeading | cut -f4 | head -6 | paste -sd'|' -)"; fi
        quit_app
    done
}

# h. The transcript window: headers for the named and the unnamed speaker; the Speakers menu and the right-click menu
#    offer "Name This Speaker..." (and "This Is Me" only with a note owner)
menu_after() {   # stdin = ITEM lines; prints the items after the line equal to "ITEM<TAB>$1" up to the next speaker label
    awk -F'\t' -v who="$1" '$2 == who { on = 1; next } on && ($2 ~ /^SPEAKER_/ || $2 ~ /^Anna Example$/) { exit } on { print $2 }'
}
check_h() {
    local home; home="$(new_home h '{"note_owner":"Pat Owner"}')"; reset_defaults "$BASE_ID" onboarded
    if open_transcript "$home"; then
        sleep 1
        local tx; tx="$(ax_ texts Transcript)"
        { echo "$tx" | grep -q '^Anna Example  ·' && echo "$tx" | grep -q '^SPEAKER_01  ·'; } && pass h1-headers-named-and-unnamed || fail h1-headers-named-and-unnamed "headers: $(echo "$tx" | grep '  ·' | paste -sd'|' -)"
        local m; m="$(ax_ menu Transcript AXMenuButton Speakers)"
        ax_ escape >/dev/null
        local un; un="$(echo "$m" | menu_after SPEAKER_01)"
        echo "$un" | grep -qx "Name This Speaker…" && pass h2-speakers-menu-name-this-speaker || fail h2-speakers-menu-name-this-speaker "items under SPEAKER_01: $(echo "$un" | paste -sd'|' -); all: $(echo "$m" | cut -f2 | paste -sd'|' -)"
        echo "$un" | grep -qx "This Is Me" && pass h3-this-is-me-with-note-owner || fail h3-this-is-me-with-note-owner "items under SPEAKER_01: $(echo "$un" | paste -sd'|' -)"
        local named; named="$(echo "$m" | menu_after "Anna Example")"
        echo "$named" | grep -qx "Rename…" && ! echo "$named" | grep -qx "This Is Me" && pass h4-named-speaker-offers-rename-only || fail h4-named-speaker-offers-rename-only "items under Anna Example: $(echo "$named" | paste -sd'|' -)"
        local cm; cm="$(ax_ context Transcript AXTextArea "" 2>&1)"
        ax_ escape >/dev/null
        local first; first="$(echo "$cm" | head -3 | cut -f2 | paste -sd'|' -)"
        echo "$cm" | cut -f2 | head -3 | grep -qx "Name This Speaker…" && pass h5-right-click-menu-on-unnamed-header "$first" || fail h5-right-click-menu-on-unnamed-header "first items: $first"
    else fail h1-headers-named-and-unnamed "no Transcript window; windows: $(ax_ windows | cut -f1 | paste -sd'|' -)"; fi
    quit_app
    local home2; home2="$(new_home h2 '{"note_owner":""}')"
    if open_transcript "$home2"; then
        sleep 1
        local m2; m2="$(ax_ menu Transcript AXMenuButton Speakers)"; ax_ escape >/dev/null
        local un2; un2="$(echo "$m2" | menu_after SPEAKER_01)"
        echo "$un2" | grep -qx "Name This Speaker…" && ! echo "$un2" | grep -qx "This Is Me" && pass h6-no-this-is-me-without-note-owner || fail h6-no-this-is-me-without-note-owner "items under SPEAKER_01: $(echo "$un2" | paste -sd'|' -)"
        local cm2; cm2="$(ax_ context Transcript AXTextArea "" 2>&1)"; ax_ escape >/dev/null
        if ! echo "$cm2" | cut -f2 | head -4 | grep -qx "Name This Speaker…"; then fail h7-right-click-no-this-is-me-without-note-owner "no speaker menu: $(echo "$cm2" | cut -f2 | head -3 | paste -sd'|' -)"
        elif echo "$cm2" | cut -f2 | head -4 | grep -qx "This Is Me"; then fail h7-right-click-no-this-is-me-without-note-owner "This Is Me offered"
        else pass h7-right-click-no-this-is-me-without-note-owner; fi
    else fail h6-no-this-is-me-without-note-owner "no Transcript window"; fi
    quit_app
}

# i. Day Board: the window opens, today's invented sessions and their open tasks are listed
check_i() {
    local home; home="$(new_home i '{"cockpit":{"day_board":true}}')"; reset_defaults "$BASE_ID" onboarded
    launch "$APP" "$home" DISTAVO_TEST_OPEN=dayboard || return
    if ! wait_until 20 has_window "Day Board"; then fail i-day-board "no Day Board window; windows: $(ax_ windows | cut -f1 | paste -sd'|' -)"; quit_app; return; fi
    sleep 2
    local list; list="$(ax_ list "Day Board" -)"
    local t
    for t in "Planning call with Anna Example" "Weekly sync with Pere Sample" "Solo planning for the afternoon"; do
        echo "$list" | grep -qF "$t" && pass "i-session-listed" "$t" || fail "i-session-listed" "'$t' not in the window"
    done
    for t in "Send the Example Ltd invoice to Anna" "Book the Tuesday review room" "Write the draft numbers for the review"; do
        echo "$list" | grep -F "$t" | grep -q AXButton && pass "i-open-task-listed" "$t" || fail "i-open-task-listed" "'$t' not in the window"
    done
    local boxes; boxes="$(echo "$list" | awk -F'\t' '$1 == "AXCheckBox" && $3 == "1"' | wc -l | tr -d ' ')"
    [ "$boxes" = 0 ] && pass i-no-task-ticked-by-opening || fail i-no-task-ticked-by-opening "$boxes boxes ticked"
    quit_app
}

# j. The launch rule on a test home: which windows a launch opens
nonblank_windows() { ax_ windows | awk -F'\t' '$1 != "" { print $1 }' | paste -sd'|' -; }
check_j() {
    local home; home="$(new_home j '{}')"
    # j1: a fresh defaults domain is a first run (UserDefaults is not redirected): Settings opens, no tour, no journey
    reset_defaults "$BASE_ID" fresh
    launch "$APP" "$home" || return; sleep 5
    local w; w="$(nonblank_windows)"
    [ "$w" = "Distavo Settings" ] || [ "$(echo "$w" | grep -cE "$SETTINGS_TITLES")" = 1 ] && pass j1-first-run-opens-only-settings "$w" || fail j1-first-run-opens-only-settings "windows: '$w'"
    quit_app
    # j2: onboarded, nothing set: no window
    reset_defaults "$BASE_ID" onboarded
    launch "$APP" "$home" || return; sleep 5
    w="$(nonblank_windows)"; [ -z "$w" ] && pass j2-onboarded-opens-nothing || fail j2-onboarded-opens-nothing "windows: '$w'"
    quit_app
    # j3: onboarded, last seen 1.24.0, running 1.25.0: What's New opens
    launch "$APP" "$home" DISTAVO_TEST_TOUR_LAST_SEEN=1.24.0 DISTAVO_TEST_TOUR_CURRENT=1.25.0 || return
    wait_until 20 has_window "What's New in Distavo 1.25.0" && pass j3-update-opens-whats-new || fail j3-update-opens-whats-new "windows: '$(nonblank_windows)'"
    local steps; steps="$(ax_ texts "What's New" | grep -o 'Step 1 of [0-9]*' | head -1)"
    [ "$steps" = "Step 1 of $(expected_steps 1.25.0 direct | grep -c .)" ] && pass j4-update-shows-only-the-new-steps "$steps" || fail j4-update-shows-only-the-new-steps "saw '$steps'"
    quit_app
    # j5: last seen = running: nothing
    launch "$APP" "$home" DISTAVO_TEST_TOUR_LAST_SEEN=1.25.0 DISTAVO_TEST_TOUR_CURRENT=1.25.0 || return; sleep 5
    w="$(nonblank_windows)"; [ -z "$w" ] && pass j5-same-version-opens-nothing || fail j5-same-version-opens-nothing "windows: '$w'"
    quit_app
}

# k. The App Store and Setapp Debug builds on the same test home: What's New shows no Day Board step
check_k() {
    local ed src name steps
    for ed in $EDITIONS; do
        case "$ed" in
            appstore) src="${UI_SMOKE_APPSTORE_APP:-$REPO/apple/build-ui-AppStore/Build/Products/Debug/Distavo.app}" ;;
            setapp) src="${UI_SMOKE_SETAPP_APP:-$REPO/apple/build-ui-Setapp/Build/Products/Debug/Distavo.app}" ;;
            *) skip "k-$ed" "unknown edition"; continue ;;
        esac
        [ -d "$src" ] || { skip "k-$ed" "no Debug build at $src"; continue; }
        # A build without the DEBUG test-home code would run on the real data: refuse it.
        grep -rlq DISTAVO_TEST_HOME "$src/Contents/MacOS" || { skip "k-$ed" "that build does not honour DISTAVO_TEST_HOME; not launched"; continue; }
        local bid="$BASE_ID.$ed"; DOMAINS="$DOMAINS $bid"
        local app; app="$(prepare_app "$ed" "$src" "$bid")"
        local home; home="$(new_home "k-$ed" '{"cockpit":{"day_board":true}}')"; reset_defaults "$bid" onboarded
        launch "$app" "$home" DISTAVO_TEST_OPEN=whatsnew DISTAVO_TEST_TOUR_CURRENT=1.25.0 || continue
        # The App Store edition is sandboxed and asks for its recordings and notes folders with an Open panel (which lists
        # the owner's real folders); the check answers Cancel to each, chooses nothing, and the app goes on.
        local k_try
        for k_try in 1 2 3 4 5 6; do
            wait_until 8 has_window "Open" || break
            press "Open" AXButton Cancel; sleep 1.5
        done
        if wait_until 25 has_window "What's New in Distavo 1.25.0"; then
            sleep 1
            local want; want="$(expected_steps 1.25.0 "$ed" | cut -f2)"; local n; n="$(echo "$want" | grep -c .)"
            local seen="" i
            for i in $(seq 1 "$n"); do
                seen="$seen$(step_title "What's New")"$'\n'
                [ "$i" -lt "$n" ] && { press "What's New" AXButton Next; sleep 0.5; }
            done
            [ "$(printf '%s' "$seen")" = "$(printf '%s\n' "$want")" ] && pass "k-$ed-whats-new-steps" "$n steps" || fail "k-$ed-whats-new-steps" "saw: $(echo "$seen" | paste -sd'|' -) wanted: $(echo "$want" | paste -sd'|' -)"
            echo "$seen" | grep -qE "Day Board|Heard today" && fail "k-$ed-no-day-board-step" "a Day Board step is shown" || pass "k-$ed-no-day-board-step"
        else fail "k-$ed-whats-new-steps" "no What's New window; windows: '$(nonblank_windows)'"; fi
        quit_app
    done
}

for c in $CHECKS; do
    if declare -F "check_$c" >/dev/null; then "check_$c"; else skip "$c" "no such check"; fi
done

# --- end: the real data and the defaults domains --------------------------------------------------------------------
quit_app
for d in $DOMAINS; do
    keys="$(defaults read "$d" 2>/dev/null | grep -oE '^ +"?[A-Za-z0-9_.-]+"? =' | sed -E 's/^ +"?//; s/"? =$//' | paste -sd, -)"
    echo "INFO defaults $d keys: ${keys:-none}"
    defaults delete "$d" >/dev/null 2>&1
done
M1="$(stat -f %m "$REAL_CFG" 2>/dev/null || echo none)"
[ "$M0" = "$M1" ] && pass real-config-mtime-unchanged "$M1" || fail real-config-mtime-unchanged "modification time $M0 -> $M1"
echo "SUMMARY pass=$PASSES fail=$FAILS skip=$SKIPS root=$ROOT"
[ "$FAILS" -eq 0 ]
