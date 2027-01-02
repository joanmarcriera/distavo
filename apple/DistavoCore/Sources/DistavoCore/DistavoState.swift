import Foundation

/// Default supported input extensions (mirrors `pipeline.SUPPORTED_EXTENSIONS`).
public let supportedExtensions: Set<String> = [
    ".wav", ".m4a", ".mp3", ".opus", ".ogg", ".flac", ".aac", ".m4b",
    ".mov", ".mp4", ".m4v", ".3gp", ".webm", ".mkv",
]

/// Port of `meeting_pipeline/state.py`: deterministic naming, marker files, and
/// pending-file detection. Named `DistavoState` to avoid clashing with SwiftUI's
/// `State`.
public enum DistavoState {

    private static let unsafeRegex = try! NSRegularExpression(pattern: "[^A-Za-z0-9_.-]+")

    private static func subUnsafe(_ s: String) -> String {
        let ns = s as NSString
        return unsafeRegex.stringByReplacingMatches(
            in: s, range: NSRange(location: 0, length: ns.length), withTemplate: "_")
    }

    private static func stripEdges(_ s: String) -> String {
        s.trimmingCharacters(in: CharacterSet(charactersIn: "._-"))
    }

    /// Sanitise a raw file name into a safe stem (strips a trailing extension
    /// only when the name has a dot and no slash).
    public static func safeStem(_ name: String) -> String {
        let stem: String
        if name.contains(".") && !name.contains("/") {
            stem = (name as NSString).deletingPathExtension
        } else {
            stem = name
        }
        let safe = stripEdges(subUnsafe(stem))
        return safe.isEmpty ? "recording" : safe
    }

    /// Sanitise an already-joined path component without re-stripping extensions.
    public static func sanitizeJoined(_ name: String) -> String {
        let safe = stripEdges(subUnsafe(name.replacingOccurrences(of: "/", with: "_")))
        return safe.isEmpty ? "recording" : safe
    }

    /// Subfolder-aware base name so same-named files in different folders don't
    /// collide, preserving internal dots (e.g. dated file names).
    public static func baseFor(recordingsDir: URL, path: URL) -> String {
        let relative = relativePath(recordingsDir: recordingsDir, path: path)
        let noExt = (relative as NSString).deletingPathExtension
        let parts = noExt.split(separator: "/").map(String.init)
        return parts.map(sanitizeJoined).joined(separator: "__")
    }

    /// `path` relative to `recordingsDir` (the file name alone when it is not
    /// under it) — the string `baseFor` sanitises.
    static func relativePath(recordingsDir: URL, path: URL) -> String {
        let root = recordingsDir.standardizedFileURL.path
        let full = path.standardizedFileURL.path
        if full != root, full.hasPrefix(root + "/") {
            return String(full.dropFirst(root.count + 1))
        }
        return path.lastPathComponent
    }

    // MARK: Same-base collisions (trust memo row 1)
    //
    // Sanitising is lossy: `a b.wav` and `a_b.wav` both reduce to the base
    // `a_b`, so one `.done` marker (or note) hides the other recording for
    // ever. `disambiguatedBases` resolves collisions only: every path whose
    // `baseFor` result is unique keeps exactly that base (existing bases are
    // never renamed); among colliding paths the first by sorted relative path
    // keeps the legacy base and each other one gets `-<8 hex>` derived from its
    // relative path (FNV-1a, no randomness, no clock), so the answer is the
    // same on every call and for any input order.

    /// The base to use for each of `paths` (the recordings of one folder),
    /// keyed by the path's relative path under `recordingsDir`.
    public static func disambiguatedBases(recordingsDir: URL, paths: [URL]) -> [String: String] {
        var byRelative: [String: String] = [:]   // relative path -> legacy base
        for path in paths {
            byRelative[relativePath(recordingsDir: recordingsDir, path: path)] =
                baseFor(recordingsDir: recordingsDir, path: path)
        }
        var groups: [String: [String]] = [:]     // legacy base -> relative paths
        for (relative, base) in byRelative { groups[base, default: []].append(relative) }

        var result: [String: String] = [:]
        var taken = Set(groups.keys)
        // Colliding groups in base order so a suffix that happens to clash is
        // resolved the same way every time.
        for base in groups.keys.sorted() {
            let members = groups[base]!.sorted()
            result[members[0]] = base
            for relative in members.dropFirst() {
                let hash = fnv1a64(relative)
                var candidate = "\(base)-\(String(format: "%08llx", hash >> 32))"
                if taken.contains(candidate) {
                    candidate = "\(base)-\(String(format: "%016llx", hash))"
                }
                var n = 2
                let stem = candidate
                while taken.contains(candidate) { candidate = "\(stem)-\(n)"; n += 1 }
                taken.insert(candidate)
                result[relative] = candidate
            }
        }
        return result
    }

    /// 64-bit FNV-1a over the UTF-8 bytes: stable across runs and machines
    /// (unlike `Hasher`, which is seeded per process).
    static func fnv1a64(_ s: String) -> UInt64 {
        var hash: UInt64 = 0xcbf29ce484222325
        for byte in s.utf8 {
            hash ^= UInt64(byte)
            hash = hash &* 0x100000001b3
        }
        return hash
    }

    /// Wait until a file's size stops changing. Testable via injected providers.
    public static func waitUntilStable(
        checks: Int = 3,
        delay: Double = 2.0,
        sizeProvider: () -> Int?,
        sleep: (Double) -> Void = { _ in }
    ) -> Bool {
        var lastSize = -1
        var stable = 0
        while stable < checks {
            guard let size = sizeProvider() else { return false }
            if size == lastSize {
                stable += 1
            } else {
                stable = 0
                lastSize = size
            }
            sleep(delay)
        }
        return true
    }

    /// Production wrapper over a real file URL.
    public static func waitUntilStable(_ url: URL, checks: Int = 3, delay: Double = 2.0) -> Bool {
        waitUntilStable(
            checks: checks, delay: delay,
            sizeProvider: {
                guard let attrs = try? FileManager.default.attributesOfItem(atPath: url.path),
                      let size = attrs[.size] as? Int else { return nil }
                return size
            },
            sleep: { Thread.sleep(forTimeInterval: $0) })
    }

    private static let deferredFormatter: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime]
        return f
    }()

    /// Marker/durability model: `<base>.processing|done|failed|deferred` under `stateDir`.
    public final class Store {
        public let stateDir: URL
        public let notesDir: URL
        private let fm = FileManager.default
        /// Called with a one-line description when a marker cannot be written (set once, before use).
        /// Default: print, the module's convention for diagnostics that must not touch the real log
        /// (see the comment in `Pipeline.processOne`); the app target can route it to `ActivityLog`.
        public var onIOFailure: ((String) -> Void)?

        public init(stateDir: URL, notesDir: URL) throws {
            self.stateDir = stateDir
            self.notesDir = notesDir
            try fm.createDirectory(at: stateDir, withIntermediateDirectories: true)
        }

        public func notePath(_ base: String) -> URL {
            notesDir.appendingPathComponent("\(base).md")
        }

        private func marker(_ base: String, _ suffix: String) -> URL {
            stateDir.appendingPathComponent("\(base).\(suffix)")
        }

        private func exists(_ url: URL) -> Bool { fm.fileExists(atPath: url.path) }
        private func write(_ text: String, _ url: URL) {
            do { try text.write(to: url, atomically: true, encoding: .utf8) } catch {
                // A lost marker means a finished file is processed again (or a failure forgotten): say so.
                let line = "cannot write marker \(url.lastPathComponent): \(error.localizedDescription)"
                if let onIOFailure { onIOFailure(line) } else { print("[Distavo] \(line)") }
            }
        }
        private func remove(_ url: URL) { try? fm.removeItem(at: url) }

        public func isDone(_ base: String) -> Bool { exists(notePath(base)) || exists(marker(base, "done")) }
        /// Distavo wrote a note with this work folder before.
        public var hasWrittenANote: Bool { !markers(suffix: "done").isEmpty }
        public func isProcessing(_ base: String) -> Bool { exists(marker(base, "processing")) }
        public func isFailed(_ base: String) -> Bool { exists(marker(base, "failed")) }
        /// True when `base` carries a `.tooshort` marker for the file as it
        /// is now. The marker records the file size it was set for, so a
        /// recording later replaced by a different file under the same name
        /// (a voice-memo app reusing a fixed name, a corrected re-take) is
        /// pending again rather than skipped forever — and is never the
        /// file the menu's "Delete" trashes. `currentSize` nil (file
        /// missing/unreadable) trusts the marker.
        public func isTooShort(_ base: String, currentSize: Int? = nil) -> Bool {
            guard let content = try? String(contentsOf: marker(base, "tooshort"), encoding: .utf8) else { return false }
            guard let currentSize else { return true }
            let lines = content.split(separator: "\n", omittingEmptySubsequences: false)
            guard lines.count >= 2, let recorded = Int(lines[1].trimmingCharacters(in: .whitespaces)) else { return true }
            return recorded == currentSize
        }

        // MARK: Too-short recordings (Vikunja #2185)
        //
        // A `.tooshort` marker is deliberately NOT a `.failed` marker: nothing
        // went wrong, there was just nothing worth transcribing (a mis-click
        // on Record, a 4 KB header-only WAV from an interrupted capture). The
        // menu lists these separately and offers to delete the file; "Process
        // now" clears them like any other marker so a raised threshold or a
        // replaced file is retried.

        /// Set `base` aside as too short to transcribe; the reason is shown in
        /// the menu (e.g. "4 s of audio, below the 15 s minimum"). `fileSize`
        /// fingerprints the file so `isTooShort(_:currentSize:)` can tell a
        /// replaced file from the one that was measured.
        public func markTooShort(_ base: String, _ reason: String, fileSize: Int? = nil) {
            write(reason + "\n" + (fileSize.map(String.init) ?? "") + "\n", marker(base, "tooshort"))
            clearProcessing(base)
            clearDeferred(base)
        }

        public func clearTooShort(_ base: String) { remove(marker(base, "tooshort")) }

        // MARK: Unreadable recordings (Vikunja #5283)
        //
        // A file whose conversion fails with the same message twice in a row will not start working by
        // being retried at every launch (two 7 Jul recordings logged "could not start reading" ~15 times).
        // `.convertfail` ("<message>\n<size>\n<count>") survives `retryFailed`; at the second identical
        // failure the base gets a terminal `.unreadable` marker ("<message>\n<size>"), which `iterPending`
        // skips while the file keeps its size and which only `clearUnreadable` (the menu's action) removes.

        /// Record a conversion failure; returns true when it was the second identical one in a row and the
        /// base is now terminal. A different message or file size restarts the count.
        @discardableResult
        public func recordConvertFailure(_ base: String, message: String, fileSize: Int?) -> Bool {
            let size = fileSize.map(String.init) ?? ""
            var count = 1
            if let old = try? String(contentsOf: marker(base, "convertfail"), encoding: .utf8) {
                let l = old.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
                if l.count >= 3, l[0] == message, l[1] == size, let n = Int(l[2]) { count = n + 1 }
            }
            write("\(message)\n\(size)\n\(count)\n", marker(base, "convertfail"))
            guard count >= 2 else { return false }
            write("\(message)\n\(size)\n", marker(base, "unreadable"))
            return true
        }

        /// Consecutive transient conversion failures (disk full, permission, offline volume) that end a
        /// recording's retries (drive d, #1793): without a cap a file that never converts for such a reason is
        /// retried at every launch for ever. The caller never counts a cancellation.
        public static let transientFailureCap = 5

        /// Failures closer together than this are one outage and count once. A transient conversion failure
        /// DEFERS (60 s, 120 s, ... backoff), so without the spacing five quick retries made an offline volume
        /// terminal within 15 minutes (j-branch review 2026-11-09); with it the cap means hours of failures.
        public static let transientCountSpacing: TimeInterval = 3600

        /// `.transientfail` ("<size>\n<count>\n<epoch of the last counted failure>"): the run of transient
        /// failures for the file at this size. Returns true when it reached `cap` and the base is now terminal
        /// (`.unreadable`, the #5283 state). A new file size restarts the run; a successful conversion
        /// (`clearTransientConvertFailures`) ends it; a failure within `transientCountSpacing` of the last
        /// counted one is not counted. A marker without the epoch line (older builds) counts as before.
        @discardableResult
        public func recordTransientConvertFailure(_ base: String, message: String, fileSize: Int?,
                                                  cap: Int = Store.transientFailureCap, now: Date = Date()) -> Bool {
            let size = fileSize.map(String.init) ?? ""
            var count = 1
            if let old = try? String(contentsOf: marker(base, "transientfail"), encoding: .utf8) {
                let l = old.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
                if l.count >= 2, l[0] == size, let n = Int(l[1]) {
                    if l.count >= 3, let last = Double(l[2]),
                       now.timeIntervalSince1970 - last < Store.transientCountSpacing {
                        return false   // same outage: neither counted nor re-stamped
                    }
                    count = n + 1
                }
            }
            write("\(size)\n\(count)\n\(Int(now.timeIntervalSince1970))\n", marker(base, "transientfail"))
            guard count >= cap else { return false }
            write("\(message) (failed \(count) times in a row)\n\(size)\n", marker(base, "unreadable"))
            return true
        }

        /// The conversion worked: the run of transient failures is over.
        public func clearTransientConvertFailures(_ base: String) { remove(marker(base, "transientfail")) }

        /// True when `base` is terminal for the file as it is now (same size rule as `isTooShort`).
        public func isUnreadable(_ base: String, currentSize: Int? = nil) -> Bool {
            guard let content = try? String(contentsOf: marker(base, "unreadable"), encoding: .utf8) else { return false }
            guard let currentSize else { return true }
            let lines = content.split(separator: "\n", omittingEmptySubsequences: false)
            guard lines.count >= 2, let recorded = Int(lines[1].trimmingCharacters(in: .whitespaces)) else { return true }
            return recorded == currentSize
        }

        public func clearUnreadable(_ base: String) {
            remove(marker(base, "unreadable")); remove(marker(base, "convertfail")); remove(marker(base, "transientfail"))
        }

        /// Release every terminal recording ("Process now" and the menu's Retry, Vikunja #5404). Not part
        /// of `retryFailed`, which also runs at launch and must keep a terminal file skipped (#5283); the
        /// `.convertfail` count goes too, so a still-broken file needs two fresh identical failures again.
        public func retryUnreadable() {
            removeMarkers(suffix: "unreadable")
            removeMarkers(suffix: "convertfail")
            removeMarkers(suffix: "transientfail")
        }

        // MARK: Held notes (`PipelineDeps.noteGate`)
        //
        // `.noteheld` (JSON, `HeldNote`): the recording is transcribed and its transcript saved, but its note has to
        // wait. Not a failure and not a deferral: "Process now" and Retry leave it alone (transcribing again would only
        // lose edits made to the transcript), and `Pipeline.writeHeldNote` writes the note from the saved transcript.
        // It stays through a failed or deferred attempt, so the next one starts from the transcript too.

        public func markHeld(_ base: String, _ held: HeldNote) {
            write((try? String(decoding: JSONEncoder().encode(held), as: UTF8.self)) ?? "{}", marker(base, "noteheld"))
            clearProcessing(base)
            clearDeferred(base)
        }

        public func held(_ base: String) -> HeldNote? {
            guard let data = try? Data(contentsOf: marker(base, "noteheld")) else { return nil }
            return (try? JSONDecoder().decode(HeldNote.self, from: data)) ?? HeldNote()   // unreadable: still held
        }

        /// Same size rule as `isTooShort`: another recording under the same name is a new one.
        public func isHeld(_ base: String, currentSize: Int? = nil) -> Bool {
            guard let held = held(base) else { return false }
            guard let currentSize, let recorded = held.fileSize else { return true }
            return recorded == currentSize
        }

        public func clearHeld(_ base: String) { remove(marker(base, "noteheld")) }

        /// Recordings whose note is waiting, sorted; one that failed since is listed as failed instead.
        public func heldBases() -> [String] {
            markers(suffix: "noteheld").map(\.base).filter { !isDone($0) && !isFailed($0) }
        }

        /// Terminal recordings with their reason: the menu's one line each, with a Move to Bin action.
        public func unreadableBases() -> [(base: String, reason: String)] { markers(suffix: "unreadable") }

        /// Every recording currently set aside as too short, with its reason,
        /// sorted by base name — the menu's "delete it?" list.
        public func tooShortBases() -> [(base: String, reason: String)] {
            markers(suffix: "tooshort")
        }

        private func markers(suffix: String) -> [(base: String, reason: String)] {
            let items = (try? fm.contentsOfDirectory(
                at: stateDir, includingPropertiesForKeys: nil)) ?? []
            return items
                .filter { $0.pathExtension == suffix }
                .map { url in
                    // First line only: `.tooshort` markers carry a size on line 2.
                    let reason = (try? String(contentsOf: url, encoding: .utf8))?
                        .split(separator: "\n", omittingEmptySubsequences: false).first
                        .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) } ?? ""
                    return (url.deletingPathExtension().lastPathComponent, reason)
                }
                .sorted { $0.0 < $1.0 }
        }

        /// "processing\n<pid>\n": the pid tells a crash (dead owner) from another Distavo still at work on a shared
        /// data folder (two editions, #6759).
        public func markProcessing(_ base: String, pid: Int32 = ProcessInfo.processInfo.processIdentifier) {
            write("processing\n\(pid)\n", marker(base, "processing"))
        }

        /// When `base`'s `.processing` marker was written, or nil (not being processed).
        public func processingStartedAt(_ base: String) -> Date? {
            (try? fm.attributesOfItem(atPath: marker(base, "processing").path))?[.modificationDate] as? Date
        }

        /// The pid recorded in `base`'s `.processing` marker, or nil (no marker, or one from an older build).
        public func processingOwner(_ base: String) -> Int32? {
            guard let text = try? String(contentsOf: marker(base, "processing"), encoding: .utf8) else { return nil }
            let lines = text.split(separator: "\n")
            return lines.count >= 2 ? Int32(lines[1].trimmingCharacters(in: .whitespaces)) : nil
        }

        /// Removes the `.processing` markers this process wrote (a normal quit, #6759); another process's stay.
        public func clearProcessingMarkers(ownedBy pid: Int32 = ProcessInfo.processInfo.processIdentifier) {
            for item in markers(suffix: "processing") where processingOwner(item.base) == pid {
                clearProcessing(item.base)
            }
        }
        public func clearProcessing(_ base: String) { remove(marker(base, "processing")) }
        /// Clear the `.failed` marker. A note file still sitting in the notes folder under a failed
        /// base is a leftover of a failed run (1.12-1.14 wrote the rejected summary there), not a
        /// result: left in place it made `isDone` true and a retry skipped the recording (Vikunja
        /// #2673). It is set aside as a `.prev-` backup (never deleted, and every listing skips it)
        /// so the retry really runs. A base with a `.done` marker keeps its note.
        public func clearFailed(_ base: String) {
            if exists(marker(base, "failed")), !exists(marker(base, "done")), exists(notePath(base)) {
                _ = try? NoteVersions.keepPrevious(note: notePath(base), now: Date())
            }
            remove(marker(base, "failed"))
        }

        public func markDone(_ base: String) {
            write("done\n", marker(base, "done"))
            clearProcessing(base)
            clearFailed(base)
            clearDeferred(base)
            clearTooShort(base)
            clearUnreadable(base)
            clearHeld(base)
        }

        public func markFailed(_ base: String, _ error: String) {
            write(error + "\n", marker(base, "failed"))
            clearProcessing(base)
            clearDeferred(base)
        }

        // MARK: Deferral backoff (I2)
        //
        // A `.deferred` marker holds "<RFC3339 not-before time> <attempt count>"
        // (e.g. "2026-09-10T12:00:00Z 3"). `iterPending` skips a base whose
        // not-before time is still in the future, so a dependency that keeps
        // failing (offline, a busy model folder) doesn't get hammered on every
        // scan; `Pipeline.processOne` grows the wait with the attempt count.

        /// The attempt count recorded in the current `.deferred` marker, or 0
        /// when there isn't one — the caller uses this *before* calling
        /// `markDeferred` to size the next backoff.
        public func deferredAttempt(_ base: String) -> Int {
            guard let content = try? String(contentsOf: marker(base, "deferred"), encoding: .utf8) else { return 0 }
            let parts = content.trimmingCharacters(in: .whitespacesAndNewlines).split(separator: " ")
            guard parts.count == 2, let n = Int(parts[1]) else { return 0 }
            return n
        }

        /// Record that `base` must not be retried before `now() + retryAfter`,
        /// bumping the stored attempt count by one (read via `deferredAttempt`
        /// beforehand to size `retryAfter` itself).
        /// `countsAsAttempt` false: a dependency that was not even asked (no summariser there) uses up no retry.
        public func markDeferred(_ base: String, retryAfter: TimeInterval, countsAsAttempt: Bool = true,
                                 now: () -> Date = Date.init) {
            let attempt = deferredAttempt(base) + (countsAsAttempt ? 1 : 0)
            let notBefore = now().addingTimeInterval(retryAfter)
            write("\(DistavoState.deferredFormatter.string(from: notBefore)) \(attempt)\n", marker(base, "deferred"))
        }

        /// The time `base` becomes eligible for retry again, or nil when it
        /// isn't deferred (or the marker is unreadable/corrupt).
        public func deferredUntil(_ base: String) -> Date? {
            guard let content = try? String(contentsOf: marker(base, "deferred"), encoding: .utf8) else { return nil }
            guard let first = content.trimmingCharacters(in: .whitespacesAndNewlines)
                .split(separator: " ").first else { return nil }
            return DistavoState.deferredFormatter.date(from: String(first))
        }

        public func clearDeferred(_ base: String) { remove(marker(base, "deferred")) }

        /// Recordings that are tried again later, sorted.
        public func deferredBases() -> [String] { markers(suffix: "deferred").map(\.base) }

        /// Every recording currently sitting on a `.failed` marker, with the
        /// error that was recorded, sorted by base name.
        ///
        /// A `.failed` marker persists until "Process now" clears it, and
        /// `iterPending` skips failed bases — so without a way to enumerate them
        /// a permanently-failed recording is invisible, discoverable only by
        /// noticing a missing note or reading the activity log.
        public func failedBases() -> [(base: String, error: String)] {
            markers(suffix: "failed").map { (base: $0.base, error: $0.reason) }
        }

        private func removeMarkers(suffix: String) {
            let items = (try? fm.contentsOfDirectory(
                at: stateDir, includingPropertiesForKeys: nil)) ?? []
            for url in items where url.pathExtension == suffix { remove(url) }
        }

        /// Remove leftover `.processing` markers without a verdict (call when nothing is running). The app calls
        /// it on a normal quit, so that only a crash leaves a marker for `setAsideInterrupted` to find.
        public func clearStaleProcessing() { removeMarkers(suffix: "processing") }

        /// The reason a recording that was being processed when Distavo stopped is set aside (#6759).
        public static let interruptedReason =
            "Distavo stopped unexpectedly while processing this recording, so it was set aside instead of being "
            + "tried again at launch. Choose Process now to try it once more."

        /// At launch (#6759): every `.processing` marker left behind means Distavo crashed (or was killed) on
        /// that recording, because a normal quit clears them (`clearStaleProcessing`). Retrying it at once is
        /// how a 4 h 21 min file crash-looped the app on every relaunch, so each such recording gets a `.failed`
        /// marker with `interruptedReason` and appears in the menu's failed list; "Process now" / Retry clear
        /// it as for any failure. Returns the bases set aside, sorted, so the caller can say so.
        ///
        /// A marker whose owner process is still running (another Distavo edition on the same data folder) is
        /// left alone; `isAlive` is injectable for tests.
        @discardableResult
        public func setAsideInterrupted(
            ownPID: Int32 = ProcessInfo.processInfo.processIdentifier,
            isAlive: (Int32) -> Bool = { kill($0, 0) == 0 || errno == EPERM }
        ) -> [String] {
            var setAside: [String] = []
            for base in markers(suffix: "processing").map(\.base) {
                if let owner = processingOwner(base), owner != ownPID, isAlive(owner) { continue }
                if isDone(base) { clearProcessing(base); continue }   // a done base keeps its note
                markFailed(base, Store.interruptedReason)            // also removes the `.processing` marker
                setAside.append(base)
            }
            return setAside
        }

        /// Clear all `.failed` (and stale `.processing`, `.deferred` and
        /// `.tooshort`) markers so every recording gets retried right away
        /// (the "Process now" path) rather than waiting out its backoff window.
        /// `includingNoSpeech`: also release the takes `SpeechGate` set aside without transcribing them. Only
        /// "Process now" asks for that; a Settings save or "Retry failed" must not send empty rooms to a speech model.
        public func retryFailed(includingNoSpeech: Bool = false) {
            for item in failedBases() { clearFailed(item.base) }     // sets leftover failed notes aside (#2673)
            removeMarkers(suffix: "failed")
            removeMarkers(suffix: "processing")
            removeMarkers(suffix: "deferred")
            for item in tooShortBases() where includingNoSpeech || item.reason != DayModeDisposal.keptNoSpeechDetected {
                clearTooShort(item.base)
            }
        }

    }

    /// The most recently modified note already on disk, if any.
    ///
    /// Lets the app seed its "last note" state at launch. Without this, the
    /// menu's "Open last note" / "Copy last transcript" stay disabled after
    /// every restart until a new recording happens to be processed — even when
    /// the notes folder is full of real notes.
    public static func newestNote(inNotesDir notesDir: URL) -> URL? {
        let keys: [URLResourceKey] = [.contentModificationDateKey, .isRegularFileKey]
        guard let entries = try? FileManager.default.contentsOfDirectory(
            at: notesDir, includingPropertiesForKeys: keys) else { return nil }
        return entries
            .filter { $0.pathExtension.lowercased() == "md" && !NoteVersions.isBackupName($0.lastPathComponent) }
            .compactMap { url -> (url: URL, date: Date)? in
                guard let v = try? url.resourceValues(forKeys: Set(keys)),
                      v.isRegularFile == true,
                      let date = v.contentModificationDate else { return nil }
                return (url, date)
            }
            .max { $0.date < $1.date }?
            .url
    }

    /// Size in bytes, or nil when unreadable.
    public static func fileSize(_ url: URL) -> Int? {
        (try? FileManager.default.attributesOfItem(atPath: url.path))?[.size] as? Int
    }

    /// List recordings still needing work (recursive, sorted, marker-filtered).
    /// `skippingHeld`: leave out recordings whose note is waiting (`Store.markHeld`), while it still has to. The default
    /// lists them, so a build that holds nothing back writes the notes an earlier one held.
    public static func iterPending(
        recordingsDir: URL, state: Store, extensions: Set<String> = supportedExtensions,
        skippingHeld: Bool = false, now: () -> Date = Date.init
    ) -> [URL] {
        let fm = FileManager.default
        guard let en = fm.enumerator(
            at: recordingsDir, includingPropertiesForKeys: [.isRegularFileKey]) else { return [] }
        var files: [URL] = []
        for case let url as URL in en {
            if (try? url.resourceValues(forKeys: [.isRegularFileKey]))?.isRegularFile == true {
                files.append(url)
            }
        }
        files.sort { $0.path < $1.path }

        var pending: [URL] = []
        for url in files {
            let ext = "." + url.pathExtension.lowercased()
            if !extensions.contains(ext) { continue }
            let base = baseFor(recordingsDir: recordingsDir, path: url)
            if state.isDone(base) || state.isProcessing(base) || state.isFailed(base) { continue }
            if state.isTooShort(base, currentSize: fileSize(url)) { continue }
            if state.isUnreadable(base, currentSize: fileSize(url)) { continue }
            if skippingHeld, state.isHeld(base, currentSize: fileSize(url)) { continue }

            if let until = state.deferredUntil(base), until > now() { continue }
            pending.append(url)
        }
        return pending
    }
}
