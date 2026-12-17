import XCTest
@testable import DistavoCore

/// The bundled `interview_debrief` template: the owner's OWN interview, as the candidate. Chosen by hand only.
final class InterviewDebriefTemplateTests: XCTestCase {

    private func template() throws -> SummaryTemplate {
        try XCTUnwrap(SummaryTemplateCatalog.template(id: "interview_debrief", config: Config()))
    }

    func testHasTheSixSectionsInOrder() throws {
        let t = try template()
        XCTAssertEqual(SummaryTemplateCatalog.interviewDebriefID, "interview_debrief")
        XCTAssertEqual(t.name, "Interview debrief")
        XCTAssertEqual(t.headings, ["## Role and company as stated", "## Questions I was asked", "## What I asked them",
                                    "## What I promised to send or do", "## What to prepare for the next round",
                                    "## Next steps and dates as stated"])
    }

    func testSitsNextToInterviewInThePickerAndIsListedInTheStopSheet() {
        let ids = SummaryTemplateCatalog.bundledTemplates.map(\.id)
        XCTAssertEqual(ids.firstIndex(of: "interview_debrief"), (ids.firstIndex(of: "interview") ?? -10) + 1)
        XCTAssertTrue(StopSheetTemplate.choices(config: Config()).contains { $0.value == "interview_debrief" })
    }

    func testNeverInventsAndSaysNotStatedInEveryStyle() throws {
        let t = try template()
        for style in [Prompt.Style.classic, .factsFirst] {
            let p = Prompt.build(transcript: "TRANSCRIPT-BODY", noteOwner: "Marc", userSpeaker: "SPEAKER_00", style: style, template: t)
            for h in t.headings { XCTAssertTrue(p.contains(h + "\n"), "\(style): \(h)") }
            XCTAssertTrue(p.contains("never invent"))
            XCTAssertTrue(p.contains("not stated"))
            XCTAssertFalse(p.contains("{"), "unreplaced placeholder")
            // The candidate-assessment sections of the "interview" template do not leak in.
            XCTAssertFalse(p.contains("## Concerns"))
            XCTAssertFalse(p.contains("## Technical assessment"))
        }
    }

    /// Chosen by hand only: no participants line or transcript start ever makes `auto` pick it.
    func testTemplateAutoPickNeverReturnsIt() {
        let who = [
            "Other participants: Sam, recruiter at a client; interview for a CTO role",
            "I am the candidate; the interviewer is the hiring manager. entrevista, candidat",
            "Interview debrief", "interview_debrief", "my own interview", "",
        ]
        for w in who {
            XCTAssertNotEqual(TemplateAutoPick.pick(participants: w, transcript: "Thanks for joining this interview, tell me about yourself")?.id,
                              "interview_debrief", w)
        }
        XCTAssertEqual(TemplateAutoPick.pick(participants: "recruiter, candidate, interview", transcript: "")?.id, "interview")
        // `auto` in a config resolves to "interview" for an interview, still not the debrief.
        var c = Config(); c.summarise.template = "auto"
        XCTAssertEqual(SummaryTemplateCatalog.resolve(config: c, participants: "recruiter, interview for a role")?.id, "interview")
    }

    func testNamedBySidecarOrFolderItResolves() {
        var c = Config()
        c.summarise.folderTemplates = ["Jobs": "interview_debrief"]
        XCTAssertEqual(SummaryTemplateCatalog.resolve(config: c, folder: "Jobs")?.id, "interview_debrief")
        XCTAssertEqual(SummaryTemplateCatalog.resolve(config: Config(), sidecarID: "interview_debrief")?.id, "interview_debrief")
    }
}
