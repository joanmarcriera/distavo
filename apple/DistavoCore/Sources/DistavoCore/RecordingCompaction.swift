import AVFoundation
import Foundation

/// Lossless compaction of an existing recording to Apple Lossless (ALAC) - Vikunja #6670, owner's decision of
/// 2026-12-06. Opt-in and one file at a time; the originals are the owner's only copy of a meeting, so every
/// doubt is a refusal and a refused file is left exactly as it was.
///
/// **The file keeps its name, its `.wav` extension and its place.** The recorder's takes are already CAF
/// containers named `.wav` (`AVAudioFile` picks CAF for the `.wav.part` name; readers go by content), and ALAC
/// lives natively in CAF, so the compacted file is again a CAF with the same name. That is why nothing else
/// has to know: the base name (`DistavoState.baseFor` strips the extension and the same-base disambiguation hashes the
/// path), the `.state` markers, `.vault.json`, `DuplicateCallLink`, the extension guards in `Pipeline` (recording
/// start evidence needs `.wav`), the transcript viewer, Voices clips, recall aids and Split Recording all
/// keep finding the file exactly as before, and `iterPending` never sees a new recording.
///
/// What is converted, and what is not (decided 2026-12-06):
///  - 16-bit and 24-bit integer PCM: converted. ALAC holds them exactly.
///  - Float32 (every take before 1.24): converted only if EVERY sample is already exactly a 24-bit integer
///    value (x * 2^23 integral, in range); one sample that is not leaves the file alone. ALAC cannot hold float,
///    and rounding a float take to 24 or 16 bits is not lossless, so "lossless" would stop being true. The
///    consequence, measured on the owner's recordings, is that practically no Float32 take qualifies (the
///    call side is float arithmetic, and a balanced take has been multiplied by non-integer gains): they stay as
///    they are in this mode. The separate, plainly named lossy mode below exists for them (decided 2026-12-07).
///  - In this lossless mode only CAF containers (first bytes `caff`, what the recorder writes) qualify: a RIFF/BWF `.wav`
///    is never rewritten by it (the lossy mode below takes older WAVE takes under the recorder's exact name, nothing else).
///    An iCloud placeholder is never opened. Unknown free space refuses.
///  - Anything else (already ALAC, 32-bit integer, other codecs): left alone.
///
/// **Mode `.floatTo16Bit` ("Convert old recordings to 16-bit", owner's decision of 2026-12-07, NOT lossless).** Converts
/// Float32 takes only (every take before 1.24) to 16-bit Apple Lossless inside a CAF under the same `.wav` name, so
/// they shrink to roughly a quarter. The quantisation is what the recorder now does for new takes: Float32 buffers
/// written to a 16-bit file by AVFoundation. Measured 2026-12-07 on a synthetic ramp and random values in [-1.2, 1.2]
/// (400 000 samples): the result equals round-to-nearest of the clamped original in every sample (0 mismatches, 174 157
/// against truncation), maximum error 0.5 step, no dither. So verification asks for **half a 16-bit step**
/// (0.5/32768 + 1e-7), not one. 16/24-bit integer, ALAC, imported WAVE and placeholder files are skipped (`notFloatTake`,
/// `alreadyCompact`, `notCAF`, `notDownloaded`). Same pre-checks, temp naming, cancellation polling, stability check and
/// dates as the lossless mode, and the same "no saving" refusal.
/// **Older takes in a WAVE container (owner's decision of 2026-12-08).** 25 of the owner's Float32 recordings are not
/// CAF but WAVE (`RIFF`, or `RF64`/`BW64` for the one over 4 GB; mono and stereo, 48 kHz), all under the recorder's
/// exact file name. This mode takes a WAVE file ONLY when its name is exactly the recorder's (`Pipeline.exactRecorderNameDate`:
/// "Meeting yyyy-MM-dd HH.mm.ss.wav", anchored): any other WAVE `.wav` is an import, belongs to the owner's other
/// tools, and stays `notCAF`. The result is the same as for a CAF take: 16-bit Apple Lossless in a CAF under the same
/// `.wav` name, which is what every recorder take already is, so nothing downstream changes. The lossless mode still
/// takes CAF only. The original keeps its WAVE bytes under the `.caf` backup names (Core Audio opens by content; checked
/// with afinfo and afplay), because a `.wav` name beside the recordings would be picked up as a new recording.
/// **A WAVE header that accounts for less audio than the file holds is a refusal** (`unsupportedFormat`, review of
/// 2026-12-08): both sides of the verification are read through `AVAudioFile`, so a `data` (or `ds64`) size left short by
/// a crash would make a shortened copy pass. The file's size may exceed frames x bytes-per-frame by at most
/// `maxWaveOverheadBytes` (the owner's takes: 4096, the header with its filler chunk).
/// Verification: same frame count, channels and rate; every sample of the result within half a step of the original
/// clamped to [-1, 32767/32768]; a NaN or infinite source sample is a refusal (`verifyFailed`). Samples beyond full scale
/// (|x| > 1) would be clipped, as new recordings are: the take is refused (`overFullScale`) when more than 0.01 % of all
/// samples are beyond full scale OR when 16 or more consecutive samples of one channel are (a clipped stretch is audible
/// where a stray peak is not).
/// **The path is never empty and the original is never only in the Bin.** One atomic `replaceItemAt(url, withItemAt: temp,
/// backupItemName: ".distavo-original-<file name>.caf", .withoutDeletingBackupItem)` puts the converted file at the path
/// and leaves the original beside it (hidden, not `.wav`, not a `.compact-` temp, so `iterPending`, `candidates`, the
/// estimate and `removeLeftoverTemps` never see it). Just before the Bin it is renamed to a VISIBLE, non-recording name,
/// `<file name without extension> (32-bit original).caf` in the same folder (Finder hides dot-files in the Bin too, so a
/// hidden name would leave the owner nothing to see or Put Back); the rename never overwrites, and a name already taken
/// (`cannotNameBackup`) is treated like a failed trash: one atomic swap puts the original back and the pass stops. THEN the
/// visible file is moved to the Bin (`trash`, injectable so tests never touch the real Bin; the default is
/// `FileManager.trashItem`). If trashing fails (no Bin, sandbox) one more atomic swap puts the original back from the
/// visible name (`noBin`, the pass stops: the volume has no Bin). If a swap back fails the backup stays where it is under
/// whichever name it then has (`backupStranded`: the path holds the verified converted file, the original sits beside it);
/// a caller reports it and stops. **Nothing ever deletes a backup automatically**: a backup left over from a crash between
/// the swap and the trash, from a stranded one, or put back from the Bin by the owner (Put Back restores the visible
/// file beside the recording, not the recording) makes later passes count it under either name (`leftoverBackups`, said in
/// the status and the log as "the 32-bit original of a converted recording; delete it or keep it") and refuse to overwrite
/// one (`leftoverBackup`, checked before any encoding, for both names). A converted take's temp is only removed while the
/// original is still at its path. Disk space is freed only when the Bin is emptied. Extended attributes of the original
/// (Finder tags) stay with the copy in the Bin; the new file gets the original's dates only. `PassTally` is the pure
/// bookkeeping of a pass (counts, when to stop, the status and the log line): a lossy pass stops on `cancelled`, `noRoom`
/// (nothing frees space until the Bin is emptied, so later files would fail too), `noBin`, `cannotNameBackup` and
/// `backupStranded`.
///
/// Safety order for one file: pre-checks (format, free space, stability) -> encode to a hidden temp file in the
/// same folder -> decode BOTH and compare every sample of every channel -> require a real saving -> copy the
/// original's dates to the temp -> `replaceItemAt` (atomic) -> reopen the result. Any failure removes the temp and
/// leaves the original untouched. Cancellation is polled per chunk.
public enum RecordingCompaction {

    public enum Skip: String, Equatable, Sendable {
        case alreadyCompact, floatNotExact, unsupportedFormat, unreadable, noRoom, noSaving
        /// Not a container this mode rewrites (lossless: anything but CAF; lossy: a WAVE file without the recorder's exact
        /// name, an import; anything else): never touched. / iCloud placeholder: nothing is opened.
        case notCAF, notDownloaded
        /// Lossy mode only: not a Float32 take / too many samples (or a long run) beyond full scale / the volume has no
        /// Bin (the original was put back) / a hidden `.distavo-original-` backup of this file already exists (never
        /// overwritten) / the original could not be moved to the Bin nor swapped back: it stays beside the converted file.
        case notFloatTake, overFullScale, noBin, leftoverBackup, backupStranded
        /// The visible name for the original's copy is taken or cannot be created: the original was swapped back, nothing
        /// went to the Bin and nothing was overwritten.
        case cannotNameBackup
        case verifyFailed, encodeFailed, replaceFailed, cancelled, notStable
    }

    public enum Mode: Equatable, Sendable { case lossless, floatTo16Bit }

    /// The share of samples beyond full scale above which a take is refused rather than clipped.
    public static let maxClippedFraction = 0.0001
    /// This many consecutive samples beyond full scale in one channel refuse a take (a clipped stretch, not a stray peak).
    public static let maxClippedRun = 16
    /// Half a 16-bit step plus a float epsilon: what the encoder's rounding to nearest can differ by.
    static let stepTolerance: Float = 0.5 / 32768 + 1e-7
    /// A WAVE file may be this much larger than its declared audio (header, filler and metadata chunks); more is audio the
    /// header does not account for.
    public static let maxWaveOverheadBytes: Int64 = 65_536
    /// The original kept beside its converted file until it is in the Bin: hidden, not `.wav`, not a `.compact-` temp.
    static let backupPrefix = ".distavo-original-"

    static func backupURL(for url: URL) -> URL {
        url.deletingLastPathComponent().appendingPathComponent("\(backupPrefix)\(url.lastPathComponent).caf")
    }

    /// The name the original carries into the Bin (and back out of it with Put Back): visible, not a recording.
    static let visibleBackupSuffix = " (32-bit original).caf"
    static func visibleBackupURL(for url: URL) -> URL {
        url.deletingLastPathComponent()
            .appendingPathComponent(url.deletingPathExtension().lastPathComponent + visibleBackupSuffix)
    }

    /// Moves a file to the Bin and returns where it landed (nil if the system did not say).
    public static let moveToBin: (URL) throws -> URL? = { url in
        var result: NSURL?
        try FileManager.default.trashItem(at: url, resultingItemURL: &result)
        return result as URL?
    }

    public enum Outcome: Equatable, Sendable {
        case compacted(before: Int64, after: Int64)
        /// The swap happened (the file IS compacted, verified before the swap) but reopening it afterwards failed.
        /// Counted as compacted by callers, and reported: never filed under "skipped".
        case replacedButNotReopened(before: Int64, after: Int64)
        case skipped(Skip)
    }

    /// What a file holds, from its own format (never its name).
    public enum Kind: Equatable, Sendable {
        case int16, int24, float32, alac
        case other
    }

    public static let chunkFrames: AVAudioFrameCount = 1 << 16
    /// A file touched in the last minutes may still be written (a recording being finalised, a sync).
    public static let stableSeconds: TimeInterval = 600
    /// The saving must be at least this share of the original, else not worth the rewrite.
    public static let minimumSavingFraction = 0.05
    /// Free space needed beyond the original's own size (the temp can be as large as the original in the worst case).
    public static let roomMarginBytes: Int64 = 200_000_000

    private static let alacID = kAudioFormatAppleLossless
    static let tempPrefix = ".compact-"
    /// Names this process's temps, so a cleanup never removes another running Distavo's temp (the data folder is
    /// shared across editions).
    static let runID = String(UUID().uuidString.prefix(8))
    static let foreignTempMaxAge: TimeInterval = 24 * 3600

    /// What a file is, from its first twelve bytes (never its name): `caff`, or `RIFF`/`RF64`/`BW64` with form `WAVE`.
    public enum Container: Equatable, Sendable { case caf, wave }

    public static func container(of url: URL) -> Container? {
        guard let h = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? h.close() }
        guard let head = try? h.read(upToCount: 12), head.count >= 4 else { return nil }
        let magic = String(decoding: head.prefix(4), as: UTF8.self)
        if magic == "caff" { return .caf }
        guard head.count == 12, ["RIFF", "RF64", "BW64"].contains(magic),
              String(decoding: head.suffix(4), as: UTF8.self) == "WAVE" else { return nil }
        return .wave
    }

    /// First four bytes are `caff`: the recorder's containers. A RIFF/BWF `.wav` (a file the owner imported) is not ours
    /// to rewrite as a CAF under a `.wav` name.
    public static func isCAF(_ url: URL) -> Bool { container(of: url) == .caf }

    /// The containers a mode may rewrite: CAF always; a WAVE file only in the lossy mode and only under the recorder's
    /// exact name (an older take; any other WAVE `.wav` is an import and is never touched).
    static func isOurs(_ url: URL, mode: Mode) -> Bool {
        switch container(of: url) {
        case .caf: return true
        case .wave: return mode == .floatTo16Bit && url.pathExtension == "wav" && Pipeline.exactRecorderNameDate(url) != nil
        case nil: return false
        }
    }

    /// True for a file the lossy mode would try: materialised, ours (`isOurs`), Float32. Header only, no audio is read.
    public static func isFloatTake(_ url: URL) -> Bool {
        guard RecallAidsLoader.isMaterialised(url), isOurs(url, mode: .floatTo16Bit),
              let f = try? AVAudioFile(forReading: url) else { return false }
        return kind(of: f.fileFormat) == .float32
    }

    /// nil for a file that is not materialised (an iCloud placeholder: nothing is opened), not a CAF, or unreadable.
    public static func kind(of url: URL) -> Kind? {
        guard RecallAidsLoader.isMaterialised(url), isCAF(url) else { return nil }
        guard let f = try? AVAudioFile(forReading: url) else { return nil }
        return kind(of: f.fileFormat)
    }

    static func kind(of format: AVAudioFormat) -> Kind {
        let asbd = format.streamDescription.pointee
        if asbd.mFormatID == alacID { return .alac }
        guard asbd.mFormatID == kAudioFormatLinearPCM else { return .other }
        let isFloat = asbd.mFormatFlags & kAudioFormatFlagIsFloat != 0
        switch (isFloat, asbd.mBitsPerChannel) {
        case (true, 32): return .float32
        case (false, 16): return .int16
        case (false, 24): return .int24
        default: return .other
        }
    }

    /// 24-bit integer value check for a float sample: x * 2^23 is a whole number inside the int24 range.
    @inline(__always) static func isExact24(_ x: Float) -> Bool {
        let y = x * 8_388_608
        return y == y.rounded() && y >= -8_388_608 && y <= 8_388_607
    }

    /// Compacts `url` in place. `afterEncode` is a test seam (corrupts the temp to prove verification); `trash` is the
    /// lossy mode's seam for the Bin (it receives the backup of the original).
    public static func compact(_ url: URL, mode: Mode = .lossless, isCancelled: () -> Bool = { false },
                               now: () -> Date = Date.init,
                               trash: (URL) throws -> URL? = RecordingCompaction.moveToBin,
                               afterEncode: ((URL) -> Void)? = nil) -> Outcome {
        let fm = FileManager.default
        // Before anything is opened: a placeholder would start a download, an imported WAVE file is not ours.
        guard RecallAidsLoader.isMaterialised(url) else { return .skipped(.notDownloaded) }
        guard isOurs(url, mode: mode) else { return .skipped(.notCAF) }
        guard let attrs = try? fm.attributesOfItem(atPath: url.path),
              (attrs[.type] as? FileAttributeType) == .typeRegular,
              let size = (attrs[.size] as? NSNumber)?.int64Value, size > 0,
              let modified = attrs[.modificationDate] as? Date else { return .skipped(.unreadable) }
        if now().timeIntervalSince(modified) < stableSeconds { return .skipped(.notStable) }
        guard let probe = try? AVAudioFile(forReading: url) else { return .skipped(.unreadable) }
        let sourceKind = kind(of: probe.fileFormat)
        let frames = probe.length
        let sampleRate = probe.fileFormat.sampleRate
        let channels = Int(probe.fileFormat.channelCount)
        guard frames > 0, channels > 0, channels <= 2 else { return .skipped(.unsupportedFormat) }
        if container(of: url) == .wave {   // the header must account for (nearly) every byte: see the header comment
            let declared = frames * Int64(probe.fileFormat.streamDescription.pointee.mBytesPerFrame)
            guard declared > 0, size >= declared, size - declared <= maxWaveOverheadBytes else { return .skipped(.unsupportedFormat) }
        }
        let depth: Int
        switch (sourceKind, mode) {
        case (.alac, _): return .skipped(.alreadyCompact)
        case (.other, _): return .skipped(.unsupportedFormat)
        case (.int16, .lossless): depth = 16
        case (.int24, .lossless), (.float32, .lossless): depth = 24
        case (.float32, .floatTo16Bit): depth = 16
        case (.int16, .floatTo16Bit), (.int24, .floatTo16Bit): return .skipped(.notFloatTake)
        }
        // A backup of this very file from an earlier run is never overwritten (and never deleted).
        if mode == .floatTo16Bit, fm.fileExists(atPath: backupURL(for: url).path) || fm.fileExists(atPath: visibleBackupURL(for: url).path) {
            return .skipped(.leftoverBackup)
        }
        // Unknown free space is a refusal, like not enough of it.
        guard let free = try? url.deletingLastPathComponent().resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey])
            .volumeAvailableCapacityForImportantUsage, free >= size + roomMarginBytes else { return .skipped(.noRoom) }
        if sourceKind == .float32, mode == .lossless {
            switch allSamplesExact24(url, isCancelled: isCancelled) {
            case .some(true): break
            case .some(false): return .skipped(.floatNotExact)
            case .none: return .skipped(isCancelled() ? .cancelled : .unreadable)
            }
        }

        let temp = url.deletingLastPathComponent().appendingPathComponent("\(tempPrefix)\(runID)-\(UUID().uuidString).caf")
        var keepTemp = false   // set only when the original is not at its path: then the temp is the only copy
        defer { if !keepTemp { try? fm.removeItem(at: temp) } }   // a no-op once replaceItemAt consumed it
        // 1. encode
        switch encode(from: url, to: temp, sampleRate: sampleRate, channels: channels, depth: depth, isCancelled: isCancelled) {
        case .success: break
        case .failure(let skip): return .skipped(skip)
        }
        afterEncode?(temp)
        // 2. decode both and compare every sample
        switch mode {
        case .lossless:
            switch sameSamples(url, temp, isCancelled: isCancelled) {
            case .some(true): break
            case .some(false): return .skipped(.verifyFailed)
            case .none: return .skipped(isCancelled() ? .cancelled : .verifyFailed)
            }
        case .floatTo16Bit:
            switch withinOneSixteenBitStep(url, temp, isCancelled: isCancelled) {
            case .some(.ok): break
            case .some(.differs): return .skipped(.verifyFailed)
            case .some(.overFullScale): return .skipped(.overFullScale)
            case .none: return .skipped(isCancelled() ? .cancelled : .verifyFailed)
            }
        }
        // 3. a real saving
        guard let newSize = (try? fm.attributesOfItem(atPath: temp.path))?[.size] as? NSNumber else { return .skipped(.verifyFailed) }
        let after = newSize.int64Value
        guard Double(after) <= Double(size) * (1 - minimumSavingFraction) else { return .skipped(.noSaving) }
        if isCancelled() { return .skipped(.cancelled) }
        // 4. the source must not have changed while we worked
        guard let again = try? fm.attributesOfItem(atPath: url.path),
              (again[.size] as? NSNumber)?.int64Value == size,
              (again[.modificationDate] as? Date) == modified else { return .skipped(.notStable) }
        // 5. same dates, then the atomic swap
        var keep: [FileAttributeKey: Any] = [.modificationDate: modified]
        if let created = attrs[.creationDate] { keep[.creationDate] = created }
        try? fm.setAttributes(keep, ofItemAtPath: temp.path)
        switch mode {
        case .lossless:
            do { _ = try fm.replaceItemAt(url, withItemAt: temp) } catch { return .skipped(.replaceFailed) }
        case .floatTo16Bit:
            // One atomic swap: the converted file is at the path, the original beside it. Then the backup goes to the Bin.
            let backup = backupURL(for: url)
            do {
                _ = try fm.replaceItemAt(url, withItemAt: temp, backupItemName: backup.lastPathComponent,
                                         options: .withoutDeletingBackupItem)
            } catch {
                if !fm.fileExists(atPath: url.path) { keepTemp = true }   // never expected: the swap is atomic
                return .skipped(.replaceFailed)
            }
            guard fm.fileExists(atPath: backup.path) else { return .skipped(.backupStranded) }
            // Give the original the visible name the Bin will show. Never over an existing file.
            let visible = visibleBackupURL(for: url)
            if fm.fileExists(atPath: visible.path) || (try? fm.moveItem(at: backup, to: visible)) == nil {
                do { _ = try fm.replaceItemAt(url, withItemAt: backup) } catch { return .skipped(.backupStranded) }
                return .skipped(.cannotNameBackup)
            }
            do { _ = try trash(visible) } catch {
                // No Bin (or the sandbox refused): one more atomic swap puts the original back. Never a delete.
                do { _ = try fm.replaceItemAt(url, withItemAt: visible) } catch { return .skipped(.backupStranded) }
                return .skipped(.noBin)
            }
        }
        // 6. the file now at the old path must decode to the same length
        guard let check = try? AVAudioFile(forReading: url), check.length == frames, kind(of: check.fileFormat) == .alac else {
            return .replacedButNotReopened(before: size, after: after)   // swapped after a full verification; said, not hidden
        }
        return .compacted(before: size, after: after)
    }

    // MARK: pieces

    /// nil = could not read or cancelled.
    static func allSamplesExact24(_ url: URL, isCancelled: () -> Bool) -> Bool? {
        guard let f = try? AVAudioFile(forReading: url, commonFormat: .pcmFormatFloat32, interleaved: false),
              let buf = AVAudioPCMBuffer(pcmFormat: f.processingFormat, frameCapacity: chunkFrames) else { return nil }
        while f.framePosition < f.length {
            if isCancelled() { return nil }
            do { try f.read(into: buf) } catch { return nil }
            guard buf.frameLength > 0, let data = buf.floatChannelData else { return nil }
            for ch in 0..<Int(f.processingFormat.channelCount) {
                for i in 0..<Int(buf.frameLength) where !isExact24(data[ch][i]) { return false }
            }
        }
        return true
    }

    private enum EncodeResult { case success; case failure(Skip) }

    private static func encode(from source: URL, to temp: URL, sampleRate: Double, channels: Int, depth: Int,
                               isCancelled: () -> Bool) -> EncodeResult {
        guard let input = try? AVAudioFile(forReading: source, commonFormat: .pcmFormatFloat32, interleaved: false),
              let buf = AVAudioPCMBuffer(pcmFormat: input.processingFormat, frameCapacity: chunkFrames) else {
            return .failure(.unreadable)
        }
        let settings: [String: Any] = [
            AVFormatIDKey: Int(alacID),
            AVSampleRateKey: sampleRate,
            AVNumberOfChannelsKey: channels,
            AVEncoderBitDepthHintKey: depth,
        ]
        do {
            let output = try AVAudioFile(forWriting: temp, settings: settings,
                                         commonFormat: .pcmFormatFloat32, interleaved: false)
            while input.framePosition < input.length {
                if isCancelled() { return .failure(.cancelled) }
                try input.read(into: buf)
                guard buf.frameLength > 0 else { break }
                try output.write(from: buf)
            }
        } catch {
            return .failure(.encodeFailed)   // `output` closed on scope exit; the caller deletes the temp
        }
        return .success
    }

    /// Walks two files frame for frame whatever number of frames each read returns (`AVAudioFile.read` may return fewer
    /// than asked: 89 088 of 90 000 was seen on a mono take). `body` gets both buffers' channel data, the offsets and the
    /// frame count; false stops with false. nil = unreadable or cancelled. Both files must have the same length.
    static func walkTogether(_ fa: AVAudioFile, _ fb: AVAudioFile, isCancelled: () -> Bool,
                             body: (UnsafePointer<UnsafeMutablePointer<Float>>, Int,
                                    UnsafePointer<UnsafeMutablePointer<Float>>, Int, Int) -> Bool) -> Bool? {
        guard let ba = AVAudioPCMBuffer(pcmFormat: fa.processingFormat, frameCapacity: chunkFrames),
              let bb = AVAudioPCMBuffer(pcmFormat: fb.processingFormat, frameCapacity: chunkFrames) else { return nil }
        let total = fa.length
        var pa = 0, pb = 0, done: Int64 = 0
        ba.frameLength = 0; bb.frameLength = 0
        while done < total {
            if isCancelled() { return nil }
            if pa >= Int(ba.frameLength) {
                let want = AVAudioFrameCount(min(Int64(chunkFrames), total - fa.framePosition))
                guard want > 0 else { return false }
                do { try fa.read(into: ba, frameCount: want) } catch { return nil }
                pa = 0
                if ba.frameLength == 0 { return false }
            }
            if pb >= Int(bb.frameLength) {
                let want = AVAudioFrameCount(min(Int64(chunkFrames), fb.length - fb.framePosition))
                guard want > 0 else { return false }
                do { try fb.read(into: bb, frameCount: want) } catch { return nil }
                pb = 0
                if bb.frameLength == 0 { return false }
            }
            guard let da = ba.floatChannelData, let db = bb.floatChannelData else { return nil }
            let n = min(Int(ba.frameLength) - pa, Int(bb.frameLength) - pb, Int(total - done))
            if !body(da, pa, db, pb, n) { return false }
            pa += n; pb += n; done += Int64(n)
        }
        return true
    }

    /// Every sample of every channel equal (bit-for-bit as Float32), same length. nil = unreadable or cancelled.
    static func sameSamples(_ a: URL, _ b: URL, isCancelled: () -> Bool) -> Bool? {
        guard let fa = try? AVAudioFile(forReading: a, commonFormat: .pcmFormatFloat32, interleaved: false),
              let fb = try? AVAudioFile(forReading: b, commonFormat: .pcmFormatFloat32, interleaved: false) else { return nil }
        guard fa.length == fb.length,
              fa.processingFormat.channelCount == fb.processingFormat.channelCount,
              fa.processingFormat.sampleRate == fb.processingFormat.sampleRate else { return false }
        let channels = Int(fa.processingFormat.channelCount)
        return walkTogether(fa, fb, isCancelled: isCancelled) { da, pa, db, pb, n in
            for ch in 0..<channels where memcmp(da[ch] + pa, db[ch] + pb, n * MemoryLayout<Float>.size) != 0 { return false }
            return true
        }
    }

    enum StepCheck { case ok, differs, overFullScale }

    /// Lossy-mode verification: same length, channels and rate; every sample of `b` within half a 16-bit step of `a`
    /// clamped to [-1, 32767/32768]; more than `maxClippedFraction` of the samples, or a run of `maxClippedRun` in one
    /// channel, beyond full scale = `.overFullScale`. A NaN or infinite sample of `a` is a difference.
    /// nil = unreadable or cancelled.
    static func withinOneSixteenBitStep(_ a: URL, _ b: URL, isCancelled: () -> Bool) -> StepCheck? {
        guard let fa = try? AVAudioFile(forReading: a, commonFormat: .pcmFormatFloat32, interleaved: false),
              let fb = try? AVAudioFile(forReading: b, commonFormat: .pcmFormatFloat32, interleaved: false) else { return nil }
        guard fa.length == fb.length,
              fa.processingFormat.channelCount == fb.processingFormat.channelCount,
              fa.processingFormat.sampleRate == fb.processingFormat.sampleRate else { return .differs }
        let tolerance = stepTolerance
        let top: Float = 32767.0 / 32768
        let channels = Int(fa.processingFormat.channelCount)
        var beyond = 0
        var run = [Int](repeating: 0, count: channels)
        var verdict = StepCheck.ok
        let finished = walkTogether(fa, fb, isCancelled: isCancelled) { da, pa, db, pb, n in
            for ch in 0..<channels {
                for i in 0..<n {
                    let x = da[ch][pa + i]
                    if !x.isFinite { verdict = .differs; return false }
                    if x > 1 || x < -1 {
                        beyond += 1; run[ch] += 1
                        if run[ch] >= maxClippedRun { verdict = .overFullScale; return false }
                    } else { run[ch] = 0 }
                    let c = min(max(x, -1), top)
                    if !(abs(db[ch][pb + i] - c) <= tolerance) { verdict = .differs; return false }
                }
            }
            return true
        }
        guard let finished else { return nil }
        if !finished { return verdict == .ok ? .differs : verdict }
        let total = Double(fa.length) * Double(channels)
        return Double(beyond) > total * maxClippedFraction ? .overFullScale : .ok
    }

    /// What a lossy pass would touch: Float32 takes among `urls` (`isFloatTake`), from their headers only (no audio is read).
    public struct FloatTakeEstimate: Equatable, Sendable {
        public var count: Int
        public var bytes: Int64
        /// True when `limit` files were looked at and more were left: the numbers are "at least".
        public var capped: Bool
    }

    public static func floatTakeEstimate(_ urls: [URL], limit: Int = 1000) -> FloatTakeEstimate {
        var e = FloatTakeEstimate(count: 0, bytes: 0, capped: urls.count > limit)
        for url in urls.prefix(limit) where isFloatTake(url) {
            e.count += 1
            e.bytes += ((try? FileManager.default.attributesOfItem(atPath: url.path))?[.size] as? NSNumber)?.int64Value ?? 0
        }
        return e
    }

    /// The one log line for a finished lossy pass: numbers only, never a file name.
    public static func floatConversionSummaryLine(converted: Int, skipped: Int, noRoom: Int = 0, swapFailed: Int = 0,
                                                  bytesSmaller: Int64, cancelled: Bool) -> String {
        "Recording conversion to 16-bit\(cancelled ? " (stopped)" : ""): \(converted) converted, \(skipped) left as they were, "
            + "\(noRoom) for lack of room, \(swapFailed) swaps failed, \(bytesSmaller) bytes smaller (originals in the Bin)."
    }

    /// How many original-backups sit in the recordings folder, under either name (`.distavo-original-<name>.caf` while a
    /// swap is in flight or stranded, `<name> (32-bit original).caf` once named for the Bin or put back from it): originals
    /// kept beside their converted file after a crash, a failed Bin move or a Put Back. Nothing deletes them; the owner
    /// decides (delete it or keep it).
    public static func leftoverBackups(in recordingsDir: URL) -> Int {
        guard let en = FileManager.default.enumerator(at: recordingsDir, includingPropertiesForKeys: nil) else { return 0 }
        var n = 0
        for case let url as URL in en where url.pathExtension == "caf"
            && (url.lastPathComponent.hasPrefix(backupPrefix) || url.lastPathComponent.hasSuffix(visibleBackupSuffix)) { n += 1 }
        return n
    }

    /// The bookkeeping of one pass, pure so it is tested without the app: counts, when the pass must stop, the status the
    /// owner reads and the log line.
    public struct PassTally: Equatable, Sendable {
        public let mode: Mode
        public private(set) var compacted = 0, skipped = 0, unreopened = 0
        public private(set) var noRoom = 0, noBin = 0, swapFailed = 0, stranded = 0, cannotName = 0
        public private(set) var bytesSaved: Int64 = 0
        public private(set) var stopped = false
        public init(mode: Mode) { self.mode = mode }

        /// Folds one outcome in. True = the pass must stop now (cancelled; lossy: no room, no Bin, a stranded backup).
        @discardableResult
        public mutating func record(_ outcome: Outcome) -> Bool {
            switch outcome {
            case .compacted(let b, let a): compacted += 1; bytesSaved += b - a
            case .replacedButNotReopened(let b, let a): compacted += 1; unreopened += 1; bytesSaved += b - a
            case .skipped(.cancelled): stopped = true
            case .skipped(.backupStranded): stranded += 1; stopped = true
            case .skipped(.noRoom) where mode == .floatTo16Bit: noRoom += 1; stopped = true
            case .skipped(.noBin): skipped += 1; noBin += 1; stopped = true
            case .skipped(.cannotNameBackup): skipped += 1; cannotName += 1; stopped = true
            case .skipped(.replaceFailed) where mode == .floatTo16Bit: swapFailed += 1
            case .skipped: skipped += 1
            }
            return stopped
        }

        /// The pass ended before the list did for a reason outside the files (Stop, a recording or a question started).
        public mutating func markStopped() { stopped = true }

        public var logLine: String {
            mode == .lossless
                ? RecordingCompaction.summaryLine(compacted: compacted, skipped: skipped, bytesSaved: bytesSaved, cancelled: stopped)
                : RecordingCompaction.floatConversionSummaryLine(converted: compacted, skipped: skipped, noRoom: noRoom,
                                                                 swapFailed: swapFailed, bytesSmaller: bytesSaved, cancelled: stopped)
        }

        /// The status line; `leftoverBackups` (a count) is appended when there are some.
        public func status(leftoverBackups: Int) -> String {
            let size = ByteCountFormatter.string(fromByteCount: bytesSaved, countStyle: .decimal)
            let s = { (n: Int) in n == 1 ? "" : "s" }
            var text: String
            if mode == .lossless {
                text = compacted == 0 && !stopped
                    ? "Nothing to compact: \(skipped) recording\(s(skipped)) left as they were."
                    : "Compacted \(compacted) recording\(s(compacted)), \(size) saved"
                        + (stopped ? " (stopped; click again to continue)." : ".")
            } else if stranded > 0 {
                text = "Stopped: \(stranded) recording\(s(stranded)) converted but the original could not be moved to the Bin or put back. "
                    + "It is beside the recording as a file named \"<name> (32-bit original).caf\" (or a hidden .distavo-original- one); "
                    + "nothing will delete it."
            } else if noRoom > 0 {
                text = "Stopped: not enough free space for the next recording. Empty the Bin and click again. "
                    + "Converted \(compacted) so far, \(size) smaller."
            } else if cannotName > 0 {
                text = "Stopped: a file named \"<name> (32-bit original).caf\" already exists beside a recording or could not be created, "
                    + "so nothing more was converted and the original was kept. Converted \(compacted) before that."
            } else if noBin > 0 {
                text = "Stopped: the Bin cannot be used on this volume, so nothing more was converted and the originals were kept. "
                    + "Converted \(compacted) before that."
            } else if compacted == 0 && !stopped {
                text = "Nothing converted: \(skipped) recording\(s(skipped)) left as they were."
            } else {
                text = "Converted \(compacted) recording\(s(compacted)), \(size) smaller. The originals are in the Bin; "
                    + "space is freed when you empty it" + (stopped ? " (stopped; click again to continue)." : ".")
            }
            if mode == .floatTo16Bit, swapFailed > 0 { text += " \(swapFailed) could not be swapped." }
            if leftoverBackups > 0 {
                text += " \(leftoverBackups) original\(s(leftoverBackups)) left beside recordings: the 32-bit original of a converted "
                    + "recording (a file ending \"(32-bit original).caf\", or a hidden .distavo-original- one); delete it or keep it."
            }
            return text
        }
    }

    // MARK: which files

    /// Recordings that may be offered for compaction: `.wav` files (by extension, the recorder's and the usual
    /// WAV import) whose note exists (`.done` marker), that are not being processed, failed, deferred or too short,
    /// have not been touched for `stableSeconds`, and are not hidden or temp files. Sorted by path; cheap (no audio is
    /// opened here: `compact` decides on the content).
    public static func candidates(recordingsDir: URL, state: DistavoState.Store,
                                  now: Date = Date()) -> [URL] {
        let fm = FileManager.default
        guard let en = fm.enumerator(at: recordingsDir,
                                     includingPropertiesForKeys: [.isRegularFileKey, .contentModificationDateKey, .isSymbolicLinkKey]) else { return [] }
        var out: [URL] = []
        for case let url as URL in en {
            guard url.pathExtension.lowercased() == "wav", !url.lastPathComponent.hasPrefix("."),
                  RecallAidsLoader.isMaterialised(url) else { continue }
            guard let v = try? url.resourceValues(forKeys: [.isRegularFileKey, .contentModificationDateKey, .isSymbolicLinkKey]),
                  v.isRegularFile == true, v.isSymbolicLink != true,
                  let modified = v.contentModificationDate, now.timeIntervalSince(modified) >= stableSeconds else { continue }
            let base = DistavoState.baseFor(recordingsDir: recordingsDir, path: url)
            guard state.isDone(base), !state.isProcessing(base), !state.isFailed(base) else { continue }
            if state.deferredUntil(base) != nil { continue }
            out.append(url)
        }
        return out.sorted { $0.path < $1.path }
    }

    /// How many of `urls` are 16/24-bit PCM (the files a pass will certainly try; a Float32 take needs a full scan
    /// and almost never qualifies, so it is not counted). Opens headers only; stops counting at `limit`.
    public static func countCertainlyConvertible(_ urls: [URL], limit: Int = 50) -> Int {
        var n = 0
        // Newest first (names carry the date): the recordings that can qualify are the recent ones, and a launch never
        // opens more than `limit` files.
        for url in urls.reversed().prefix(limit) {
            if let k = kind(of: url), k == .int16 || k == .int24 { n += 1 }
        }
        return n
    }

    /// Removes this process's temps and any temp older than 24 h (a killed pass); a recent temp of another process is left
    /// alone. Called at the start AND the end (or cancel) of a pass.
    @discardableResult
    public static func removeLeftoverTemps(in recordingsDir: URL, now: Date = Date()) -> Int {
        let fm = FileManager.default
        guard let en = fm.enumerator(at: recordingsDir, includingPropertiesForKeys: [.contentModificationDateKey]) else { return 0 }
        var n = 0
        for case let url as URL in en where url.lastPathComponent.hasPrefix(tempPrefix) && url.pathExtension == "caf" {
            let mine = url.lastPathComponent.hasPrefix("\(tempPrefix)\(runID)-")
            let modified = (try? url.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate
            let old = modified.map { now.timeIntervalSince($0) > foreignTempMaxAge } ?? false
            if mine || old, (try? fm.removeItem(at: url)) != nil { n += 1 }
        }
        return n
    }

    /// The one log line for a finished pass: numbers only, never a file name.
    public static func summaryLine(compacted: Int, skipped: Int, bytesSaved: Int64, cancelled: Bool) -> String {
        "Recording compaction\(cancelled ? " (stopped)" : ""): \(compacted) compacted, \(skipped) left as they were, "
            + "\(bytesSaved) bytes saved."
    }
}
