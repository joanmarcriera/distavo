#if UNLOCK_ENABLED
import DistavoCore
import DistavoUnlock
import StoreKit
import SwiftUI

// What is said about the unlock, and where (docs/unlock-design.md): one line in the Notes window, a section in Settings >
// General, and a sheet that only the "notes are waiting" button opens. The words are `UnlockText`.

/// Under the list of notes; nothing for whoever has the unlock.
struct UnlockLine: View {
    @ObservedObject var controller: WatcherController
    @ObservedObject var unlock: UnlockCenter

    var body: some View {
        if let line = UnlockText.line(unlock.allowance) {
            Divider()
            HStack {
                Text(controller.notesWaiting.isEmpty ? line : UnlockText.waiting(controller.notesWaiting.count))
                    .font(.caption).foregroundStyle(.secondary)
                Spacer()
                Button("Details…") {
                    if controller.notesWaiting.isEmpty { controller.showUnlockSettings() } else { controller.showsUnlockSheet = true }
                }
                .controlSize(.small)
            }
            .padding(.horizontal, 8).padding(.vertical, 6)
        }
    }
}

struct UnlockSection: View {
    @ObservedObject var controller: WatcherController
    @ObservedObject var unlock: UnlockCenter

    var body: some View {
        Section("Distavo unlock") {
            Text(UnlockText.line(unlock.allowance) ?? UnlockText.status(unlock.entitlement))
            if !unlock.entitlement.isUnlocked {
                SettingCaption(UnlockText.terms(price: unlock.price))
                UnlockButtons(unlock: unlock)
            }
            if !controller.notesWaiting.isEmpty {
                Text(UnlockText.waiting(controller.notesWaiting.count))
                WaitingTranscripts(controller: controller)
            }
        }
        .task { controller.refreshFailedRecordings(); await unlock.refreshIfNeeded() }
    }
}

struct WaitingNotesSheet: View {
    @ObservedObject var controller: WatcherController
    @ObservedObject var unlock: UnlockCenter

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(UnlockText.waiting(controller.notesWaiting.count)).font(.headline)
            Text(UnlockText.waitingExplained)
            ScrollView { WaitingTranscripts(controller: controller) }.frame(maxHeight: 140)
            Text(UnlockText.terms(price: unlock.price)).foregroundStyle(.secondary)
            UnlockButtons(unlock: unlock)
            HStack {
                Spacer()
                Button("Close") { controller.showsUnlockSheet = false }.keyboardShortcut(.cancelAction)
            }
        }
        .fixedSize(horizontal: false, vertical: true)
        .padding(20)
        .frame(width: 500)   // three buttons and the spinner, with a long price
    }
}

private struct WaitingTranscripts: View {
    @ObservedObject var controller: WatcherController

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            ForEach(controller.notesWaiting, id: \.self) { base in
                HStack {
                    Text(verbatim: base).lineLimit(1).truncationMode(.middle)
                    Spacer()
                    Button("Open Transcript") { controller.showTranscriptViewer(base: base) }.controlSize(.small)
                }
            }
        }
    }
}

private struct UnlockButtons: View {
    @ObservedObject var unlock: UnlockCenter

    var body: some View {
        HStack {
            // The price is the App Store's own; without one there is no button that could surprise anybody.
            Button(unlock.price.map { "Unlock for \($0)" } ?? "Unlock") { Task { await unlock.buy() } }
                .disabled(unlock.busy || unlock.price == nil)
            Button("Restore Purchases") { Task { await unlock.restore() } }.disabled(unlock.busy)
            if #available(macOS 15, *) { RedeemCodeButton(unlock: unlock) }
            if unlock.busy { ProgressView().controlSize(.small) }
        }
        if let notice = unlock.notice {
            Text(notice).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        } else if unlock.price == nil {
            Text("The price could not be loaded from the App Store. Distavo will try again.")
                .font(.callout).foregroundStyle(.secondary)
        }
    }
}

/// Apple's sheet for an offer code (App Store Connect > Distavo Unlock > Offer Codes). macOS 14 has no such sheet: there
/// the code is redeemed in the App Store, and Restore Purchases finds it.
@available(macOS 15, *)
private struct RedeemCodeButton: View {
    @ObservedObject var unlock: UnlockCenter
    @State private var shown = false

    var body: some View {
        Button("Redeem Code…") { shown = true }
            .disabled(unlock.busy)
            .offerCodeRedemption(isPresented: $shown) { result in
                var failed = false
                if case .failure = result { failed = true }
                Task { await unlock.codeSheetClosed(failed: failed) }
            }
    }
}
#endif
