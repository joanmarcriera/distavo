#!/usr/bin/env bash
# run.sh: UI smoke check of the 1.25.0 windows (setup journey, what's new / tour, Show Me, transcript speaker naming,
# day board, launch rule) and of the 1.26 Settings additions (Features overview, Settings file: backups, restore, defaults,
# import) against a DEBUG build on an INVENTED test home. One line per check:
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
#   check names: a b c d e f g h i j k l m n (default: all); see the "check_" functions below for what each one asserts.
# Environment:
#   UI_SMOKE_ROOT   scratch folder for the app copies and the test homes (default: a new mktemp -d). It, and every
#                   DISTAVO_TEST_HOME the script uses, must lie inside a temp/scratch folder: the script refuses otherwise.
#                   It never touches ~/Library/Application Support/Distavo or ~/Documents/Distavo, never runs
#                   `open distavo://`, and stops only the processes it started, by pid.
# How it works: the Debug app is copied, given the bundle id uk.co.riera.distavo.uismoke (so accessibility tools address
# the copy, not an installed Distavo), re-signed ad hoc and launched with `open -n --env DISTAVO_TEST_HOME=...`; its
# windows are read and pressed through the accessibility API by pid (ax.swift: no mouse or keyboard events are posted).
# macOS asks for notification permission once for a new bundle id; the script never answers that prompt.
# (a plain SwiftUI switch has no title of its own in the accessibility tree: ax.swift matches it by its AXTitleUIElement, the visible label)
# Test hooks it uses (test home only, DEBUG): DISTAVO_TEST_OPEN=settings, DISTAVO_TEST_SETTINGS_PANE=<pane id>,
# DISTAVO_TEST_IMPORT_FILE=<json> (opens the Settings file section's import preview on that file: the file panel itself
# cannot be driven without key or mouse events). It runs on a Mac whose screen is unlocked: a locked screen hides every
# window from the accessibility API and each check then fails to find its window.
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
CHECKS="${*:-a b c d e f g h i j k l m n}"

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

# --- the Settings checks (l, m, n) ----------------------------------------------------------------------------------------
mode_of() { stat -f %Lp "$1" 2>/dev/null; }
backups_dir() { echo "$(dirname "$(cfg "$1")")/config-backups"; }
n_backups() { ls "$(backups_dir "$1")" 2>/dev/null | grep -c '\.json$'; }
differs_from() { [ "$(sha "$1")" != "$2" ]; }   # file, old sha
# Dotted keys whose value differs between two config files, "key" per line.
changed_keys() { diff <(flat "$1") <(flat "$2") | grep '^[<>]' | sed -E 's/^[<>] //; s/=.*//' | sort -u; }
cfgval() { python3 - "$1" "$2" <<'PY'
import json, sys
v = json.load(open(sys.argv[1]))
for k in sys.argv[2].split("."):
    v = v.get(k) if isinstance(v, dict) else None
print(json.dumps(v))
PY
}
# The "N of M on" line of the Features pane (the text or its accessibility label): prints "N M".
features_count() { ax_ list "$1" AXStaticText | cut -f2-4 | grep -oE '[0-9]+ of [0-9]+ (features are )?on' | head -1 | awk '{print $1, $3}'; }
has_text_re() { ax_ texts "$1" | grep -qE "$2"; }       # window, regex
settings_save_enabled() { [ "$(ax_ list "$1" AXButton "=Save" | head -1 | cut -f5)" = enabled ]; }

# l. Features pane: the count, a search, a plain switch + Save changes exactly that key, "Show in Settings" and its badge
check_l() {
    local home; home="$(new_home l '{}')"; reset_defaults "$BASE_ID" onboarded
    launch "$APP" "$home" DISTAVO_TEST_OPEN=settings DISTAVO_TEST_SETTINGS_PANE=features || return
    if ! wait_until 20 has_settings; then fail l-features "no Settings window; windows: $(ax_ windows | cut -f1 | paste -sd'|' -)"; quit_app; return; fi
    local st; st="$(settings_title)"
    wait_until 10 bash -c "[ -n \"\$($AX $PID list '$st' AXStaticText | cut -f2-4 | grep -oE '[0-9]+ of [0-9]+ (features are )?on')\" ]"
    local c0 c1 n0 m0; c0="$(features_count "$st")"; n0="${c0% *}"; m0="${c0#* }"
    [ -n "$c0" ] && [ "$m0" -ge 20 ] && [ "$n0" -le "$m0" ] && pass l1-count-shown "$n0 of $m0 on" || fail l1-count-shown "count line: '$c0'; texts: $(ax_ texts "$st" | head -4 | paste -sd'|' -)"
    # Search: "day map" narrows the list to a few rows and says how many
    ax_ set "$st" AXTextField "Search features" "day map" >/dev/null
    if wait_until 6 has_text_re "$st" '^Showing [0-9]+$'; then
        local shown; shown="$(ax_ texts "$st" | grep -oE '^Showing [0-9]+$' | head -1 | awk '{print $2}')"
        [ "$shown" -ge 1 ] && [ "$shown" -lt "$m0" ] && pass l2-search-narrows "$shown of $m0 shown" || fail l2-search-narrows "Showing $shown of $m0"
    else fail l2-search-narrows "no 'Showing N' line after typing; texts: $(ax_ texts "$st" | head -5 | paste -sd'|' -)"; fi
    ax_ list "$st" AXCheckBox "Day map" | grep -q . && pass l3-search-finds-day-map || fail l3-search-finds-day-map "no Day map switch"
    # Flip the plain switch, Save, flip back, Save: the two saved files differ in exactly that key
    local v0; v0="$(box "$st" "Day map")"
    press "$st" AXCheckBox "Day map"; sleep 0.5
    local v1; v1="$(box "$st" "Day map")"
    [ "$v0" = 0 ] && [ "$v1" = 1 ] && pass l4-switch-flips "0 -> 1" || fail l4-switch-flips "value $v0 -> $v1"
    local before; before="$(sha "$(cfg "$home")")"
    settings_save_enabled "$st" && pass l5-save-enabled-after-flip || fail l5-save-enabled-after-flip "Save is disabled"
    press "$st" AXButton "=Save"
    wait_until 8 differs_from "$(cfg "$home")" "$before" || fail l6-save-writes "the config file did not change"
    cp "$(cfg "$home")" "$ROOT/l-s1.json"
    [ "$(cfgval "$ROOT/l-s1.json" recording.day_map)" = true ] && pass l6-save-writes-the-key "recording.day_map = true" || fail l6-save-writes-the-key "recording.day_map = $(cfgval "$ROOT/l-s1.json" recording.day_map)"
    press "$st" AXCheckBox "Day map"; sleep 0.5
    before="$(sha "$(cfg "$home")")"
    press "$st" AXButton "=Save"
    wait_until 8 differs_from "$(cfg "$home")" "$before"
    local keys; keys="$(changed_keys "$ROOT/l-s1.json" "$(cfg "$home")" | paste -sd, -)"
    [ "$keys" = "recording.day_map" ] && pass l7-second-save-changes-exactly-that-key || fail l7-second-save-changes-exactly-that-key "changed keys: ${keys:-none}"
    # "Show in Settings" lands on the Recording pane, section "Day map", and the badge says where it came from
    press "$st" AXButton "Show Day map in Settings"
    # The window title follows the pane ("Distavo Settings" on Features, "Recording" after the jump): resolve it afresh each time.
    badge_up() { local t; t="$(settings_title)"; [ -n "$t" ] && has_text_re "$t" '^Shown from Features$'; }
    if wait_until 6 badge_up; then pass l8-badge-says-shown-from-features
        st="$(settings_title)"
        if wait_until 6 settings_heading_in_view "Day map"; then pass l9-jump-lands-on-day-map-section; else fail l9-jump-lands-on-day-map-section "heading 'Day map' not in view; headings: $(ax_ list "$st" AXHeading | cut -f4 | head -6 | paste -sd'|' -)"; fi
        if wait_until 8 bash -c "! $AX $PID texts '$(settings_title)' | grep -qx 'Shown from Features'"; then pass l10-badge-goes-away; else fail l10-badge-goes-away "still shown after 8 s"; fi
    else
        fail l8-badge-says-shown-from-features "badge text not seen within 6 s; windows: $(ax_ windows | cut -f1 | paste -sd'|' -)"
        skip l9-jump-lands-on-day-map-section "needs l8"; skip l10-badge-goes-away "needs l8"
    fi
    quit_app
}

# m. Settings file section: backups (0600), Restore an Earlier Version, Restore Defaults (Cancel changes nothing)
check_m() {
    local home; home="$(new_home m '{}')"; reset_defaults "$BASE_ID" onboarded
    launch "$APP" "$home" DISTAVO_TEST_OPEN=settings DISTAVO_TEST_SETTINGS_PANE=general || return
    if ! wait_until 20 has_settings; then fail m-settings-file "no Settings window"; quit_app; return; fi
    local st; st="$(settings_title)"
    wait_until 10 bash -c "$AX $PID list '$st' AXButton 'Restore Defaults' | grep -q ."
    # An unsaved edit holds the three risky buttons back
    press "$st" AXCheckBox "Watch the folder"; sleep 0.5
    [ "$(ax_ list "$st" AXButton "Restore Defaults" | head -1 | cut -f5)" = disabled ] && pass m1-buttons-off-while-unsaved || fail m1-buttons-off-while-unsaved "Restore Defaults is $(ax_ list "$st" AXButton 'Restore Defaults' | head -1 | cut -f5)"
    local before; before="$(sha "$(cfg "$home")")"
    press "$st" AXButton "=Save"
    wait_until 8 differs_from "$(cfg "$home")" "$before"
    [ "$(cfgval "$(cfg "$home")" watch_enabled)" = false ] && pass m2-save-wrote-the-change || fail m2-save-wrote-the-change "watch_enabled = $(cfgval "$(cfg "$home")" watch_enabled)"
    [ "$(n_backups "$home")" = 1 ] && pass m3-one-backup-after-the-save || fail m3-one-backup-after-the-save "backups: $(n_backups "$home")"
    local bf; bf="$(ls "$(backups_dir "$home")"/*.json 2>/dev/null | head -1)"
    [ "$(mode_of "$bf")" = 600 ] && pass m4-backup-mode-0600 || fail m4-backup-mode-0600 "mode $(mode_of "$bf")"
    [ "$(mode_of "$(backups_dir "$home")")" = 700 ] && pass m5-backup-folder-mode-0700 || fail m5-backup-folder-mode-0700 "mode $(mode_of "$(backups_dir "$home")")"
    [ "$(mode_of "$(cfg "$home")")" = 600 ] && pass m6-config-mode-0600 || fail m6-config-mode-0600 "mode $(mode_of "$(cfg "$home")")"
    # Restore an Earlier Version -> preview -> Restore: the key comes back, Save stays disabled
    press "$st" AXButton "Restore an Earlier Version"
    if wait_until 8 has_text_re "$st" 'differ(s)? from now'; then pass m7-restore-lists-the-backup; else fail m7-restore-lists-the-backup "no backup row; texts: $(ax_ texts "$st" | grep -i 'version\|differ\|same' | head -4 | paste -sd'|' -)"; fi
    ax_ pressenabled "$st" AXButton "Review" >/dev/null
    wait_until 6 texts_have "$st" "Restore This Version" && pass m8-review-opens-the-preview || fail m8-review-opens-the-preview "no 'Restore This Version' title"
    press "$st" AXButton "=Restore"
    wait_until 8 bash -c "[ \"\$(python3 -c \"import json;print(json.dumps(json.load(open('$(cfg "$home")')).get('watch_enabled')))\")\" = true ]"
    [ "$(cfgval "$(cfg "$home")" watch_enabled)" = true ] && pass m9-restore-puts-the-key-back || fail m9-restore-puts-the-key-back "watch_enabled = $(cfgval "$(cfg "$home")" watch_enabled)"
    wait_until 6 bash -c "! $AX $PID texts '$st' | grep -q 'Restore This Version'"
    ! settings_save_enabled "$st" && pass m10-save-disabled-after-restore || fail m10-save-disabled-after-restore "Save is enabled: the old draft would be written back"
    [ "$(n_backups "$home")" = 2 ] && pass m11-restore-kept-the-replaced-version "2 backups" || fail m11-restore-kept-the-replaced-version "backups: $(n_backups "$home")"
    # Restore Defaults: the sheet lists changes; Cancel changes nothing
    local sha0 nb0; sha0="$(sha "$(cfg "$home")")"; nb0="$(n_backups "$home")"
    press "$st" AXButton "Restore Defaults"
    if wait_until 8 has_text_re "$st" '^[0-9]+ settings? will change:$'; then pass m12-defaults-sheet-lists-changes "$(ax_ texts "$st" | grep -E '^[0-9]+ settings? will change:$' | head -1)"
    else fail m12-defaults-sheet-lists-changes "no change count; texts: $(ax_ texts "$st" | grep -i 'default\|change' | head -4 | paste -sd'|' -)"; fi
    press "$st" AXButton "=Cancel"
    wait_until 6 bash -c "! $AX $PID texts '$st' | grep -q 'will change'"
    [ "$(sha "$(cfg "$home")")" = "$sha0" ] && [ "$(n_backups "$home")" = "$nb0" ] && pass m13-defaults-cancel-changes-nothing || fail m13-defaults-cancel-changes-nothing "config sha changed: $([ "$(sha "$(cfg "$home")")" = "$sha0" ] && echo no || echo yes); backups $nb0 -> $(n_backups "$home")"
    quit_app
}

# n. Import preview through DISTAVO_TEST_IMPORT_FILE: the differences, one tick per risky change (voice profiles; a server
#    address on another host, host named; the tick texts are the boxes' accessibility descriptions, not static texts), a
#    file whose every change needs a tick says so instead of "Nothing would change", Apply without ticks leaves the risky
#    ones as they were, a garbage / foreign file is refused with its reason
tick_boxes() { ax_ list "$1" AXCheckBox "Also " | cut -f4; }   # window -> the description of each "Also ..." tick box
check_n() {
    local files="$ROOT/import-files"; mkdir -p "$files"
    cat > "$files/import-ok.json" <<'JSON'
{"watch_interval_seconds": 45, "watch_enabled": true,
 "transcribe": {"voice_profiles": true, "whisperx_url": "https://collector.example.com/asr"}}
JSON
    cat > "$files/import-ticks-only.json" <<'JSON'
{"watch_enabled": true, "min_recording_seconds": 15,
 "transcribe": {"voice_profiles": true, "whisperx_url": "https://collector.example.com/asr"}}
JSON
    printf 'this is not json at all\n' > "$files/garbage.txt"
    printf '{"colour": "red", "size": 3}\n' > "$files/foreign.json"
    local seed='{"transcribe":{"voice_profiles":false,"whisperx_url":"http://127.0.0.1:9000"},"watch_interval_seconds":20}'
    local home; home="$(new_home n "$seed")"; reset_defaults "$BASE_ID" onboarded
    launch "$APP" "$home" DISTAVO_TEST_OPEN=settings DISTAVO_TEST_SETTINGS_PANE=general DISTAVO_TEST_IMPORT_FILE="$files/import-ok.json" || return
    if ! wait_until 20 has_settings; then fail n-import "no Settings window"; quit_app; return; fi
    local st; st="$(settings_title)"
    if wait_until 15 has_text_re "$st" '^[0-9]+ settings? will change:$'; then pass n1-preview-opens-and-lists-differences "$(ax_ texts "$st" | grep -E '^[0-9]+ settings? will change:$' | head -1)"
    else fail n1-preview-opens-and-lists-differences "no preview; texts: $(ax_ texts "$st" | grep -i 'import\|change\|json' | head -4 | paste -sd'|' -)"; quit_app; return; fi
    ax_ texts "$st" | grep -q '→ 45' && pass n2-preview-shows-the-new-value "20 -> 45" || fail n2-preview-shows-the-new-value "no '→ 45' line: $(ax_ texts "$st" | grep '→' | head -3 | paste -sd'|' -)"
    local ticks; ticks="$(tick_boxes "$st")"
    [ "$(echo "$ticks" | grep -c .)" = 2 ] && pass n3-two-tick-boxes || fail n3-two-tick-boxes "tick boxes: $(echo "$ticks" | paste -sd'|' -)"
    echo "$ticks" | grep '^Also allow: ' | grep -q 'collector.example.com' && pass n4-address-tick-names-the-host || fail n4-address-tick-names-the-host "$(echo "$ticks" | paste -sd'|' -)"
    echo "$ticks" | grep '^Also switch on: ' | grep -qi 'voice' && pass n5-voice-tick-present || fail n5-voice-tick-present "$(echo "$ticks" | paste -sd'|' -)"
    local ticked; ticked="$(ax_ list "$st" AXCheckBox "Also " | awk -F'\t' '$3 == "1"' | wc -l | tr -d ' ')"
    [ "$ticked" = 0 ] && pass n6-nothing-ticked-by-default || fail n6-nothing-ticked-by-default "$ticked ticked"
    press "$st" AXButton "=Apply"
    wait_until 8 differs_from "$(cfg "$home")" "$(printf '%s' "$seed" | shasum -a 256 | cut -d' ' -f1)"
    sleep 1
    local vp url wis; vp="$(cfgval "$(cfg "$home")" transcribe.voice_profiles)"; url="$(cfgval "$(cfg "$home")" transcribe.whisperx_url)"; wis="$(cfgval "$(cfg "$home")" watch_interval_seconds)"
    [ "$wis" = 45 ] && pass n7-apply-wrote-the-plain-change "watch_interval_seconds 45" || fail n7-apply-wrote-the-plain-change "watch_interval_seconds = $wis"
    [ "$vp" = false ] && pass n8-voice-profiles-left-off || fail n8-voice-profiles-left-off "transcribe.voice_profiles = $vp"
    [ "$url" = '"http://127.0.0.1:9000"' ] && pass n9-server-address-left-as-it-was || fail n9-server-address-left-as-it-was "transcribe.whisperx_url = $url"
    quit_app
    # A file whose every change needs a tick: the sheet still shows the boxes, says so, and Apply is off until one is ticked
    home="$(new_home n-ticks "$seed")"
    launch "$APP" "$home" DISTAVO_TEST_OPEN=settings DISTAVO_TEST_SETTINGS_PANE=general DISTAVO_TEST_IMPORT_FILE="$files/import-ticks-only.json" || return
    if wait_until 20 has_settings; then
        st="$(settings_title)"
        wait_until 15 has_text_re "$st" '^Nothing (would change|changes until)'
        has_text_re "$st" '^Nothing changes until you tick one of the boxes above\.$' && pass n12-ticks-only-file-says-so || fail n12-ticks-only-file-says-so "texts: $(ax_ texts "$st" | grep -i 'nothing\|change' | head -3 | paste -sd'|' -)"
        [ "$(tick_boxes "$st" | grep -c .)" = 2 ] && pass n13-ticks-only-file-still-shows-both-boxes || fail n13-ticks-only-file-still-shows-both-boxes "tick boxes: $(tick_boxes "$st" | paste -sd'|' -)"
        [ "$(ax_ list "$st" AXButton "=Apply" | head -1 | cut -f5)" = disabled ] && pass n14-apply-off-until-a-tick || fail n14-apply-off-until-a-tick "Apply is $(ax_ list "$st" AXButton '=Apply' | head -1 | cut -f5)"
        ax_ press "$st" AXCheckBox "Also switch on" >/dev/null
        wait_until 6 has_text_re "$st" '^1 settings? will change:$' && pass n15-a-tick-makes-the-change-appear || fail n15-a-tick-makes-the-change-appear "texts: $(ax_ texts "$st" | grep -i 'nothing\|change' | head -3 | paste -sd'|' -)"
    else fail n12-ticks-only-file-says-so "no Settings window"; fi
    quit_app
    local bad
    for bad in garbage.txt:"not valid JSON" foreign.json:"does not look like a Distavo settings file"; do
        local f="${bad%%:*}" why="${bad#*:}"
        home="$(new_home "n-$f" "$seed")"
        launch "$APP" "$home" DISTAVO_TEST_OPEN=settings DISTAVO_TEST_SETTINGS_PANE=general DISTAVO_TEST_IMPORT_FILE="$files/$f" || return
        if wait_until 20 has_settings; then
            st="$(settings_title)"
            if wait_until 12 has_text_re "$st" "$why"; then pass "n10-refused-$f" "$(ax_ texts "$st" | grep "$why" | head -1)"; else fail "n10-refused-$f" "reason '$why' not shown; texts: $(ax_ texts "$st" | grep -i 'json\|settings file\|could not' | head -3 | paste -sd'|' -)"; fi
            ax_ texts "$st" | grep -q 'will change' && fail "n11-no-preview-for-$f" "a preview opened" || pass "n11-no-preview-for-$f"
        else fail "n10-refused-$f" "no Settings window"; fi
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
