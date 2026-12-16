import XCTest
@testable import DistavoCore

/// `DaySessionCutter` (docs/day-mode.md section 1) with a fake clock: one sample per second.
final class DaySessionCutterTests: XCTestCase {
    private let speech: Float = 0.03
    private let room: Float = 0.0005

    /// Feeds `seconds` samples of one level on the mic (system silent) and returns the events that were not `.none`,
    /// with the second they came at. Stops feeding at the first event when `untilEvent`.
    @discardableResult
    private func feed(_ cutter: inout DaySessionCutter, _ clock: inout Double, seconds: Int, mic: Float,
                      system: Float = 0, untilEvent: Bool = true) -> [(at: Double, event: DaySessionCutter.Event)] {
        var out: [(Double, DaySessionCutter.Event)] = []
        for _ in 0..<seconds {
            clock += 1
            let e = cutter.ingest(mic: mic, system: system, at: clock)
            if e != .none {
                out.append((clock, e))
                if untilEvent { break }
            }
        }
        return out
    }

    func testASessionEndsAfterFourQuietMinutes() {
        var clock = 0.0
        var cutter = DaySessionCutter(now: clock)
        XCTAssertTrue(feed(&cutter, &clock, seconds: 600, mic: speech).isEmpty)
        XCTAssertTrue(cutter.takeIsSession)
        let events = feed(&cutter, &clock, seconds: 400, mic: room)
        XCTAssertEqual(events.count, 1)
        XCTAssertEqual(events.first?.event, .endSession(silentFor: 240))
        XCTAssertEqual(events.first?.at, 840)
        XCTAssertEqual(cutter.sessionsKept, 1)
    }

    func testAnEventIsGivenOnceUntilTheNextTakeStarts() {
        var clock = 0.0
        var cutter = DaySessionCutter(now: clock)
        feed(&cutter, &clock, seconds: 60, mic: speech)
        XCTAssertEqual(feed(&cutter, &clock, seconds: 300, mic: room).count, 1)
        XCTAssertTrue(feed(&cutter, &clock, seconds: 600, mic: room, untilEvent: false).isEmpty, "silent until takeStarted")
        cutter.takeStarted(at: clock)
        XCTAssertEqual(cutter.soundSeconds, 0)
        XCTAssertFalse(cutter.takeIsSession)
        // The new take: speech again, then a second session.
        feed(&cutter, &clock, seconds: 30, mic: speech)
        XCTAssertEqual(feed(&cutter, &clock, seconds: 300, mic: room).first?.event, .endSession(silentFor: 240))
        XCTAssertEqual(cutter.sessionsKept, 2)
    }

    func testTheConfiguredSilenceIsUsed() {
        var clock = 0.0
        var config = DayModeConfig(); config.sessionSilenceMinutes = 1
        var cutter = DaySessionCutter(policy: .init(config: config, length: .untilStopped), now: clock)
        feed(&cutter, &clock, seconds: 30, mic: speech)
        XCTAssertEqual(feed(&cutter, &clock, seconds: 300, mic: room).first?.event, .endSession(silentFor: 60))
    }

    func testASilentTakeIsThrownAwayEveryTenMinutesAndNeverSaved() {
        var clock = 0.0
        var cutter = DaySessionCutter(now: clock)
        let events = feed(&cutter, &clock, seconds: 700, mic: room)
        XCTAssertEqual(events.first?.event, .discardTake)
        XCTAssertEqual(events.first?.at, 600)
        XCTAssertEqual(cutter.sessionsKept, 0)
        cutter.takeStarted(at: clock)
        XCTAssertEqual(feed(&cutter, &clock, seconds: 700, mic: room).first?.at, 1200)
    }

    func testSpeechThatJustBeganIsNotThrownAway() {
        var clock = 0.0
        var cutter = DaySessionCutter(now: clock)
        feed(&cutter, &clock, seconds: 597, mic: room)
        // Three seconds of speech at 9:57: not yet a session, but not quiet either.
        XCTAssertTrue(feed(&cutter, &clock, seconds: 3, mic: speech).isEmpty)
        XCTAssertTrue(feed(&cutter, &clock, seconds: 10, mic: speech).isEmpty, "the take is kept: somebody is talking")
        XCTAssertTrue(cutter.takeIsSession)
    }

    func testACoughInASilentTakeDoesNotMakeItASession() {
        var clock = 0.0
        var cutter = DaySessionCutter(now: clock)
        for _ in 0..<8 {   // eight one-second noises, far apart: blips, not sound
            feed(&cutter, &clock, seconds: 50, mic: room)
            feed(&cutter, &clock, seconds: 1, mic: speech)
        }
        XCTAssertFalse(cutter.takeIsSession)
        XCTAssertEqual(feed(&cutter, &clock, seconds: 400, mic: room).first?.event, .discardTake)
    }

    func testAShortNoiseDoesNotRestartTheQuietStretch() {
        var clock = 0.0
        var cutter = DaySessionCutter(now: clock)
        feed(&cutter, &clock, seconds: 120, mic: speech)
        XCTAssertTrue(feed(&cutter, &clock, seconds: 200, mic: room).isEmpty)
        XCTAssertTrue(feed(&cutter, &clock, seconds: 2, mic: speech).isEmpty)   // a door
        let events = feed(&cutter, &clock, seconds: 100, mic: room)
        XCTAssertEqual(events.first?.at, 120 + 240, "the door did not restart the four minutes")
    }

    func testTalkRestartsTheQuietStretch() {
        var clock = 0.0
        var cutter = DaySessionCutter(now: clock)
        feed(&cutter, &clock, seconds: 120, mic: speech)
        feed(&cutter, &clock, seconds: 200, mic: room)
        feed(&cutter, &clock, seconds: 10, mic: speech)   // somebody speaks again
        let events = feed(&cutter, &clock, seconds: 400, mic: room)
        XCTAssertEqual(events.first?.at, 120 + 200 + 10 + 240)
    }

    func testSlowSpeechWithPausesIsNotACut() {
        var clock = 0.0
        var cutter = DaySessionCutter(now: clock)
        feed(&cutter, &clock, seconds: 60, mic: speech)
        // 2 s of talk, 4 s of pause, for ten minutes: every loud stretch is a "blip", but only 67% is quiet.
        for _ in 0..<100 {
            XCTAssertTrue(feed(&cutter, &clock, seconds: 2, mic: speech).isEmpty)
            XCTAssertTrue(feed(&cutter, &clock, seconds: 4, mic: room).isEmpty)
        }
    }

    func testEitherChannelIsSound() {
        var clock = 0.0
        var cutter = DaySessionCutter(now: clock)
        // The owner listens to a call: microphone quiet, the Mac plays speech.
        XCTAssertTrue(feed(&cutter, &clock, seconds: 900, mic: room, system: speech).isEmpty)
        XCTAssertTrue(cutter.takeIsSession)
    }

    func testCallAudioStartingAfterALongSilenceIsHeardAtOnce() {
        var clock = 0.0
        var cutter = DaySessionCutter(now: clock)
        feed(&cutter, &clock, seconds: 590, mic: room)   // nearly ten silent minutes
        // The history says "this channel never carries speech"; the first seconds of a call must still count.
        XCTAssertTrue(feed(&cutter, &clock, seconds: 120, mic: room, system: speech).isEmpty)
        XCTAssertTrue(cutter.takeIsSession)
    }

    func testARoomSittingOnTheNoiseGateIsQuiet() {
        // Measured on a real recording: the room at 0.0024-0.0035 RMS straddles the fixed gate (0.003).
        var clock = 0.0
        var cutter = DaySessionCutter(now: clock)
        feed(&cutter, &clock, seconds: 900, mic: 0.04)
        var events: [(at: Double, event: DaySessionCutter.Event)] = []
        for i in 0..<400 where events.isEmpty {
            events = feed(&cutter, &clock, seconds: 1, mic: i % 2 == 0 ? 0.0024 : 0.0035)
        }
        XCTAssertEqual(events.first?.event, .endSession(silentFor: 240))
        XCTAssertGreaterThan(cutter.thresholds.mic, 0.0035)
        XCTAssertLessThanOrEqual(cutter.thresholds.mic, 0.008)
    }

    func testSpeechOverTheCeilingIsNeverQuietWhateverTheHistory() {
        // Two hours of solid talk from the first second: the percentiles see no quiet at all.
        var clock = 0.0
        var cutter = DaySessionCutter(now: clock)
        XCTAssertTrue(feed(&cutter, &clock, seconds: 7200, mic: 0.02).isEmpty)
        XCTAssertLessThanOrEqual(cutter.thresholds.mic, 0.008)
        // And a loud hum is never "quiet": no cut, which is the safe side.
        var humClock = 0.0
        var hum = DaySessionCutter(now: humClock)
        XCTAssertTrue(feed(&hum, &humClock, seconds: 3600, mic: 0.012).isEmpty)
    }

    func testTheLevelSummarySaysWhyATakeWasSound() {
        // A quiet room, 60 s of speech, 30 s of a noise that is sound only by the day's own limit (the room
        // and the speech put it at about 0.004), then quiet until the cut.
        var clock = 0.0
        var cutter = DaySessionCutter(now: clock)
        feed(&cutter, &clock, seconds: 100, mic: room)
        feed(&cutter, &clock, seconds: 60, mic: speech)
        feed(&cutter, &clock, seconds: 30, mic: 0.006)
        let events = feed(&cutter, &clock, seconds: 400, mic: room)
        XCTAssertEqual(events.first?.event, .endSession(silentFor: 240))
        XCTAssertEqual(cutter.takeLoudSeconds, 60)
        XCTAssertEqual(cutter.takeFaintSeconds, 30)
        let line = cutter.levelSummary
        XCTAssertTrue(line.hasPrefix("take 430 s, 90 s counted as sound (60 s over 0.0080, 30 s only over the quiet limit); quiet limit mic 0."), line)
        XCTAssertTrue(line.contains("system 0.0030"), line)
        XCTAssertTrue(line.hasSuffix("(10th-90th percentile of 430 s)"), line)
        // The next take starts from nothing.
        cutter.takeStarted(at: clock)
        XCTAssertEqual(cutter.takeLoudSeconds, 0); XCTAssertEqual(cutter.takeFaintSeconds, 0)
        XCTAssertTrue(cutter.levelSummary.hasPrefix("take 0 s, 0 s counted as sound"), cutter.levelSummary)
        // Nothing measured yet: no crash, zeros.
        XCTAssertTrue(DaySessionCutter(now: 0).levelSummary.contains("percentile of 0 s"))
    }

    func testThresholdBounds() {
        let p = DaySessionCutter.Policy()
        XCTAssertEqual(DaySessionCutter.threshold([], policy: p), p.gate)
        XCTAssertEqual(DaySessionCutter.threshold([Float](repeating: 0, count: 100), policy: p), p.gate)
        XCTAssertEqual(DaySessionCutter.threshold([Float](repeating: 0.5, count: 100), policy: p), p.ceiling)
        let mixed = [Float](repeating: 0.001, count: 50) + [Float](repeating: 0.03, count: 50)
        XCTAssertEqual(DaySessionCutter.threshold(mixed, policy: p), (0.001 * 0.03 as Float).squareRoot(), accuracy: 1e-6)
    }

    func testUnknownIsSound() {
        var clock = 0.0
        var cutter = DaySessionCutter(now: clock)
        feed(&cutter, &clock, seconds: 60, mic: speech)
        feed(&cutter, &clock, seconds: 200, mic: room)
        // A level that is not a number.
        XCTAssertEqual(cutter.ingest(mic: .nan, system: 0, at: clock + 1), .none); clock += 1
        XCTAssertEqual(cutter.quietFor, 0)
        XCTAssertEqual(feed(&cutter, &clock, seconds: 300, mic: room).first?.at, 261 + 240)
        // Time nobody measured (a dialog held the tick for five minutes) is not five quiet minutes.
        cutter.takeStarted(at: clock)
        feed(&cutter, &clock, seconds: 30, mic: speech)
        feed(&cutter, &clock, seconds: 100, mic: room)
        clock += 300
        XCTAssertEqual(cutter.ingest(mic: 0, system: 0, at: clock), .none)
        XCTAssertEqual(cutter.quietFor, 0)
        // A clock that is not a number or runs backwards is no sample.
        XCTAssertEqual(cutter.ingest(mic: 0, system: 0, at: .nan), .none)
        XCTAssertEqual(cutter.ingest(mic: 0, system: 0, at: clock - 50), .none)
    }

    func testAStalledTickInASilentTakeDoesNotThrowItAwayAtOnce() {
        var clock = 0.0
        var cutter = DaySessionCutter(now: clock)
        feed(&cutter, &clock, seconds: 100, mic: room)
        clock += 900   // fifteen unmeasured minutes: unknown, so not a reason to discard
        XCTAssertEqual(cutter.ingest(mic: 0, system: 0, at: clock), .none)
        XCTAssertFalse(cutter.takeIsSession, "time nobody measured is not sound: the take is still silent")
        XCTAssertTrue(feed(&cutter, &clock, seconds: 59, mic: room).isEmpty)
        XCTAssertEqual(feed(&cutter, &clock, seconds: 5, mic: room).first?.event, .discardTake,
                       "a minute of measured quiet later the silent take goes")
    }

    func testModalDialogsDoNotMakeASilentNightASession() {
        var clock = 0.0
        var cutter = DaySessionCutter(now: clock)
        for _ in 0..<5 {   // five stalls of 8 s each, in silence
            feed(&cutter, &clock, seconds: 70, mic: room)
            clock += 8
            _ = cutter.ingest(mic: 0, system: 0, at: clock)
        }
        XCTAssertFalse(cutter.takeIsSession)
        XCTAssertEqual(cutter.soundSeconds, 0)
    }

    func testTheDayEndsAtItsLength() {
        var clock = 0.0
        var cutter = DaySessionCutter(policy: .init(config: DayModeConfig(), length: .twoHours), now: clock)
        let events = feed(&cutter, &clock, seconds: 8000, mic: speech)
        XCTAssertEqual(events.first?.event, .dayOver(keepTake: true))
        XCTAssertEqual(events.first?.at, 7200)
        XCTAssertEqual(cutter.sessionsKept, 1)
        XCTAssertEqual(cutter.ingest(mic: speech, system: 0, at: clock + 1), .none, "nothing after the day is over")
    }

    func testTheDayEndsWithNothingToKeep() {
        var clock = 0.0
        var cutter = DaySessionCutter(policy: .init(sessionSilence: 240, dayLength: 300), now: clock)
        XCTAssertEqual(feed(&cutter, &clock, seconds: 400, mic: room).first?.event, .dayOver(keepTake: false))
        XCTAssertEqual(cutter.sessionsKept, 0)
    }

    func testAMacAsleepOvernightDoesNotRecordTheRestTomorrow() {
        var clock = 0.0
        var cutter = DaySessionCutter(policy: .init(config: DayModeConfig(), length: .eightHours), now: clock)
        feed(&cutter, &clock, seconds: 3600, mic: speech)
        // The monotonic clock stood still while the Mac slept; the wall clock did not.
        clock += 1
        XCTAssertEqual(cutter.ingest(mic: speech, system: 0, at: clock, wallElapsed: 14 * 3600), .dayOver(keepTake: true))
    }

    func testUntilIStopNeverEndsByItself() {
        var clock = 0.0
        var cutter = DaySessionCutter(policy: .init(config: DayModeConfig(), length: .untilStopped), now: clock)
        XCTAssertTrue(feed(&cutter, &clock, seconds: 40_000, mic: speech).isEmpty)
        XCTAssertEqual(cutter.ingest(mic: speech, system: 0, at: clock + 1, wallElapsed: 1e9), .none)
    }

    func testFinishedText() {
        XCTAssertEqual(DaySessionCutter.finishedText(sessions: 0).body, "Nothing was heard, so nothing was kept.")
        XCTAssertEqual(DaySessionCutter.finishedText(sessions: 1).body, "1 session was recorded. Its note follows.")
        XCTAssertEqual(DaySessionCutter.finishedText(sessions: 6).body, "6 sessions were recorded. Their notes follow.")
    }
}
