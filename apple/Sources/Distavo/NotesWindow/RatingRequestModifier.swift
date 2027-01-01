#if EDITION_APPSTORE
import DistavoCore
import StoreKit
import SwiftUI

/// Asks for an App Store rating while the Notes window is being read (`RatingRequest`). Apple's dialog; Distavo neither
/// sees nor stores the answer.
struct RatingRequestModifier: ViewModifier {
    @ObservedObject var controller: WatcherController
    @ObservedObject var model: NotesModel
    @Environment(\.requestReview) private var requestReview
    private static let key = "distavo.ratingAsked"

    func body(content: Content) -> some View {
        content.task(id: model.selection) {
            // Half a minute with one note chosen: reading, not passing through. Another choice starts it again.
            guard !model.selection.isEmpty, (try? await Task.sleep(nanoseconds: 30_000_000_000)) != nil else { return }
            let last = UserDefaults.standard.data(forKey: Self.key).flatMap { try? JSONDecoder().decode(RatingRequest.Asked.self, from: $0) }
            let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? ""
            let busy = controller.capture.isRecording || controller.noteHoldReason != nil || !controller.failedRecordings.isEmpty
            guard RatingRequest.isDue(notes: model.entries.count, busy: busy, last: last, version: version, now: Date()) else { return }
            UserDefaults.standard.set(try? JSONEncoder().encode(RatingRequest.Asked(version: version, at: Date())), forKey: Self.key)
            requestReview()
        }
    }
}
#endif
