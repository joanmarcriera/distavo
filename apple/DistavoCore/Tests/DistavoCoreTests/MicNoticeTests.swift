import XCTest
@testable import DistavoCore

/// The buttons, chooser and stale-click rules of the "microphone is silent" notification (Vikunja #3930). Pure.
final class MicNoticeTests: XCTestCase {
    private func diag(_ p: MicDiagnosis.Permission, name: String? = "USB Mic", muted: Bool = false) -> MicDiagnosis.Result {
        MicDiagnosis.diagnose(permission: p, inputName: name, inputMuted: muted)
    }

    // MARK: Which buttons

    func testButtonsFollowTheDiagnosis() {
        XCTAssertEqual(MicNoticePlan.make(diagnosis: diag(.denied), otherInputs: 3).buttons, [.openSettings, .ignore])
        XCTAssertEqual(MicNoticePlan.make(diagnosis: diag(.undetermined), otherInputs: 3).buttons, [.openSettings, .ignore])
        XCTAssertEqual(MicNoticePlan.make(diagnosis: diag(.restricted), otherInputs: 3).buttons, [.ignore])
        // Muted: Switch Input…, and the Sound pane where the volume or mute switch is.
        XCTAssertEqual(MicNoticePlan.make(diagnosis: diag(.granted, muted: true), otherInputs: 1).buttons, [.switchInput, .openSettings, .ignore])
        XCTAssertEqual(MicNoticePlan.make(diagnosis: diag(.granted, muted: true), otherInputs: 1).settings, .soundInput)
        XCTAssertEqual(MicNoticePlan.make(diagnosis: diag(.granted), otherInputs: 1).buttons, [.switchInput, .openSettings, .ignore])
    }

    func testNoSwitchWhenThereIsNothingToSwitchTo() {
        let plan = MicNoticePlan.make(diagnosis: diag(.granted), otherInputs: 0)
        XCTAssertEqual(plan.buttons, [.openSettings, .ignore])
        let muted = MicNoticePlan.make(diagnosis: diag(.granted, muted: true), otherInputs: 0)
        XCTAssertEqual(muted.buttons, [.openSettings, .ignore])
    }

    func testNoSwitchWhenPermissionIsDeniedEvenWithManyInputs() {
        for p in [MicDiagnosis.Permission.denied, .restricted, .undetermined] {
            XCTAssertFalse(MicNoticePlan.make(diagnosis: diag(p), otherInputs: 5).buttons.contains(.switchInput), "\(p)")
        }
    }

    func testIgnoreIsAlwaysThereAndLast() {
        for p in [MicDiagnosis.Permission.denied, .granted, .undetermined, .restricted] {
            for others in [0, 1, 4] {
                let b = MicNoticePlan.make(diagnosis: diag(p, name: nil), otherInputs: others).buttons
                XCTAssertEqual(b.last, .ignore)
            }
        }
    }

    func testSettingsTargetIsPrivacyForPermissionAndSoundOtherwise() {
        XCTAssertEqual(MicNoticePlan.make(diagnosis: diag(.denied), otherInputs: 0).settings, .privacyMicrophone)
        XCTAssertEqual(MicNoticePlan.make(diagnosis: diag(.undetermined), otherInputs: 0).settings, .privacyMicrophone)
        XCTAssertEqual(MicNoticePlan.make(diagnosis: diag(.granted), otherInputs: 0).settings, .soundInput)
        XCTAssertTrue(MicSettingsTarget.privacyMicrophone.urlString.hasSuffix("Privacy_Microphone"))
        XCTAssertTrue(MicSettingsTarget.privacyMicrophone.urlString.hasPrefix("x-apple.systempreferences:"))
        XCTAssertTrue(MicSettingsTarget.soundInput.urlString.hasPrefix("x-apple.systempreferences:"))
        XCTAssertNotEqual(MicSettingsTarget.privacyMicrophone.urlString, MicSettingsTarget.soundInput.urlString)
    }

    /// Notification buttons belong to a category, not to a notification. The registered categories are pinned
    /// literally: changing one is a deliberate act that also needs this list (and the manual checks) updated.
    func testRegisteredCategoriesArePinned() {
        let pinned: [String: [MicNoticeButton]] = [
            "distavo.micsilent.switch-settings-ignore": [.switchInput, .openSettings, .ignore],
            "distavo.micsilent.switch-ignore": [.switchInput, .ignore],
            "distavo.micsilent.settings-ignore": [.openSettings, .ignore],
            "distavo.micsilent.ignore": [.ignore],
        ]
        let all = MicNoticePlan.allCategories
        XCTAssertEqual(Set(all.map(\.categoryID)), Set(pinned.keys))
        XCTAssertEqual(all.count, pinned.count)
        for plan in all { XCTAssertEqual(plan.buttons, pinned[plan.categoryID], plan.categoryID) }
        for (id, buttons) in pinned { XCTAssertEqual(MicNoticePlan.buttons(forCategory: id), buttons) }
        XCTAssertNil(MicNoticePlan.buttons(forCategory: "distavo.micsilent.nope"))
    }

    /// Whatever a diagnosis produces lands in one of the registered categories (nothing is posted without buttons).
    func testEveryPlanLandsInARegisteredCategory() {
        let ids = Set(MicNoticePlan.allCategories.map(\.categoryID))
        for p in [MicDiagnosis.Permission.denied, .granted, .undetermined, .restricted] {
            for name in [nil, "USB Mic"] as [String?] {
                for muted in [false, true] {
                    for others in [0, 1, 2] {
                        let plan = MicNoticePlan.make(diagnosis: diag(p, name: name, muted: muted), otherInputs: others)
                        XCTAssertTrue(ids.contains(plan.categoryID), "\(p) \(String(describing: name)) \(muted) \(others)")
                    }
                }
            }
        }
    }

    func testButtonTitlesAndActionIDs() {
        XCTAssertEqual(MicNoticeButton.openSettings.title, "Open Microphone Settings")
        XCTAssertEqual(MicNoticeButton.switchInput.title, "Switch Input\u{2026}")
        XCTAssertEqual(MicNoticeButton.ignore.title, "Ignore")
        for b in MicNoticeButton.allCases { XCTAssertEqual(MicNoticeButton(actionID: b.rawValue), b) }
        XCTAssertNil(MicNoticeButton(actionID: "com.apple.UNNotificationDefaultActionIdentifier"))
    }

    // MARK: The chooser

    private func dev(_ id: String, _ name: String, inCh: Int = 1) -> InputDeviceInfo {
        InputDeviceInfo(id: id, name: name, inputChannels: inCh)
    }

    func testChooserListsRealInputsAndMarksTheCurrentOne() {
        let devices = [dev("a", "MacBook Pro Microphone"), dev("b", "USB Mic"), dev("c", "BlackHole 2ch"),
                       dev("d", "Speakers", inCh: 0), dev("e", "Distavo Aggregate")]
        let choices = MicInputChooser.choices(devices: devices, currentID: "b")
        XCTAssertEqual(choices.map(\.id), ["b", "a"])           // virtual, output-only and our own aggregate are out
        XCTAssertEqual(choices.filter(\.isCurrent).map(\.id), ["b"])
        XCTAssertTrue(choices[0].label.contains("current"))
        XCTAssertFalse(choices[1].label.contains("current"))
        XCTAssertEqual(MicInputChooser.otherInputs(devices: devices, currentID: "b"), 1)
    }

    func testChooserWithOneInputOffersNothingToSwitchTo() {
        let devices = [dev("a", "MacBook Pro Microphone")]
        XCTAssertEqual(MicInputChooser.otherInputs(devices: devices, currentID: "a"), 0)
        XCTAssertEqual(MicInputChooser.otherInputs(devices: devices, currentID: nil), 1)   // no current input: that one is a choice
        XCTAssertEqual(MicInputChooser.otherInputs(devices: [], currentID: nil), 0)
    }

    func testChooserNamesAreSanitisedCappedAndDistinct() {
        let evil = "Mic\u{202E}evil\n" + String(repeating: "x", count: 200)
        let devices = [dev("a", evil), dev("b", "Same"), dev("c", "Same"), dev("d", "  ")]
        let choices = MicInputChooser.choices(devices: devices, currentID: nil)
        for c in choices {
            XCTAssertFalse(c.label.unicodeScalars.contains { $0.value < 0x20 || $0.value == 0x202E })
            XCTAssertLessThanOrEqual(c.label.count, RecordingInput.maxNameLength + 1)   // the cap plus its ellipsis
            XCTAssertFalse(c.label.isEmpty)
        }
        XCTAssertEqual(Set(choices.map(\.label)).count, choices.count, "two devices with one name stay tellable apart")
        XCTAssertEqual(Set(choices.map(\.id)).count, 4)
    }

    func testChooserListsEachIDOnce() {
        let devices = [dev("a", "Mic"), dev("a", "Mic")]
        XCTAssertEqual(MicInputChooser.choices(devices: devices, currentID: nil).count, 1)
    }

    // MARK: A click on the notification

    func testStaleSwitchAndIgnoreDoNothingButSettingsStillOpen() {
        XCTAssertEqual(MicNoticeClick.resolve(.switchInput, noticeToken: "r1", currentToken: nil), .recordingEnded)
        XCTAssertEqual(MicNoticeClick.resolve(.ignore, noticeToken: "r1", currentToken: nil), .recordingEnded)
        XCTAssertEqual(MicNoticeClick.resolve(.switchInput, noticeToken: "r1", currentToken: "r2"), .otherRecording)
        XCTAssertEqual(MicNoticeClick.resolve(.ignore, noticeToken: nil, currentToken: "r2"), .otherRecording)
        XCTAssertEqual(MicNoticeClick.resolve(.openSettings, noticeToken: "r1", currentToken: nil), .act)
        XCTAssertEqual(MicNoticeClick.resolve(.openSettings, noticeToken: nil, currentToken: "r2"), .act)
        XCTAssertEqual(MicNoticeClick.resolve(.switchInput, noticeToken: "r1", currentToken: "r1"), .act)
        XCTAssertEqual(MicNoticeClick.resolve(.ignore, noticeToken: "r1", currentToken: "r1"), .act)
    }

    func testStaleNoticesNameTheirReason() {
        XCTAssertNil(MicNoticeClick.notice(for: .act))
        XCTAssertTrue(MicNoticeClick.notice(for: .recordingEnded)!.body.contains("ended"))
        XCTAssertEqual(MicNoticeClick.notice(for: .otherRecording)!.body,
                       "That warning was for an earlier recording. The microphone was not changed.")
    }

    // MARK: After the chooser closed

    func testChosenInputIsSwitchedTo() {
        let devices = [dev("a", "Built-in"), dev("b", "USB Mic")]
        XCTAssertEqual(MicManualSwitch.decide(chosenID: "b", currentID: "a", available: devices, noticeToken: "r", currentToken: "r"), .switchTo("b"))
    }

    func testRecordingEndedWhileTheChooserWasOpenChangesNothing() {
        let devices = [dev("a", "Built-in"), dev("b", "USB Mic")]
        XCTAssertEqual(MicManualSwitch.decide(chosenID: "b", currentID: "a", available: devices, noticeToken: "r", currentToken: nil), .recordingEnded)
        XCTAssertEqual(MicManualSwitch.decide(chosenID: "b", currentID: "a", available: devices, noticeToken: "r", currentToken: "other"), .recordingEnded)
    }

    func testUnpluggedWhileTheChooserWasOpen() {
        let devices = [dev("a", "Built-in")]
        XCTAssertEqual(MicManualSwitch.decide(chosenID: "b", currentID: "a", available: devices, noticeToken: "r", currentToken: "r"), .deviceGone)
        // A virtual device is never a valid manual target either (the chooser never listed it).
        let virtual = [dev("a", "Built-in"), dev("v", "BlackHole 16ch")]
        XCTAssertEqual(MicManualSwitch.decide(chosenID: "v", currentID: "a", available: virtual, noticeToken: "r", currentToken: "r"), .deviceGone)
    }

    func testChoosingTheCurrentInputChangesNothing() {
        let devices = [dev("a", "Built-in"), dev("b", "USB Mic")]
        XCTAssertEqual(MicManualSwitch.decide(chosenID: "a", currentID: "a", available: devices, noticeToken: "r", currentToken: "r"), .alreadyCurrent)
    }

    func testOneNoticeTextPerNonSwitchOutcome() {
        XCTAssertNil(MicManualSwitch.notice(for: .switchTo("b")))
        for d in [MicManualSwitch.Decision.recordingEnded, .deviceGone, .alreadyCurrent] {
            let n = MicManualSwitch.notice(for: d)
            XCTAssertNotNil(n)
            XCTAssertFalse(n!.title.isEmpty)
        }
        XCTAssertTrue(MicManualSwitch.notice(for: .recordingEnded)!.body.lowercased().contains("ended"))
        XCTAssertTrue(MicManualSwitch.failureNotice(chosen: "USB Mic", stillOn: "Built-in").body.contains("Built-in"))
        XCTAssertTrue(MicManualSwitch.failureNotice(chosen: "USB Mic", stillOn: nil).body.contains("USB Mic"))
        let evil = MicManualSwitch.failureNotice(chosen: "A\u{202E}B\n", stillOn: nil).body
        XCTAssertFalse(evil.contains("\u{202E}"))
        XCTAssertFalse(evil.contains("\n"))
    }

    // MARK: Muted input

    func testMuteVerdict() {
        XCTAssertFalse(MicInputMute.isMuted(muteFlags: [], volumes: []), "a device with neither property is not muted")
        XCTAssertTrue(MicInputMute.isMuted(muteFlags: [1], volumes: []))
        XCTAssertFalse(MicInputMute.isMuted(muteFlags: [0], volumes: [0.7]))
        XCTAssertTrue(MicInputMute.isMuted(muteFlags: [], volumes: [0]))
        XCTAssertTrue(MicInputMute.isMuted(muteFlags: [0], volumes: [0, 0]), "zero input volume on every channel")
        XCTAssertFalse(MicInputMute.isMuted(muteFlags: [], volumes: [0, 0.4]), "one live channel is a live microphone")
        XCTAssertFalse(MicInputMute.isMuted(muteFlags: [1, 0], volumes: []), "one unmuted channel is a live microphone")
        XCTAssertTrue(MicInputMute.isMuted(muteFlags: [1, 1], volumes: []))
        XCTAssertFalse(MicInputMute.isMuted(muteFlags: [], volumes: [.nan]))
    }

    func testMutedReadingReachesTheDiagnosis() {
        let d = MicDiagnosis.diagnose(permission: .granted, inputName: "USB Mic", inputMuted: MicInputMute.isMuted(muteFlags: [1], volumes: []))
        XCTAssertEqual(d.cause, .inputMuted)
    }
}

final class RecordingInputManualTests: XCTestCase {
    func testAutomaticSidecarAndFooterAreUnchanged() throws {
        let value = RecordingInput(inputName: "USB Mic", startedOn: "Built-in", switched: true)
        XCTAssertFalse(value.manual)
        let json = try String(data: JSONEncoder().encode(value), encoding: .utf8) ?? ""
        XCTAssertFalse(json.contains("manual"), "an automatic switch writes the same sidecar as before")
        XCTAssertTrue(try XCTUnwrap(value.footerNote()).contains("which was silent"))
    }

    func testOldSidecarWithoutTheKeyDecodesAsAutomatic() throws {
        let old = #"{"input_name":"USB Mic","started_on":"Built-in","switched":true}"#.data(using: .utf8)!
        let v = try JSONDecoder().decode(RecordingInput.self, from: old)
        XCTAssertFalse(v.manual)
    }

    func testManualSwitchSaysSoAndRoundTrips() throws {
        let value = RecordingInput(inputName: "USB Mic", startedOn: "Built-in", switched: true, manual: true)
        let note = try XCTUnwrap(value.footerNote())
        XCTAssertTrue(note.contains("started on Built-in"))
        XCTAssertTrue(note.contains("ended on USB Mic"))
        XCTAssertFalse(note.contains("Distavo switched"), "the owner chose this one")
        XCTAssertFalse(note.contains("\n"))
        let dir = TestTemp.root.appendingPathComponent("distavo-input-manual-\(UUID().uuidString)")
        try value.save(workDir: dir, base: "m")
        XCTAssertEqual(RecordingInput.load(workDir: dir, base: "m"), value)
    }
}
