import XCTest
@testable import DistavoCore

/// What `MeetingShapeGate` (#4015) says about real transcripts, to decide whether `summarise.non_meeting_guard`
/// can be on by default. Reads every `<base>.segments.json` in a work folder and prints COUNTS ONLY (no text,
/// names or file names). Skipped unless `DISTAVO_SHAPE_GATE_DIR` names the folder (use a copy or the real one:
/// nothing is written).
/// Reading the result: only transcripts WITHOUT a sheet test the guard. With a sheet the diariser was given the
/// owner's speaker count, so the "if no sheet existed" line shows the typed counts, not what the guard would meet.
final class MeetingShapeGateRealDataLiveTests: XCTestCase {
    func testVerdictsOnRealTranscripts() throws {
        guard let dir = ProcessInfo.processInfo.environment["DISTAVO_SHAPE_GATE_DIR"] else {
            throw XCTSkip("set DISTAVO_SHAPE_GATE_DIR to a work folder")
        }
        let work = URL(fileURLWithPath: dir)
        let names = try FileManager.default.contentsOfDirectory(atPath: dir)
            .filter { $0.hasSuffix(".segments.json") && !$0.contains(".orig.") }
        var noSheet: [String: Int] = [:], asRun: [String: Int] = [:], sheets = 0, flaggedWithSheet: [String] = []
        for name in names.sorted() {
            let base = String(name.dropLast(".segments.json".count))
            guard let sidecar = TranscriptSegments.load(workDir: work, base: base) else { continue }
            let segments = sidecar.segments.map {
                Segment(speaker: $0.speaker ?? "SPEAKER_UNKNOWN", text: $0.text, start: $0.start, end: $0.end)
            }
            let hasSheet = FileManager.default.fileExists(atPath: work.appendingPathComponent(base + ".speakers.json").path)
            if hasSheet { sheets += 1 }
            func key(_ v: MeetingShapeGate.Verdict) -> String {
                switch v {
                case .meeting: return "meeting"
                case .soloMemo: return "soloMemo"
                case .playback: return "playback"
                case .notAMeeting(let reason): return "notAMeeting: " + reason.replacingOccurrences(of: #"^\d+"#, with: "N", options: .regularExpression)
                }
            }
            let blind = key(MeetingShapeGate.assess(segments: segments, hasParticipantsSheet: false))
            noSheet[blind, default: 0] += 1
            asRun[key(MeetingShapeGate.assess(segments: segments, hasParticipantsSheet: hasSheet)), default: 0] += 1
            if hasSheet, blind != "meeting" {
                let words = segments.reduce(0) { $0 + $1.text.split(separator: " ").count }
                let minutes = Int((segments.last?.end ?? 0) / 60)
                let labels = Set(segments.map(\.speaker)).subtracting(["SPEAKER_UNKNOWN"]).count
                flaggedWithSheet.append("\(blind) | \(minutes) min, \(words) words, \(labels) labels")
            }
        }
        print("SHAPE transcripts \(names.count), with a participants sheet \(sheets)")
        print("SHAPE as the pipeline would run it (sheet wins): \(asRun.sorted { $0.key < $1.key })")
        print("SHAPE if no sheet existed: \(noSheet.sorted { $0.key < $1.key })")
        for line in flaggedWithSheet { print("SHAPE owner-confirmed meeting flagged without its sheet: \(line)") }
    }
}
