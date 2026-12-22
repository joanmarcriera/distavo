import XCTest
import FluidAudio
import DistavoCore
@testable import DistavoEmbedded

final class LiveModelInstallEngineTests: XCTestCase {
    /// No model id is asked for, so nothing on disk is read and nothing is downloaded.
    func testAPrefetchCancelledWhileItWaitsForItsTurnStops() async {
        let coordinator = ModelCoordinator()
        let (release, gate) = AsyncStream<Void>.makeStream()
        let (entered, holding) = AsyncStream<Void>.makeStream()
        let holder = Task {
            try? await coordinator.withExclusiveAccess {
                holding.yield()
                for await _ in release { break }
            }
        }
        for await _ in entered { break }
        let waiting = Task {
            try await coordinator.prefetch(ids: [], includeDetector: false) { _ in XCTFail("downloaded") }
        }
        try? await Task.sleep(nanoseconds: 100_000_000)   // let it queue
        waiting.cancel()
        gate.yield()
        do {
            let outcome = try await waiting.value
            XCTFail("expected a cancellation, got \(outcome)")
        } catch {
            XCTAssertTrue(error is CancellationError, "\(error)")
        }
        _ = await holder.value
    }

    func testAWrappedNetworkFailureIsStillSaidAsOne() {
        let offline = LiveModelInstall.failureText(URLError(.notConnectedToInternet))
        let midFile = DownloadError.downloadFailed(path: "weights.bin", underlying: URLError(.networkConnectionLost))
        XCTAssertEqual(LiveModelInstall.failureText(LiveModelDownloadError.plain(midFile)), offline)
        let stalled = DownloadError.stalled(path: "weights.bin", window: 30)
        XCTAssertEqual(LiveModelInstall.failureText(LiveModelDownloadError.plain(stalled)), offline)
        let full = DownloadError.downloadFailed(path: "weights.bin", underlying: CocoaError(.fileWriteOutOfSpace))
        XCTAssertEqual(LiveModelInstall.failureText(LiveModelDownloadError.plain(full)),
                       LiveModelInstall.failureText(CocoaError(.fileWriteOutOfSpace)))
        XCTAssertEqual(LiveModelDownloadError.plain(DownloadError.invalidResponse).localizedDescription,
                       DownloadError.invalidResponse.localizedDescription)
    }
}
