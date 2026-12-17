// RecordingNoticeTests - the line the owner can paste into the call chat when a recording starts.
import XCTest
@testable import DistavoCore

final class RecordingNoticeTests: XCTestCase {
    private func decode(_ json: String) throws -> Config {
        try JSONDecoder().decode(Config.self, from: Data(json.utf8))
    }

    private func config(enabled: Bool, text: String = "") -> Config {
        var c = Config()
        c.recording.noticeEnabled = enabled
        c.recording.noticeText = text
        return c
    }

    func testOffForAConfigPredatingTheKeysAndForFreshInstalls() throws {
        let old = try decode(#"{"recording":{"clip_lead_seconds":5}}"#)
        XCTAssertFalse(old.recording.noticeEnabled)
        XCTAssertEqual(old.recording.noticeText, "")
        XCTAssertNil(RecordingNotice.text(config: old, language: "en"))
        XCTAssertNil(RecordingNotice.text(config: try decode("{}"), language: "en"))
        let fresh = Config.recommendedForThisMac()
        XCTAssertFalse(fresh.recording.noticeEnabled)
        XCTAssertNil(RecordingNotice.text(config: fresh, language: "ca"))
        XCTAssertEqual(RecordingOptions(), Config().recording)
    }

    func testEnabledGivesTheBuiltInTextPerLanguage() {
        let c = config(enabled: true)
        XCTAssertEqual(RecordingNotice.text(config: c, language: "en"),
                       "I'm recording this call for my own notes. The recording stays on my computer. Tell me if you'd rather I didn't.")
        let ca = RecordingNotice.text(config: c, language: "ca")
        XCTAssertEqual(ca, "Estic gravant aquesta trucada per a les meves notes. La gravació es queda al meu ordinador. Digueu-m'ho si preferiu que no ho faci.")
        let es = RecordingNotice.text(config: c, language: "es")
        XCTAssertEqual(es, "Estoy grabando esta llamada para mis propias notas. La grabación se queda en mi ordenador. Avisadme si preferís que no lo haga.")
    }

    func testLanguageCodeIsNormalisedAndUnknownFallsBackToEnglish() {
        let c = config(enabled: true)
        let en = RecordingNotice.defaultText(language: "en")
        XCTAssertEqual(RecordingNotice.text(config: c, language: nil), en)
        XCTAssertEqual(RecordingNotice.text(config: c, language: ""), en)
        XCTAssertEqual(RecordingNotice.text(config: c, language: "fr"), en)
        XCTAssertEqual(RecordingNotice.text(config: c, language: "zz-ZZ"), en)
        XCTAssertEqual(RecordingNotice.text(config: c, language: "ca-ES"), RecordingNotice.defaultText(language: "ca"))
        XCTAssertEqual(RecordingNotice.text(config: c, language: "ES_es"), RecordingNotice.defaultText(language: "es"))
        XCTAssertEqual(RecordingNotice.text(config: c, language: " Ca "), RecordingNotice.defaultText(language: "ca"))
        XCTAssertNotEqual(RecordingNotice.defaultText(language: "ca"), en)
    }

    func testOwnTextWinsInEveryLanguageAndIsTrimmed() {
        let c = config(enabled: true, text: "  Heads up: I record for my notes.  \n")
        XCTAssertEqual(RecordingNotice.text(config: c, language: "ca"), "Heads up: I record for my notes.")
        XCTAssertEqual(RecordingNotice.text(config: c, language: "en"), "Heads up: I record for my notes.")
    }

    func testBlankOwnTextMeansTheBuiltInOne() {
        XCTAssertEqual(RecordingNotice.text(config: config(enabled: true, text: " \n\t "), language: "en"),
                       RecordingNotice.defaultText(language: "en"))
    }

    func testOwnTextIsCappedAndNeverReturnedWhenDisabled() {
        XCTAssertEqual(RecordingNotice.maxCharacters, 500)
        let long = String(repeating: "x", count: 5000)
        let out = RecordingNotice.text(config: config(enabled: true, text: long), language: "en") ?? ""
        XCTAssertEqual(out.count, 500)
        XCTAssertTrue(out.hasSuffix("…"))
        XCTAssertNil(RecordingNotice.text(config: config(enabled: false, text: "mine"), language: "en"))
        // Unicode survives and is not split in the middle.
        let emoji = RecordingNotice.text(config: config(enabled: true, text: String(repeating: "👩‍💻", count: 800)), language: "en") ?? ""
        XCTAssertEqual(emoji.count, 500)
    }

    func testKeysRoundTripAndWrongTypesFallBack() throws {
        var cfg = Config()
        cfg.recording.noticeEnabled = true
        cfg.recording.noticeText = "Mine"
        let back = try JSONDecoder().decode(Config.self, from: try JSONEncoder().encode(cfg))
        XCTAssertEqual(back.recording, cfg.recording)
        let json = String(decoding: try JSONEncoder().encode(cfg), as: UTF8.self)
        XCTAssertTrue(json.contains("\"notice_enabled\""))
        XCTAssertTrue(json.contains("\"notice_text\""))
        let bad = try decode(#"{"recording":{"notice_enabled":"yes","notice_text":7,"clip_lead_seconds":9}}"#).recording
        XCTAssertFalse(bad.noticeEnabled)
        XCTAssertEqual(bad.noticeText, "")
        XCTAssertEqual(bad.clipLeadSeconds, 9)
    }
}
