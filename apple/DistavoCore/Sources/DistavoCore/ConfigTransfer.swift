// ConfigTransfer.swift: a safety net and a way to move the settings file (`watcher-config.json`).
//
//  * `ConfigDiff`     what differs between two configs, generically over the encoded JSON (so a key added in a
//                     later version is covered without touching this file). Shown on screen with its values;
//                     the LOG form echoes only booleans, numbers and a short list of enum-valued strings, never
//                     free text (URLs, folders, names, vocabulary, calendar ids) and never a dictionary's own
//                     keys (folder names, event ids).
//  * `ConfigBackups`  the previous bytes of the file are kept as `config-backups/watcher-config-<UTC stamp>.json`
//                     (0600, folder 0700) before a save that changes it, unless they equal the newest backup;
//                     newest 20 kept. A failed backup is reported and NEVER stops the save. Restore backs the
//                     current file up first (and refuses when that fails), then replaces it atomically.
//  * `ConfigTransfer` export / import / restore defaults. ONE pure function, `proposal`, builds what an import
//                     would write; the preview is the diff of current -> proposal and Apply writes exactly the
//                     proposal, so the two cannot disagree.
//
// THE RULE (one function, `proposal`; Restore Defaults runs through it too, as a "new install" source): an imported
// file, and Restore Defaults, may make this Mac quieter and safer without asking. Anything that sends data to another
// machine, stops / starts / deletes / shrinks / renames recordings on its own, registers a global shortcut, starts a
// large download or stores biometrics needs a tick in the preview, decided on the EFFECTIVE result of the whole
// proposed config, not on one key in isolation. What is kept as this Mac has it (listed in `heldBack`):
//   machine-bound   (import only) day_mode.allowed_machine / allowed_on, benchmark, calendar.calendars,
//                   schedule.series_rules / occurrence_choices (EventKit ids), and the six global-shortcut keys
//                   (record / key-moment / new-meeting hotkey, enabled flag and spec): a per-Mac habit that can
//                   clash with another Mac's apps, never carried by a file.
//   folders         recordings_dir, notes_dir, work_dir, notes.vault_dir, notes.vault_subfolder, sales_export.folder,
//                   live_assist.cue_cards_folder: EACH is its own tick, shown with the full path this Mac would use;
//                   the App Store edition (sandbox bookmarks) never takes one and offers no tick; Restore Defaults
//                   keeps them silently.
//   server address  any `url` / `*_url` string that differs and is not loopback: tick per address, host shown.
//   destination     (`ConsentDestinations.receivers`, mirroring `Pipeline.chooseSummariser` and the transcribe
//                   dispatch) every non-loopback HOST that would actually receive recordings or transcripts in the
//                   proposed config and does not today (a stored LAN address becomes live when the file flips
//                   `transcribe.backend`, `summarise.backend`, `allow_local_fallback`, `embedded_enabled` or adds
//                   `retry_summarise_bigger`): tick `host:<name>` or the routing keys are put back, the smallest
//                   change that stops it. A host whose address was ticked is allowed without a second tick.
//   consent groups  `ConsentGroups.all` in ConfigConsent.swift: each option that acts on its own together with the
//                   gates and tuners that arm it (voice profiles; day-mode deletion; shrinking recordings; automatic
//                   stop on silence incl. a shorter wait; unanswered-notice stops with their suggestion gate; ANY change
//                   of the recording time limit; stop when the call ends; renaming after the calendar; sales export;
//                   speech-model downloads; the recording notice on the clipboard; a LONGER minimum recording length;
//                   scheduled recording by default). A group the file moves toward "on / sooner" is put back step by
//                   step until it no longer moves, so its harmless keys still come across. Tuners count while their
//                   gate is off (a new install stores notices = 3 with the gate off, and `SilencePolicy.init(config:)`
//                   only zeroes it while the gate is off). Left out as harmless, with the reason, in ConfigConsent.swift.
//   edition         keys that only features this edition lacks read (`FeatureCatalog.keys(notIn:)`) stay as they are,
//                   with no row and no tick: the App Store edition never mentions voice profiles or the day board.
// Fail closed: after the repeat-until-stable pass, anything that still needs an unticked tick (a group that moves, a
// new receiving host) sends every routing key (incl. summarise.bigger_model), unticked address and unticked group back to
// this Mac's values, and if even that leaves one nothing is imported; a note says so.
// Also: min_recording_seconds is clamped to 0...120 (what Settings offers); unknown keys are dropped by decoding, a
// missing key means its default (the documented migration rules: no `transcribe.backend` = "server", a stored
// `storage_format: "full"` without `storage_format_chosen` = 16-bit), and `transcribe.backend == "embedded"` on a Mac
// that cannot run it becomes "server", as at launch. Every text a preview shows from a file passes
// `DeferredQuestionContext.cleanText`; at most `ConfigDiff.maxShown` rows are listed, Apply writes the whole proposal,
// and `Preview.refreshed(against:)` repeats the decision against the live config just before it is written.
//
// Everything that applies a config refuses while a recording runs (`recordingInProgress`), at this level, so no
// other path (a URL, a shortcut) can apply one. No `distavo://` command exists for any of this.
import Foundation

// MARK: - Errors

public enum ConfigTransferError: Error, Equatable, LocalizedError {
    case notJSON, notAConfig, tooLarge, recordingInProgress, unreadableBackup, backupFailed

    public var errorDescription: String? {
        switch self {
        case .notJSON: return "This file is not valid JSON, so it cannot be a Distavo settings file."
        case .notAConfig: return "This file does not look like a Distavo settings file."
        case .tooLarge: return "This file is larger than 1 MB, which a Distavo settings file never is."
        case .recordingInProgress: return "A recording is running. Try again when it has finished."
        case .unreadableBackup: return "This earlier version cannot be read, so it cannot be restored."
        case .backupFailed: return "Distavo could not keep a copy of the current settings first, so nothing was changed."
        }
    }
}

// MARK: - JSON tree

/// A minimal JSON tree: numbers are Doubles (no NSNumber, so a Bool is never mistaken for 1).
public enum JSONValue: Equatable, Sendable, Codable {
    case null, bool(Bool), number(Double), string(String), array([JSONValue]), object([String: JSONValue])

    public init(from decoder: Decoder) throws {
        let c = try decoder.singleValueContainer()
        if c.decodeNil() { self = .null }
        else if let b = try? c.decode(Bool.self) { self = .bool(b) }
        else if let d = try? c.decode(Double.self) { self = .number(d) }
        else if let s = try? c.decode(String.self) { self = .string(s) }
        else if let a = try? c.decode([JSONValue].self) { self = .array(a) }
        else { self = .object(try c.decode([String: JSONValue].self)) }
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.singleValueContainer()
        switch self {
        case .null: try c.encodeNil()
        case .bool(let b): try c.encode(b)
        case .number(let d): try c.encode(d)
        case .string(let s): try c.encode(s)
        case .array(let a): try c.encode(a)
        case .object(let o): try c.encode(o)
        }
    }

    public static func parse(_ data: Data) throws -> JSONValue { try JSONDecoder().decode(JSONValue.self, from: data) }

    /// The tree of a config as it is written to disk.
    public init(encoding cfg: Config) throws { self = try Self.parse(Config.encodedData(cfg)) }

    /// The config this tree decodes to (every field tolerant, as `Config.init(from:)` is).
    func decodedConfig() throws -> Config {
        try JSONDecoder().decode(Config.self, from: JSONEncoder().encode(self))
    }

    func value(at path: [String]) -> JSONValue? {
        guard let head = path.first else { return self }
        guard case .object(let o) = self, let child = o[head] else { return nil }
        return child.value(at: Array(path.dropFirst()))
    }

    /// A copy with the value at `path` replaced by `new` (removed when nil); intermediate objects are made.
    func setting(_ path: [String], to new: JSONValue?) -> JSONValue {
        guard let head = path.first else { return new ?? .null }
        var o: [String: JSONValue] = [:]
        if case .object(let existing) = self { o = existing }
        if path.count == 1 {
            if let new { o[head] = new } else { o.removeValue(forKey: head) }
        } else {
            let child = o[head] ?? .object([:])
            o[head] = child.setting(Array(path.dropFirst()), to: new)
        }
        return .object(o)
    }

    var kind: String {
        switch self {
        case .null: return "null"
        case .bool: return "bool"
        case .number: return "number"
        case .string: return "string"
        case .array: return "array"
        case .object: return "object"
        }
    }

    var objectKeys: [String] { if case .object(let o) = self { return Array(o.keys) } else { return [] } }
}

// MARK: - Diff

public struct ConfigDiff: Equatable {
    public struct Change: Equatable, Identifiable {
        /// Path segments; a dictionary's own key is one segment (it may be a folder name or an event id).
        public let segments: [String]
        /// Readable label, e.g. "Transcribe › Voice profiles".
        public let label: String
        /// Display strings (nil = the key did not exist on that side). For the on-screen preview ONLY.
        public let old: String?
        public let new: String?
        /// True when the values are free text or could be private: the log form says "changed".
        public let isPrivate: Bool
        /// The log form: `path: old → new` for booleans, numbers and a few enum strings, else `path: changed`.
        public let logText: String

        public var path: String { segments.joined(separator: ".") }
        public var id: String { path }
    }

    public let changes: [Change]
    /// The rows the preview lists: the first `maxShown`. `count` and `isEmpty` stay about ALL of them, and Apply writes
    /// the whole proposal, so the cap is only what is drawn (a file with thousands of entries must not freeze a sheet).
    public static let maxShown = 200
    public var shown: [Change] { Array(changes.prefix(Self.maxShown)) }
    public var hiddenCount: Int { max(0, changes.count - Self.maxShown) }
    public var count: Int { changes.count }
    public var isEmpty: Bool { changes.isEmpty }

    public init(from old: Config, to new: Config) {
        let a = (try? JSONValue(encoding: old)) ?? .null
        let b = (try? JSONValue(encoding: new)) ?? .null
        self.init(fromJSON: a, toJSON: b)
    }

    public init(fromJSON old: JSONValue, toJSON new: JSONValue) {
        var out: [Change] = []
        Self.walk(old, new, [], &out)
        changes = out
    }

    /// One line for the activity log: the count and the safe form of each change (at most 12).
    public var logLine: String {
        guard !changes.isEmpty else { return "no settings differ" }
        let shown = changes.prefix(12).map(\.logText).joined(separator: "; ")
        let more = changes.count > 12 ? "; and \(changes.count - 12) more" : ""
        return "\(changes.count) setting\(changes.count == 1 ? "" : "s") differ: \(shown)\(more)"
    }

    // Strings whose values are a fixed vocabulary, not text the owner typed: the only strings a log may echo.
    static let enumKeys: Set<String> = [
        "backend", "prompt_style", "storage_format", "default_plan", "stop_behaviour", "note_language",
        "language", "embedded_model", "preferred_catalan_model", "template",
    ]

    private static func walk(_ old: JSONValue?, _ new: JSONValue?, _ segs: [String], _ out: inout [Change]) {
        let oldObject: [String: JSONValue]? = { if case .object(let o)? = old { return o } else { return nil } }()
        let newObject: [String: JSONValue]? = { if case .object(let o)? = new { return o } else { return nil } }()
        if (oldObject != nil || old == nil) && (newObject != nil || new == nil) && (oldObject != nil || newObject != nil) {
            for key in Set((oldObject ?? [:]).keys).union((newObject ?? [:]).keys).sorted() {
                walk(oldObject?[key], newObject?[key], segs + [key], &out)
            }
            return
        }
        guard old != new else { return }
        out.append(change(old, new, segs))
    }

    /// The config's dictionary-typed keys (`summarise.folder_templates`, `schedule.series_rules`,
    /// `schedule.occurrence_choices`), found from the SHAPE of a default config: every struct of `Config` encodes
    /// all of its keys, so an object that is empty by default can only be a dictionary whose own keys are text the
    /// owner or the calendar chose (folder names, event ids). A dictionary added later is covered unchanged.
    static let dictionaryPaths: [String] = {
        var found: [String] = []
        func walk(_ v: JSONValue, _ path: [String]) {
            guard case .object(let o) = v else { return }
            if o.isEmpty, !path.isEmpty { found.append(path.joined(separator: ".")) }
            for (k, x) in o { walk(x, path + [k]) }
        }
        walk((try? JSONValue(encoding: Config())) ?? .null, [])
        return found.sorted()
    }()

    private static let identifier = try! NSRegularExpression(pattern: "^[a-z][a-z0-9_]*$")
    private static func isIdentifier(_ s: String) -> Bool {
        identifier.firstMatch(in: s, range: NSRange(s.startIndex..., in: s)) != nil
    }
    /// The only strings a log line may echo, even for an enum-valued key: a short identifier, no whitespace.
    private static let echoableValue = try! NSRegularExpression(pattern: "^[A-Za-z0-9_.:-]{1,40}$")
    private static func isEchoable(_ s: String) -> Bool {
        echoableValue.firstMatch(in: s, range: NSRange(s.startIndex..., in: s)) != nil
    }

    private static func change(_ old: JSONValue?, _ new: JSONValue?, _ segs: [String]) -> Change {
        let label = segs.map { seg -> String in
            guard isIdentifier(seg) else { return ConfigTransfer.clean(seg, max: 80) }   // a dictionary's own key: owner or calendar text
            let words = seg.replacingOccurrences(of: "_", with: " ")
            return words.prefix(1).uppercased() + words.dropFirst()
        }.joined(separator: " › ")
        // Everything below a dictionary-typed key is an entry the owner or the calendar named: never a key of ours.
        let dictionaryDepth = segs.indices.first { dictionaryPaths.contains(segs[...$0].joined(separator: ".")) }
        let underDictionary = dictionaryDepth.map { $0 < segs.count - 1 } ?? false
        let logPath = segs.enumerated().map { i, seg in
            if let d = dictionaryDepth, i > d { return "<entry>" }
            return isIdentifier(seg) ? seg : "<entry>"
        }.joined(separator: ".")
        let echoable = !underDictionary && [old, new].allSatisfy { v in
            switch v {
            case nil, .bool?, .number?: return true
            case .string(let s)?: return enumKeys.contains(segs.last ?? "") && isEchoable(s)
            default: return false
            }
        }
        let logText = echoable ? "\(logPath): \(old.map(logDisplay) ?? "—") → \(new.map(logDisplay) ?? "—")"
                               : "\(logPath): changed"
        let oldText = old.map(display)
        var newText = new.map(display)
        // Two lists or tables that differ but read the same ("1 entries" twice) must not look unchanged.
        if let o = oldText, let n = newText, o == n, old != new { newText = n + " (contents differ)" }
        return Change(segments: segs, label: label, old: oldText, new: newText, isPrivate: !echoable, logText: logText)
    }

    private static func number(_ d: Double) -> String {
        d == d.rounded() && abs(d) < 1e15 ? String(Int(d)) : String(d)
    }

    private static func logDisplay(_ v: JSONValue) -> String {
        switch v {
        case .bool(let b): return b ? "on" : "off"
        case .number(let d): return number(d)
        case .string(let s): return s.isEmpty ? "empty" : s
        default: return "changed"
        }
    }

    /// On-screen form of a value (may contain private text).
    static func display(_ v: JSONValue) -> String {
        switch v {
        case .null: return "none"
        case .bool(let b): return b ? "on" : "off"
        case .number(let d): return number(d)
        case .string(let s): return s.isEmpty ? "empty" : (ConfigTransfer.clean(s) .isEmpty ? "empty" : ConfigTransfer.clean(s))
        case .array(let a):
            if a.isEmpty { return "none" }
            let scalars = a.compactMap { e -> String? in
                switch e { case .array, .object, .null: return nil default: return display(e) }
            }
            return scalars.count == a.count ? display(.string(scalars.joined(separator: ", "))) : "\(a.count) entries"
        case .object(let o): return o.isEmpty ? "none" : "\(o.count) entries"
        }
    }
}

// MARK: - Backups

public enum ConfigBackups {
    public static let maxBackups = 20
    /// How a backup file is written (a seam for the failure test): the default writes atomically and sets 0600.
    public typealias BackupWriter = (_ data: Data, _ url: URL) throws -> Void

    public struct SaveReport: Equatable {
        public var backupWritten = false
        public var backupFailed = false
        public var pruned = 0
        /// Set only when something went wrong: a line for the activity log (a code, never text of the settings).
        public var logLine: String?
    }

    public struct Entry: Identifiable {
        public let url: URL
        /// When the backup was made (from its name, UTC).
        public let date: Date
        public let stamp: String
        public let sequence: Int
        /// nil = cannot be read as a Distavo config: listed, never restorable.
        public let config: Config?
        /// How many settings differ from the config it was listed against; nil when unreadable.
        public let differsFromCurrent: Int?
        public var id: String { url.lastPathComponent }
        public var isReadable: Bool { config != nil }
    }

    public static func folder(for configURL: URL) -> URL {
        configURL.deletingLastPathComponent().appendingPathComponent("config-backups", isDirectory: true)
    }

    static let defaultWriter: BackupWriter = { data, url in
        try data.write(to: url, options: .atomic)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
    }

    // MARK: Save

    /// `Config.save` plus a backup of the bytes it replaces. The config is written whatever the backup does.
    @discardableResult
    public static func save(_ cfg: Config, to url: URL, now: Date = Date(), fileManager fm: FileManager = .default,
                            backupWriter: BackupWriter? = nil) throws -> SaveReport {
        let newData = try Config.encodedData(cfg)
        var report = SaveReport()
        if fm.fileExists(atPath: url.path), let previous = try? Data(contentsOf: url), previous != newData {
            do {
                let kept = try keepBytes(previous, configURL: url, now: now, fileManager: fm, writer: backupWriter ?? defaultWriter)
                report.backupWritten = kept.written
                report.pruned = kept.pruned
            } catch {
                report.backupFailed = true
                let e = error as NSError
                report.logLine = "Settings backup failed (\(e.domain) \(e.code)); the settings were saved anyway"
            }
        } else if fm.fileExists(atPath: url.path), (try? Data(contentsOf: url)) == nil {
            report.backupFailed = true
            report.logLine = "Settings backup failed (the current file could not be read); the settings were saved anyway"
        }
        try Config.writeProtected(newData, to: url, fileManager: fm)
        return report
    }

    /// Keep the file as it is now, unless it is already the newest backup. Throws when it cannot.
    @discardableResult
    static func keepCurrent(configURL: URL, now: Date, fileManager fm: FileManager = .default,
                            writer: BackupWriter? = nil) throws -> (written: Bool, pruned: Int) {
        guard fm.fileExists(atPath: configURL.path) else { return (false, 0) }
        return try keepBytes(try Data(contentsOf: configURL), configURL: configURL, now: now, fileManager: fm,
                             writer: writer ?? defaultWriter)
    }

    private static func keepBytes(_ data: Data, configURL: URL, now: Date, fileManager fm: FileManager,
                                  writer: BackupWriter) throws -> (written: Bool, pruned: Int) {
        let dir = folder(for: configURL)
        try fm.createDirectory(at: dir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let named = namedBackups(in: dir, fileManager: fm)
        if let newest = named.first, (try? Data(contentsOf: newest.url)) == data { return (false, 0) }
        // Never older than the newest backup: if the clock moved BACK, a stamp from `now` would file this backup (the
        // newest write) among the oldest, where it lists last and the next prune removes it first. The name then
        // carries the newest earlier stamp and a higher sequence, so the order of the names is the order of the writes.
        let stamp = max(stampString(now), named.first?.stamp ?? "")
        let sameStamp = named.filter { $0.stamp == stamp }.map(\.sequence).max() ?? 0
        let name = sameStamp == 0 ? "watcher-config-\(stamp).json" : "watcher-config-\(stamp)-\(sameStamp + 1).json"
        try writer(data, dir.appendingPathComponent(name))
        var pruned = 0
        for old in namedBackups(in: dir, fileManager: fm).dropFirst(maxBackups) {
            if (try? fm.removeItem(at: old.url)) != nil { pruned += 1 }
        }
        return (true, pruned)
    }

    // MARK: List and restore

    private struct Named { let url: URL; let stamp: String; let sequence: Int }
    private static let namePattern = try! NSRegularExpression(pattern: #"^watcher-config-(\d{8}-\d{6})(?:-(\d+))?\.json$"#)

    /// Backup files by name, newest first (stamp, then sequence).
    private static func namedBackups(in dir: URL, fileManager fm: FileManager) -> [Named] {
        let names = (try? fm.contentsOfDirectory(atPath: dir.path)) ?? []
        return names.compactMap { n -> Named? in
            let r = NSRange(n.startIndex..., in: n)
            guard let m = namePattern.firstMatch(in: n, range: r), let sr = Range(m.range(at: 1), in: n) else { return nil }
            var seq = 1
            if m.range(at: 2).location != NSNotFound, let qr = Range(m.range(at: 2), in: n) { seq = Int(n[qr]) ?? 1 }
            return Named(url: dir.appendingPathComponent(n), stamp: String(n[sr]), sequence: seq)
        }.sorted { ($0.stamp, $0.sequence) > ($1.stamp, $1.sequence) }
    }

    private static func formatter() -> DateFormatter {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = TimeZone(identifier: "UTC")
        f.dateFormat = "yyyyMMdd-HHmmss"
        return f
    }
    static func stampString(_ d: Date) -> String { formatter().string(from: d) }

    /// The backups, newest first (at most the newest 50 files are read), each with how many settings differ from `current`.
    public static func list(configURL: URL, current: Config, fileManager fm: FileManager = .default) -> [Entry] {
        let f = formatter()
        return namedBackups(in: folder(for: configURL), fileManager: fm).prefix(50).map { n in
            let cfg = readable(n.url)
            return Entry(url: n.url, date: f.date(from: n.stamp) ?? .distantPast, stamp: n.stamp, sequence: n.sequence,
                         config: cfg, differsFromCurrent: cfg.map { ConfigDiff(from: current, to: $0).count })
        }
    }

    private static func readable(_ url: URL) -> Config? {
        guard let data = try? ConfigTransfer.readFile(at: url) else { return nil }
        return try? ConfigTransfer.validatedConfig(from: data, ownFile: true).config
    }

    /// Put an earlier version back. The current file is kept as a backup first (refused when that fails), then
    /// replaced atomically by the backup's own bytes.
    @discardableResult
    public static func restore(_ entry: Entry, configURL: URL, recordingInProgress: Bool = false, now: Date = Date(),
                               fileManager fm: FileManager = .default, backupWriter: BackupWriter? = nil) throws -> Config {
        guard !recordingInProgress else { throw ConfigTransferError.recordingInProgress }
        guard entry.config != nil, let data = try? ConfigTransfer.readFile(at: entry.url),
              let valid = try? ConfigTransfer.validatedConfig(from: data, ownFile: true) else { throw ConfigTransferError.unreadableBackup }
        do { try keepCurrent(configURL: configURL, now: now, fileManager: fm, writer: backupWriter) }
        catch { throw ConfigTransferError.backupFailed }
        // The canonical encoding of what was restored, not the backup's own bytes: the running app persists the config it
        // applies the same way, and a hand-written or older-format backup would otherwise be re-encoded (and backed up
        // again) by that second write. Now it is one write and the app's save changes nothing.
        try Config.writeProtected(try Config.encodedData(valid.config), to: configURL, fileManager: fm)
        return valid.config
    }
}

// MARK: - Export / import / defaults

public enum ConfigTransfer {
    public static let maxImportBytes = 1_000_000

    /// What this edition and Mac can use.
    public struct Platform: Equatable, Sendable {
        public var embeddedSupported: Bool
        /// False in the App Store edition: its folders are sandbox bookmarks, a path from a file would not open.
        public var allowsFolderImport: Bool
        /// The edition: keys of features it does not have are kept as they are, without a word (`FeatureCatalog.keys(notIn:)`).
        public var edition: TourEdition
        public init(embeddedSupported: Bool, allowsFolderImport: Bool, edition: TourEdition = .direct) {
            self.embeddedSupported = embeddedSupported; self.allowsFolderImport = allowsFolderImport; self.edition = edition
        }
    }

    public struct ImportOptions: Equatable {
        /// The ids of the requests the owner ticked: a config path (a folder, a server address), a name from
        /// `consentKeys`, or `host:<name>`.
        public var consent: Set<String> = []
        public init() {}
    }

    /// One thing a file may only switch on when ticked (the group's id is also the id of its tick).
    public struct ConsentKey: Equatable, Sendable {
        public let path: String
        public let label: String
    }

    public struct Held: Equatable {
        public enum Reason: Equatable { case machineBound, folder, consentNotTicked }
        public let path: String
        public let label: String
        public let reason: Reason
    }

    public struct ConsentRequest: Equatable {
        public enum Kind: Equatable { case switchOn, destination, folder }
        public let path: String
        public let label: String
        /// What the file wants (on-screen form, cleaned).
        public let wants: String
        public let ticked: Bool
        public let kind: Kind
        init(path: String, label: String, wants: String, ticked: Bool, kind: Kind = .switchOn) {
            self.path = path; self.label = label; self.wants = wants; self.ticked = ticked; self.kind = kind
        }
    }

    /// How a preview was made, so the same decision can be made again against the config as it is later.
    struct Recipe {
        enum Kind { case importedFile(Config), restoreDefaults, restoreBackup(Config) }
        let kind: Kind
        let options: ImportOptions
        let platform: Platform
        let extraNotes: [String]
    }

    public struct Preview {
        public let proposed: Config
        public let diff: ConfigDiff
        public let heldBack: [Held]
        public let consentRequests: [ConsentRequest]
        public let notes: [String]
        let recipe: Recipe?

        /// The line the sheet shows when the diff is empty. A file whose every change needs a tick also has an empty diff
        /// until one is ticked, and "Nothing would change." would then hide the boxes' purpose.
        public var emptyDiffText: String {
            consentRequests.isEmpty ? "Nothing would change." : "Nothing changes until you tick one of the boxes above."
        }

        init(proposed: Config, diff: ConfigDiff, heldBack: [Held], consentRequests: [ConsentRequest], notes: [String], recipe: Recipe? = nil) {
            self.proposed = proposed; self.diff = diff; self.heldBack = heldBack
            self.consentRequests = consentRequests; self.notes = notes; self.recipe = recipe
        }

        /// The same preview decided again against `current` (the config as it is NOW, after a menu item or a toggle
        /// changed something while the sheet was open). Apply writes this one, so what is written is what was decided
        /// against the live config, never a copy that went stale.
        public func refreshed(against current: Config) throws -> Preview {
            guard let recipe else { return self }
            switch recipe.kind {
            case .importedFile(let incoming):
                return try ConfigTransfer.proposal(incoming: incoming, current: current, options: recipe.options,
                                                   platform: recipe.platform, extraNotes: recipe.extraNotes)
            case .restoreDefaults:
                return ConfigTransfer.restoreDefaultsPreview(current: current, options: recipe.options, platform: recipe.platform)
            case .restoreBackup(let cfg):
                return Preview(proposed: cfg, diff: ConfigDiff(from: current, to: cfg), heldBack: [], consentRequests: [],
                               notes: [], recipe: recipe)
            }
        }
    }

    // The lists in the header comment, as dotted paths (a path names a whole subtree).
    static let machineBound: [String] = [
        "day_mode.allowed_machine", "day_mode.allowed_on", "benchmark", "calendar.calendars",
        "schedule.series_rules", "schedule.occurrence_choices",
        // Global shortcuts are a per-Mac habit and can clash with another Mac's apps: the file's are never imported.
        "recording.record_hotkey_enabled", "recording.record_hotkey",
        "recording.bookmark_hotkey_enabled", "recording.bookmark_hotkey",
        "recording.new_meeting_hotkey_enabled", "recording.new_meeting_hotkey",
    ]
    static let folderBound: [String] = [
        "recordings_dir", "notes_dir", "work_dir", "notes.vault_dir", "notes.vault_subfolder",
        "sales_export.folder", "live_assist.cue_cards_folder",
    ]
    /// Each folder is its own tick.
    public static var folderPaths: [String] { folderBound }

    /// The groups an import may only switch on when ticked (see `ConfigConsent.swift`).
    public static let consentKeys: [ConsentKey] = ConsentGroups.all.map { ConsentKey(path: $0.id, label: $0.label) }

    private static func segs(_ path: String) -> [String] { path.components(separatedBy: ".") }

    /// Every string leaf whose key is `url` or ends in `_url`, as (dotted path, value), in path order.
    static func serverAddresses(in json: JSONValue, prefix: [String] = []) -> [(path: String, url: String)] {
        guard case .object(let fields) = json else { return [] }
        var found: [(path: String, url: String)] = []
        for key in fields.keys.sorted() {
            let here = prefix + [key]
            switch fields[key] {
            case .string(let s)? where key == "url" || key.hasSuffix("_url"): found.append((here.joined(separator: "."), s))
            case .object?: found += serverAddresses(in: fields[key] ?? .null, prefix: here)
            default: break
            }
        }
        return found
    }
    private static func label(_ path: String) -> String {
        ConfigDiff(fromJSON: .object([:]), toJSON: JSONValue.object([:]).setting(segs(path), to: .bool(true))).changes.first?.label ?? path
    }
    /// Text from a file, as it may be shown: no control or bidi characters, capped.
    static func clean(_ s: String, max: Int = 160) -> String { DeferredQuestionContext.cleanText(s, max: max) ?? "" }

    private static let folderNames: [String: String] = [
        "recordings_dir": "Recordings folder", "notes_dir": "Notes folder", "work_dir": "Work folder",
        "notes.vault_dir": "Obsidian vault folder", "notes.vault_subfolder": "Subfolder inside the vault",
        "sales_export.folder": "Sales hand-off folder", "live_assist.cue_cards_folder": "Cue cards folder",
    ]
    /// The path this Mac would really use (a bare name lives under the data folder), or the words for none.
    private static func folderText(_ path: String, _ v: JSONValue?) -> String {
        guard case .string(let s)? = v, !s.trimmingCharacters(in: .whitespaces).isEmpty else { return "none (switched off)" }
        if path == "notes.vault_subfolder" { return clean(s) }   // relative to the vault, not to the data folder
        return clean(Config.resolvePath(s).path)
    }

    // MARK: Test hook

    public static let testImportFileKey = "DISTAVO_TEST_IMPORT_FILE"

    /// The file `DISTAVO_TEST_IMPORT_FILE` names, for the UI smoke check (`apple/scripts/ui-smoke`): the Settings file
    /// section opens its import preview on it, as if it had been picked in the file panel (which cannot be driven without
    /// posting key or mouse events). Only a DEBUG build with a test home (`DISTAVO_TEST_HOME`) ever returns a file.
    public static func testImportFile(environment: [String: String] = ProcessInfo.processInfo.environment,
                                      isTestHome: Bool = LiveTestAudio.isTestHome) -> URL? {
        #if DEBUG
        guard isTestHome, let p = environment[testImportFileKey], !p.isEmpty else { return nil }
        return URL(fileURLWithPath: p)
        #else
        return nil
        #endif
    }

    // MARK: Reading a file

    /// Reads a file of at most `maxImportBytes`; refuses a bigger one without reading it all.
    public static func readFile(at url: URL) throws -> Data {
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        let data = try handle.read(upToCount: maxImportBytes + 1) ?? Data()
        if data.count > maxImportBytes { throw ConfigTransferError.tooLarge }
        return data
    }

    /// Positive test that the bytes are a Distavo config: decoding alone accepts any JSON object (every field is
    /// tolerant), so require several known top-level keys, of the right kind, and not mostly foreign ones.
    /// `ownFile`: a backup of this Mac's own settings, which the app loaded fine whatever it held (a hand-written
    /// one-key file, even `{}`): one known key (or an empty object) is enough there; an import needs two.
    static func validatedConfig(from data: Data, ownFile: Bool = false) throws -> (config: Config, json: JSONValue) {
        if data.count > maxImportBytes { throw ConfigTransferError.tooLarge }
        guard let tree = try? JSONValue.parse(data) else { throw ConfigTransferError.notJSON }
        guard case .object(let top) = tree, let defaults = try? JSONValue(encoding: Config()),
              case .object(let known) = defaults else { throw ConfigTransferError.notAConfig }
        let present = top.keys.filter { known[$0] != nil }
        guard present.count >= (ownFile ? 1 : 2) || (ownFile && top.isEmpty), present.count * 2 >= top.count,
              present.allSatisfy({ top[$0]?.kind == known[$0]?.kind }) else { throw ConfigTransferError.notAConfig }
        guard let cfg = try? JSONDecoder().decode(Config.self, from: data) else { throw ConfigTransferError.notAConfig }
        return (cfg, tree)
    }

    // MARK: Export

    /// The config as a file the owner keeps: exactly what is saved, minus this Mac's day-mode permission
    /// (a hash of the hardware id, meaningless elsewhere and not worth carrying in a file that gets shared).
    public static func exportData(_ cfg: Config) throws -> Data {
        var c = cfg
        c.dayMode.allowedMachine = ""
        c.dayMode.allowedOn = ""
        return try Config.encodedData(c)
    }

    /// Validates and decodes a file (the same deep-merge-onto-defaults decode as loading the config).
    public static func readImport(from data: Data) throws -> Config { try validatedConfig(from: data).config }

    // MARK: Import

    /// A picked file, read and validated (off the main actor: `read` blocks on the disk and the file may be on a
    /// network volume). Carries only the decoded config.
    public struct Incoming: @unchecked Sendable {
        let config: Config
        public static func read(from url: URL) throws -> Incoming {
            Incoming(config: try ConfigTransfer.readImport(from: try ConfigTransfer.readFile(at: url)))
        }
    }

    public static func preview(importing incoming: Incoming, into current: Config, options: ImportOptions = ImportOptions(),
                               platform: Platform) throws -> Preview {
        try proposal(incoming: incoming.config, current: current, options: options, platform: platform, extraNotes: [])
    }
    public static func preview(importing data: Data, into current: Config, options: ImportOptions = ImportOptions(),
                               platform: Platform) throws -> Preview {
        try proposal(incoming: try validatedConfig(from: data).config, current: current, options: options,
                     platform: platform, extraNotes: [])
    }

    /// "Start again with the settings of a new install": `recommendedForThisMac`, keeping the folders and the owner,
    /// under the same rule as an import: a new install's defaults that act on their own (shrink recordings, stop a
    /// forgotten recording) are held until ticked.
    public static func restoreDefaultsPreview(current: Config, options: ImportOptions = ImportOptions(), platform: Platform) -> Preview {
        let fresh = Config.recommendedForThisMac(embeddedSupported: platform.embeddedSupported)
        var json = (try? JSONValue(encoding: fresh)) ?? .null
        let cur = (try? JSONValue(encoding: current)) ?? .null
        for path in folderBound + ["note_owner", "user_speaker"] { json = json.setting(segs(path), to: cur.value(at: segs(path))) }
        let wanted = (try? json.decodedConfig()) ?? fresh
        let notes = ["Your folders and your name stay as they are."]
        let recipe = Recipe(kind: .restoreDefaults, options: options, platform: platform, extraNotes: notes)
        if let p = try? proposal(incoming: wanted, current: current, options: options, platform: platform, extraNotes: notes,
                                 source: .restoreDefaults, recipe: recipe) { return p }
        return Preview(proposed: current, diff: ConfigDiff(from: current, to: current), heldBack: [], consentRequests: [],
                       notes: notes, recipe: recipe)
    }

    /// What restoring an earlier version changes: the whole backup is put back (it is this Mac's own file, so nothing is held).
    public static func restorePreview(_ entry: ConfigBackups.Entry, current: Config) -> Preview? {
        guard let cfg = entry.config else { return nil }
        let recipe = Recipe(kind: .restoreBackup(cfg), options: ImportOptions(), platform: Platform(embeddedSupported: true, allowsFolderImport: true), extraNotes: [])
        return Preview(proposed: cfg, diff: ConfigDiff(from: current, to: cfg), heldBack: [], consentRequests: [], notes: [], recipe: recipe)
    }

    enum Source { case importedFile, restoreDefaults }

    /// The one place that decides what an import (or Restore Defaults) writes. Order: clamp, keys of features this
    /// edition lacks, per-Mac keys (import only), folders, built-in engine fallback, server addresses, then the
    /// consent groups and effective destinations until nothing more has to be put back (reverting one key can change
    /// what another one does, so it repeats; it always ends: every pass either reverts something or stops).
    static func proposal(incoming: Config, current: Config, options: ImportOptions, platform: Platform,
                         extraNotes: [String], source: Source = .importedFile, recipe: Recipe? = nil,
                         settlePasses: Int = 8) throws -> Preview {
        var wanted = incoming
        wanted.minRecordingSeconds = min(max(wanted.minRecordingSeconds, 0), 120)   // what Settings offers
        let inJSON = try JSONValue(encoding: wanted)
        let curJSON = try JSONValue(encoding: current)
        var json = inJSON
        var held: [Held] = []
        var requests: [ConsentRequest] = []
        var asked = Set<String>()
        var notes = extraNotes

        func keepCurrent(_ path: String, _ reason: Held.Reason?) {
            let p = segs(path)
            if inJSON.value(at: p) != curJSON.value(at: p), let reason { held.append(Held(path: path, label: label(path), reason: reason)) }
            json = json.setting(p, to: curJSON.value(at: p))
        }
        // A feature this edition does not have: its keys stay as they are, silently (no row, no tick).
        for path in FeatureCatalog.keys(notIn: platform.edition).sorted() { keepCurrent(path, nil) }
        if source == .importedFile { for path in machineBound { keepCurrent(path, .machineBound) } }
        for path in folderBound {
            let p = segs(path)
            let wantedValue = inJSON.value(at: p), have = curJSON.value(at: p)
            json = json.setting(p, to: have)
            guard wantedValue != have, source == .importedFile else { continue }
            guard platform.allowsFolderImport else { held.append(Held(path: path, label: label(path), reason: .folder)); continue }
            let ticked = options.consent.contains(path)
            let name = folderNames[path] ?? label(path)
            requests.append(ConsentRequest(path: path, label: "Use the file's \(name.lowercased())", wants: folderText(path, wantedValue),
                                           ticked: ticked, kind: .folder))
            asked.insert(path)
            if ticked { json = json.setting(p, to: wantedValue) } else { held.append(Held(path: path, label: label(path), reason: .folder)) }
        }

        var work = try json.decodedConfig()
        var fellBack = false
        func normalise() {
            if work.transcribe.backend == "embedded" && !platform.embeddedSupported { work.transcribe.backend = "server"; fellBack = true }
        }
        func revert(_ step: ConsentRevert) {
            switch step {
            case .key(let path):
                let now = (try? JSONValue(encoding: work)) ?? .null
                if let d = try? now.setting(segs(path), to: curJSON.value(at: segs(path))).decodedConfig() { work = d }
            case .whenDone(let action):
                if !current.whenDone.contains(action) { work.whenDone.removeAll { $0 == action } }
            }
            normalise()
        }
        normalise()

        // A server address is where recordings and transcripts are sent: a file never points this Mac at another
        // machine unasked. Any string leaf named `url` / `*_url` (so a future endpoint key is covered) that differs
        // from this Mac's and is not this Mac itself is kept as it is unless the owner ticks it, host shown.
        var allowedHosts = Set<String>()
        for (path, url) in serverAddresses(in: (try? JSONValue(encoding: wanted)) ?? inJSON) {
            guard !url.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, .string(url) != curJSON.value(at: segs(path)),
                  !NetworkScope.isLoopbackHost(url) else { continue }
            let ticked = options.consent.contains(path)
            let host = clean(NetworkScope.hostOf(url).flatMap { $0.isEmpty ? nil : $0.lowercased() } ?? "an address that cannot be read", max: 80)
            let text = "Send recordings or transcripts to another machine: \(host) (\(label(path)))"
            requests.append(ConsentRequest(path: path, label: text, wants: clean(url), ticked: ticked, kind: .destination))
            asked.insert(path)
            if ticked { allowedHosts.insert(host) } else {
                held.append(Held(path: path, label: text, reason: .consentNotTicked))
                revert(.key(path))
            }
        }

        // Consent groups and effective destinations, until stable.
        let currentHosts = Set(ConsentDestinations.receivers(current).keys)
        for _ in 0..<max(0, settlePasses) {
            var changed = false
            for g in ConsentGroups.all where g.moves(current, work) {
                let ticked = options.consent.contains(g.id)
                if !asked.contains(g.id) {
                    asked.insert(g.id)
                    requests.append(ConsentRequest(path: g.id, label: g.label, wants: clean(g.wants(current, work)), ticked: ticked))
                    if !ticked { held.append(Held(path: g.id, label: g.label, reason: .consentNotTicked)) }
                }
                guard !ticked else { continue }
                for step in g.revert { revert(step); if !g.moves(current, work) { break } }
                changed = true
            }
            let receivers = ConsentDestinations.receivers(work)
            for host in receivers.keys.sorted() where !currentHosts.contains(host) {
                let id = "host:\(host)"
                if allowedHosts.contains(host) || options.consent.contains(id) { continue }
                let shownHost = clean(host, max: 80)
                if !asked.contains(id) {
                    asked.insert(id)
                    let text = "Send recordings or transcripts to \(shownHost)"
                    requests.append(ConsentRequest(path: id, label: text, wants: (receivers[host] ?? []).joined(separator: ", "),
                                                   ticked: false, kind: .destination))
                    held.append(Held(path: id, label: text, reason: .consentNotTicked))
                }
                // The smallest change that stops it: one routing key if one is enough, else all of them in order.
                var done = false
                for step in ConsentDestinations.routing {
                    let saved = work; revert(step)
                    if ConsentDestinations.receivers(work)[host] == nil { done = true; break }
                    work = saved
                }
                if !done { for step in ConsentDestinations.routing { revert(step); if ConsentDestinations.receivers(work)[host] == nil { break } } }
                changed = true
            }
            if !changed { break }
        }
        // Fail closed. The loop above is a best effort for the combinations it knows; this is the guarantee. If anything
        // that needs a tick still stands unticked (a group that moves, a host that would receive data and is neither
        // this Mac's today nor ticked), every routing key, every unticked address and every unticked group goes back to
        // this Mac's values; if even that leaves one, nothing at all comes across.
        func violations() -> Bool {
            if ConsentGroups.all.contains(where: { !options.consent.contains($0.id) && $0.moves(current, work) }) { return true }
            return ConsentDestinations.receivers(work).keys.contains {
                !currentHosts.contains($0) && !allowedHosts.contains($0) && !options.consent.contains("host:\($0)")
            }
        }
        if violations() {
            for step in ConsentDestinations.routing { revert(step) }
            for (path, _) in serverAddresses(in: (try? JSONValue(encoding: wanted)) ?? inJSON) where !options.consent.contains(path) { revert(.key(path)) }
            for g in ConsentGroups.all where !options.consent.contains(g.id) { for step in g.revert { revert(step) } }
            if violations() { work = current; normalise() }
            notes.append("Some settings in this file could not be checked safely, so this Mac kept its own for them.")
        }
        if fellBack { notes.append("The built-in transcription engine needs an Apple Silicon Mac, so this Mac keeps using a WhisperX server.") }
        return Preview(proposed: work, diff: ConfigDiff(from: current, to: work), heldBack: held, consentRequests: requests,
                       notes: notes.map { clean($0, max: 300) },
                       recipe: recipe ?? Recipe(kind: .importedFile(incoming), options: options, platform: platform, extraNotes: extraNotes))
    }

    // MARK: Apply

    /// Write what the preview showed: the file being replaced is kept as a backup first (refused when that fails),
    /// and nothing is written while a recording runs.
    @discardableResult
    public static func apply(_ preview: Preview, configURL: URL, recordingInProgress: Bool = false, now: Date = Date(),
                             fileManager fm: FileManager = .default, backupWriter: ConfigBackups.BackupWriter? = nil) throws -> Config {
        guard !recordingInProgress else { throw ConfigTransferError.recordingInProgress }
        do { try ConfigBackups.keepCurrent(configURL: configURL, now: now, fileManager: fm, writer: backupWriter) }
        catch { throw ConfigTransferError.backupFailed }
        try ConfigBackups.save(preview.proposed, to: configURL, now: now, fileManager: fm, backupWriter: backupWriter)
        return preview.proposed
    }
}
