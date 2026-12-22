import Foundation
import FluidAudio

/// FluidAudio wraps the cause of a failed file in its own enum, which hides it from `LiveModelInstall.failureText`.
public enum LiveModelDownloadError {
    public static func plain(_ error: Error) -> Error {
        switch error as? DownloadError {
        case .downloadFailed(_, let underlying): return plain(underlying)
        case .stalled: return URLError(.timedOut)
        default: return error
        }
    }
}
