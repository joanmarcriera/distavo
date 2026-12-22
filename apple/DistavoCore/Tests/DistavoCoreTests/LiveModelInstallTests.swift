import XCTest
@testable import DistavoCore

final class LiveModelInstallTests: XCTestCase {
    // MARK: What is shown

    func testEachStateSaysWhatItIsAndWhichButtonsItHas() {
        XCTAssertEqual(LiveModelInstallState.missing.text,
                       "The live speech model is not on this Mac (about 460 MB).")
        XCTAssertEqual(LiveModelInstallState.waiting.text, "Waiting for the current transcription to finish\u{2026}")
        XCTAssertEqual(LiveModelInstallState.downloading(percent: 42).text, "Downloading the live speech model: 42%")
        XCTAssertEqual(LiveModelInstallState.preparing.text, "Preparing the live speech model\u{2026}")
        XCTAssertEqual(LiveModelInstallState.failed("No room.").text, "No room.")
        XCTAssertEqual(LiveModelInstallState.installed.text, "Live speech model: Installed")

        let all: [LiveModelInstallState] = [.missing, .waiting, .downloading(percent: 0), .preparing,
                                            .failed("x"), .installed]
        XCTAssertEqual(all.map(\.offersInstall), [true, false, false, false, true, false])
        XCTAssertEqual(all.map(\.inProgress), [false, true, true, true, false, false])
    }

    func testDiskStateNeverOverridesARunningInstall() {
        XCTAssertEqual(LiveModelInstallState.missing.refreshed(onDisk: true), .installed)
        XCTAssertEqual(LiveModelInstallState.installed.refreshed(onDisk: false), .missing)
        XCTAssertEqual(LiveModelInstallState.failed("x").refreshed(onDisk: false), .failed("x"))
        XCTAssertEqual(LiveModelInstallState.failed("x").refreshed(onDisk: true), .installed)
        XCTAssertEqual(LiveModelInstallState.downloading(percent: 3).refreshed(onDisk: true),
                       .downloading(percent: 3))
        XCTAssertEqual(LiveModelInstallState.waiting.refreshed(onDisk: false), .waiting)
    }

    // MARK: Progress

    func testDownloadPhaseIsHalfTheFractionAndNeverGoesBack() {
        var s = LiveModelInstallState.waiting
        s = s.progressed(fraction: 0, compiling: false)
        XCTAssertEqual(s, .downloading(percent: 0))
        s = s.progressed(fraction: 0.25, compiling: false)
        XCTAssertEqual(s, .downloading(percent: 50))
        s = s.progressed(fraction: 0.1, compiling: false)   // a later spec starts again
        XCTAssertEqual(s, .downloading(percent: 50))
        s = s.progressed(fraction: 0.9, compiling: false)
        XCTAssertEqual(s, .downloading(percent: 100))
        s = s.progressed(fraction: 0.6, compiling: true)
        XCTAssertEqual(s, .preparing)
        XCTAssertEqual(s.progressed(fraction: 0.2, compiling: false), .preparing)
    }

    func testALateProgressCallbackChangesNothingAfterTheRunEnded() {
        for done: LiveModelInstallState in [.missing, .installed, .failed("x")] {
            XCTAssertEqual(done.progressed(fraction: 0.3, compiling: false), done)
            XCTAssertEqual(done.progressed(fraction: 0.9, compiling: true), done)
        }
    }

    // MARK: Why it failed

    func testNoRoomAndNoNetworkAreSaidInPlainWords() {
        let noRoom = LiveModelInstall.failureText(RetryableDependencyError("... Distavo will retry."))
        XCTAssertEqual(noRoom, "Not enough free disk space: installing needs about 920 MB free.")
        XCTAssertEqual(LiveModelInstall.failureText(CocoaError(.fileWriteOutOfSpace)), noRoom)
        XCTAssertEqual(LiveModelInstall.failureText(NSError(domain: NSPOSIXErrorDomain, code: Int(ENOSPC))), noRoom)

        let offline = "No network, or the model server could not be reached. Check the connection and try again."
        XCTAssertEqual(LiveModelInstall.failureText(URLError(.notConnectedToInternet)), offline)
        XCTAssertEqual(LiveModelInstall.failureText(URLError(.cannotFindHost)), offline)
        let wrapped = NSError(domain: "FluidAudio", code: 1,
                              userInfo: [NSUnderlyingErrorKey: URLError(.timedOut) as NSError])
        XCTAssertEqual(LiveModelInstall.failureText(wrapped), offline)

        let other = NSError(domain: "x", code: 7, userInfo: [NSLocalizedDescriptionKey: "bad manifest"])
        XCTAssertEqual(LiveModelInstall.failureText(other), "The install failed: bad manifest")
    }

    // MARK: Retrying Live Assist

    private func retry(blocked: Bool = true, present: Bool = true, day: Bool = false, dayActive: Bool = false,
                       recording: Bool = true, attached: Bool = false) -> LiveInstallRetry {
        LiveModelInstall.retry(blockedOnModel: blocked, modelPresent: present, isDaySession: day,
                               dayActive: dayActive, recording: recording, attached: attached)
    }

    func testAnOrdinaryTakeStartsOnlyWhileItStillRecords() {
        XCTAssertEqual(retry(), .startTake)
        XCTAssertEqual(retry(recording: false), .nothing)
        XCTAssertEqual(retry(attached: true), .nothing)
    }

    func testAHeldDaySessionIsReleasedAndAttachesOnlyWhenActive() {
        XCTAssertEqual(retry(day: true, dayActive: true), .attachDay)
        XCTAssertEqual(retry(day: true, dayActive: false), .releaseDay)      // the next tick loads it
        XCTAssertEqual(retry(day: true, dayActive: true, recording: false), .releaseDay)   // between takes
        XCTAssertEqual(retry(day: true, dayActive: true, attached: true), .nothing)
    }

    func testNothingIsRetriedUnlessTheModelWasTheReason() {
        for day in [false, true] {
            XCTAssertEqual(retry(blocked: false, day: day, dayActive: true), .nothing)
            XCTAssertEqual(retry(present: false, day: day, dayActive: true), .nothing)
        }
    }

    // MARK: Staging

    func testStagingSitsBesideTheModelFolderWithTheSameLastName() {
        let model = URL(fileURLWithPath: "/m/parakeet/parakeet-tdt-0.6b-v3", isDirectory: true)
        XCTAssertEqual(LiveModelInstall.stagingDirectory(for: model).path,
                       "/m/parakeet-installing/parakeet-tdt-0.6b-v3")
    }

    func testCommitReplacesAnIncompleteFolderAndRemovesStaging() throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent("live-model-\(UUID().uuidString)", isDirectory: true)
        defer { try? fm.removeItem(at: root) }
        let final = root.appendingPathComponent("parakeet/model", isDirectory: true)
        let staging = LiveModelInstall.stagingDirectory(for: final)
        try fm.createDirectory(at: staging, withIntermediateDirectories: true)
        try fm.createDirectory(at: final, withIntermediateDirectories: true)
        try Data("new".utf8).write(to: staging.appendingPathComponent("whole"))
        try Data("old".utf8).write(to: final.appendingPathComponent("half"))

        try LiveModelInstall.commit(staging: staging, to: final)

        XCTAssertEqual(try fm.contentsOfDirectory(atPath: final.path), ["whole"])
        XCTAssertFalse(fm.fileExists(atPath: staging.deletingLastPathComponent().path))
    }

    // MARK: Test hook

    func testTheModelSourceHookCountsOnlyInATestHome() {
        let env = [LiveModelInstall.testSourceKey: "/tmp/src"]
        XCTAssertEqual(LiveModelInstall.testSource(environment: env, isTestHome: true)?.path, "/tmp/src")
        XCTAssertNil(LiveModelInstall.testSource(environment: env, isTestHome: false))
        XCTAssertNil(LiveModelInstall.testSource(environment: [:], isTestHome: true))
    }

    // MARK: The blocked sentence

    func testTheBlockedSentenceOffersTheButtonAndKeepsTheRule() {
        let why = LiveAssistPolicy.modelMissing
        XCTAssertFalse(why.contains("Settings, Transcription"), why)
        XCTAssertTrue(why.contains(LiveModelInstall.buttonTitle), why)
        XCTAssertTrue(why.contains("never downloads it by itself"), why)
    }
}
