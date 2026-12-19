import XCTest
@testable import DistavoCore

/// `SpeakerNaming`: which right-click items a speaker of the transcript window gets, and whether a typed name
/// may be applied. Invented names only.
final class SpeakerNamingTests: XCTestCase {

    private let present = ["SPEAKER_00", "SPEAKER_01", "Anna"]

    // MARK: Items

    func testAnUnnamedSpeakerCanBeNamedOrBeMe() {
        let plan = SpeakerNaming.plan(label: "SPEAKER_01", noteOwner: "Marc", voiceProfilesOn: false)
        XCTAssertEqual(plan.items, [.nameThisSpeaker, .thisIsMe])
        XCTAssertFalse(plan.offerRemember)
    }

    func testANamedSpeakerCanOnlyBeRenamed() {
        let plan = SpeakerNaming.plan(label: "Anna", noteOwner: "Marc", voiceProfilesOn: false)
        XCTAssertEqual(plan.items, [.rename])
    }

    func testTheOwnerAlreadyNamedIsOnlyOfferedARename() {
        for label in ["Marc", "Marc (me)", "marc"] {
            XCTAssertEqual(SpeakerNaming.plan(label: label, noteOwner: "Marc", voiceProfilesOn: true).items, [.rename], label)
        }
    }

    func testThisIsMeIsNotOfferedWithoutAUsableOwnerName() {
        for owner in ["", "   ", "SPEAKER_03", "A[B]", String(repeating: "x", count: 81)] {
            XCTAssertEqual(SpeakerNaming.plan(label: "SPEAKER_00", noteOwner: owner, voiceProfilesOn: false).items,
                           [.nameThisSpeaker], "owner \(owner.prefix(12))")
        }
    }

    func testTheDefaultOwnerMeIsAUsableName() {
        XCTAssertEqual(SpeakerNaming.plan(label: "SPEAKER_00", noteOwner: "Me", voiceProfilesOn: false).items,
                       [.nameThisSpeaker, .thisIsMe])
    }

    func testRememberIsOfferedOnlyWhenVoiceProfilesAreOn() {
        XCTAssertTrue(SpeakerNaming.plan(label: "SPEAKER_00", noteOwner: "Marc", voiceProfilesOn: true).offerRemember)
        XCTAssertTrue(SpeakerNaming.plan(label: "Anna", noteOwner: "Marc", voiceProfilesOn: true).offerRemember)
        XCTAssertFalse(SpeakerNaming.plan(label: "Anna", noteOwner: "Marc", voiceProfilesOn: false).offerRemember)
    }

    func testNoItemsForASegmentWithNoSpeaker() {
        for label in [nil, "", "  ", "SPEAKER_UNKNOWN", "Unlabelled"] as [String?] {
            let plan = SpeakerNaming.plan(label: label, noteOwner: "Marc", voiceProfilesOn: true)
            XCTAssertEqual(plan.items, [], "\(label ?? "nil")")
            XCTAssertFalse(plan.offerRemember)
        }
    }

    // MARK: Names

    func testAGoodNameIsOkAndTrimmed() {
        XCTAssertEqual(SpeakerNaming.check(label: "SPEAKER_00", name: "  Pere  ", present: present), .ok("Pere"))
    }

    func testTheSameNameAsTheLabelChangesNothing() {
        XCTAssertEqual(SpeakerNaming.check(label: "Anna", name: " Anna ", present: present), .unchanged)
    }

    func testAnEmptyNameAndMalformedNamesAreRefusedWithTheRenameSheetsRules() {
        XCTAssertEqual(SpeakerNaming.check(label: "SPEAKER_00", name: "   ", present: present), .invalid(.empty))
        for bad in ["A [b]", "Pe\nre", String(repeating: "x", count: SpeakerRename.maxNameLength + 1)] {
            XCTAssertEqual(SpeakerNaming.check(label: "SPEAKER_00", name: bad, present: present), .invalid(.malformed), bad)
        }
        XCTAssertEqual(SpeakerNaming.check(label: "SPEAKER_00", name: String(repeating: "x", count: SpeakerRename.maxNameLength),
                                           present: present), .ok(String(repeating: "x", count: SpeakerRename.maxNameLength)))
    }

    func testAnEngineLabelIsNotAName() {
        XCTAssertEqual(SpeakerNaming.check(label: "SPEAKER_00", name: "SPEAKER_07", present: present), .invalid(.looksLikeLabel))
    }

    func testANameAnotherSpeakerAlreadyHasIsAMergeAndSaysSo() {
        XCTAssertEqual(SpeakerNaming.check(label: "SPEAKER_01", name: "Anna", present: present), .merge("Anna"))
        // "This Is Me" while another speaker already carries the owner's name is the same case.
        XCTAssertEqual(SpeakerNaming.check(label: "SPEAKER_01", name: "Marc", present: present + ["Marc"]), .merge("Marc"))
    }

    func testAMessageForEveryRefusal() {
        for reason in [SpeakerNaming.Refusal.empty, .malformed, .looksLikeLabel] {
            XCTAssertFalse(reason.message.isEmpty)
        }
        XCTAssertTrue(SpeakerNaming.Refusal.malformed.message.contains("\(SpeakerRename.maxNameLength)"))
    }

    // MARK: Remembering

    func testNothingIsRememberedUnlessTickedAndOffered() {
        XCTAssertEqual(SpeakerNaming.voicesToRemember(name: "Pere", ticked: true, voiceProfilesOn: true), ["Pere"])
        XCTAssertEqual(SpeakerNaming.voicesToRemember(name: "Pere", ticked: false, voiceProfilesOn: true), [])
        XCTAssertEqual(SpeakerNaming.voicesToRemember(name: "Pere", ticked: true, voiceProfilesOn: false), [])
        XCTAssertEqual(SpeakerNaming.voicesToRemember(name: "SPEAKER_03", ticked: true, voiceProfilesOn: true), [])
        XCTAssertEqual(SpeakerNaming.voicesToRemember(name: "  ", ticked: true, voiceProfilesOn: true), [])
    }

    func testThisIsMeNeverRemembersAVoice() {
        // The item carries no tick, so the app never asks to remember: pinned as a rule of the plan.
        XCTAssertFalse(SpeakerNaming.Item.thisIsMe.canRemember)
        XCTAssertTrue(SpeakerNaming.Item.nameThisSpeaker.canRemember)
        XCTAssertTrue(SpeakerNaming.Item.rename.canRemember)
    }

    // MARK: A window that is behind the disk never renames

    func testAWindowThatIsBehindTheDiskReloadsAndStops() {
        XCTAssertEqual(SpeakerNaming.freshness(loaded: "v1", now: "v1"), .proceed)
        XCTAssertEqual(SpeakerNaming.freshness(loaded: "v1", now: "v2"), .reloadAndStop)
        XCTAssertEqual(SpeakerNaming.freshness(loaded: String?.none, now: "v1"), .reloadAndStop, "nothing to compare with: not proven fresh")
        XCTAssertEqual(SpeakerNaming.staleMessage, "The transcript changed. Try again.")
    }

    func testTheRealFingerprintMovesWhenAnotherWindowRenamesTheSpeaker() throws {
        let dir = TestTemp.root.appendingPathComponent("distavo-naming-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let seg = TranscriptSegments.url(workDir: dir, base: "b")
        try Data("{\"a\":1}".utf8).write(to: seg)
        let loaded = TranscriptEditStore.fingerprint(workDir: dir, base: "b")
        XCTAssertEqual(SpeakerNaming.freshness(loaded: loaded, now: TranscriptEditStore.fingerprint(workDir: dir, base: "b")), .proceed)
        try Data("{\"a\":2}".utf8).write(to: seg)
        XCTAssertEqual(SpeakerNaming.freshness(loaded: loaded, now: TranscriptEditStore.fingerprint(workDir: dir, base: "b")), .reloadAndStop)
    }
}
