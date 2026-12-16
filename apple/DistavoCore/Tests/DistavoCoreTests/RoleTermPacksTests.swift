import XCTest
@testable import DistavoCore

/// Role term packs (Vikunja #3950, 4 Nov comment): a participants line that names a role seeds the
/// spelling glossary with that field's terms. Synthetic participants only.
final class RoleTermPacksTests: XCTestCase {
    func testAccountantSeedsUKTaxTerms() {
        let hints = SpeakerHints(participants: "Sam (accountant for example-accounts.co.uk), Marc (me)")
        let terms = hints.roleTerms
        for t in ["VAT", "PAYE", "IR35", "FreeAgent", "Qdos"] {
            XCTAssertTrue(terms.contains(t), "missing \(t)")
        }
    }

    func testNoRoleNoTerms() {
        XCTAssertEqual(SpeakerHints(participants: "Edward (Cambridge University), Marc (me)").roleTerms, [])
        XCTAssertEqual(SpeakerHints().roleTerms, [])
    }

    func testRoleMatchesWholeWordsOnly() {
        // "accountancy" is not "accountant"; "discount" must not trigger anything.
        XCTAssertEqual(SpeakerHints(participants: "Pat from Accountancy Weekly").roleTerms, [])
        XCTAssertEqual(SpeakerHints(participants: "Discount Desk").roleTerms, [])
    }

    func testCapAndDedupeAcrossPacks() {
        let a = RoleTermPack(id: "a", triggers: ["alpha"], terms: (1...20).map { "Aterm\($0)" })
        let b = RoleTermPack(id: "b", triggers: ["alpha"], terms: ["aterm1", "Bterm"])
        let terms = RoleTermPacks.terms(forParticipants: "alpha", packs: [a, b])
        XCTAssertEqual(terms.count, RoleTermPacks.maxTerms)
        XCTAssertEqual(terms.filter { $0.lowercased() == "aterm1" }.count, 1)
    }

    func testMatchingIsCaseAndPunctuationTolerant() {
        XCTAssertFalse(SpeakerHints(participants: "Sam (ACCOUNTANT), Marc").roleTerms.isEmpty)
        XCTAssertFalse(SpeakerHints(participants: "Sam, bookkeeper; Marc").roleTerms.isEmpty)
    }

    func testBrandNamesThatAreCommonWordsAreNotSeeded() {
        let terms = SpeakerHints(participants: "Sam (accountant)").roleTerms.map { $0.lowercased() }
        for w in ["tide", "starling", "mettle"] { XCTAssertFalse(terms.contains(w)) }
    }

    /// Review gap from drive 0054: a role phrase in the parentheses was kept whole as a "name" and so reached
    /// the fuzzy rewrite, which could snap ordinary words toward it. Only the organisation survives (parenthesised term first, as before).
    func testRolePhraseInParenthesesIsNotAParticipantTerm() {
        let phrase = SpeakerHints(participants: "Sam (accountant for Example Accounts Ltd), Marc (me)")
        XCTAssertEqual(phrase.participantTerms, ["Example Accounts Ltd", "Sam", "Marc"])
        let bare = SpeakerHints(participants: "Sam (accountant), Pat (bookkeeper for Acme Books)")
        XCTAssertEqual(bare.participantTerms, ["Sam", "Acme Books", "Pat"])
        // A plain company in parentheses is still a term.
        XCTAssertEqual(SpeakerHints(participants: "Bong Cha (Lightning AI) - interviewer").participantTerms,
                       ["Lightning AI", "Bong Cha"])
    }

    /// Review of the role-phrase fix: "for" inside an organisation name is kept, case does not matter.
    func testForInsideOrganisationNameAndCase() {
        XCTAssertEqual(SpeakerHints(participants: "Bong Cha (Centre for Computational Biology)").participantTerms,
                       ["Centre for Computational Biology", "Bong Cha"])
        XCTAssertEqual(SpeakerHints(participants: "Sam (Accountant For Acme Ltd)").participantTerms, ["Acme Ltd", "Sam"])
        XCTAssertEqual(SpeakerHints(participants: "Sam (CFO), Pat (the accountant)").participantTerms, ["Sam", "Pat"])
    }

    /// h-chain review 2026-11-09: "(CEO of Acme)" opens with a role word, so the whole term was dropped and
    /// "Acme" (seeded on main) was lost. "of" and "at" after a role give the organisation, like "for".
    func testRoleOfOrAtOrganisationKeepsTheOrganisation() {
        XCTAssertEqual(SpeakerHints(participants: "Sam (CEO of Acme)").participantTerms, ["Acme", "Sam"])
        XCTAssertEqual(SpeakerHints(participants: "Pat (accountant at Example Ltd)").participantTerms, ["Example Ltd", "Pat"])
        XCTAssertEqual(SpeakerHints(participants: "Kim (Bank of England)").participantTerms, ["Bank of England", "Kim"])
    }

    // MARK: AI / HPC infrastructure pack (Vikunja #3950)

    func testHPCRoleSeedsInfrastructureTerms() {
        for line in ["Sam (HPC architect at Example Ltd), Marc (me)", "Pat (GPU cluster engineer)",
                     "Kim, data centre operations; Marc", "Lee (datacenter lead)", "Ana (AI infrastructure)",
                     "Joe from the AI factory team"] {
            let terms = SpeakerHints(participants: line).roleTerms
            for t in ["NVLink", "NCCL", "Slurm", "InfiniBand"] {
                XCTAssertTrue(terms.contains(t), "\(t) missing for \(line)")
            }
        }
    }

    func testInfrastructurePackIsProductAndTechnologyTermsOnly() {
        let pack = RoleTermPacks.all.first { $0.id == "ai_infra" }
        XCTAssertNotNil(pack)
        let terms = pack?.terms ?? []
        for t in ["GB300", "NVL72", "NVLink", "NCCL", "BlueField", "ConnectX", "Slurm", "InfiniBand"] {
            XCTAssertTrue(terms.contains(t), "missing \(t)")
        }
        XCTAssertLessThanOrEqual(terms.count, RoleTermPacks.maxTerms)
        // Common words that a summariser would bend toward (VAST, Bull) are not seeded.
        for w in ["vast", "bull"] { XCTAssertFalse(terms.map { $0.lowercased() }.contains(w)) }
    }

    func testInfrastructureTriggersAreWholeWordsAndPhrasesOnly() {
        XCTAssertEqual(SpeakerHints(participants: "Pat (GPUs)").roleTerms.isEmpty, false)
        // "data" or "centre" alone, "hpcc", "AI" alone and "infrastructure" alone select nothing.
        for line in ["Pat (data analyst)", "Sam (Centre for Biology)", "Kim (HPCC)", "Joe (AI researcher)",
                     "Lee (infrastructure)", "Ana (database admin)", "Bo (metadata)"] {
            XCTAssertEqual(SpeakerHints(participants: line).roleTerms, [], line)
        }
        // Phrase must be contiguous.
        XCTAssertEqual(SpeakerHints(participants: "Pat (data and centre)").roleTerms, [])
    }

    /// Two packs share the 12-term cap in turn; one pack alone is unchanged.
    func testTwoPacksShareTheCapFairly() {
        let both = SpeakerHints(participants: "Sam (accountant), Pat (HPC architect)").roleTerms
        XCTAssertEqual(both.count, RoleTermPacks.maxTerms)
        let finance = Set(RoleTermPacks.all.first { $0.id == "uk_tax" }!.terms)
        let infra = Set(RoleTermPacks.all.first { $0.id == "ai_infra" }!.terms)
        XCTAssertEqual(both.filter { finance.contains($0) }.count, 6)
        XCTAssertEqual(both.filter { infra.contains($0) }.count, 6)
        XCTAssertEqual(both.first, "HMRC")
        // A short pack leaves its share to the other.
        let small = RoleTermPack(id: "s", triggers: ["alpha"], terms: ["S1", "S2"])
        let big = RoleTermPack(id: "b", triggers: ["alpha"], terms: (1...20).map { "B\($0)" })
        let mixed = RoleTermPacks.terms(forParticipants: "alpha", packs: [small, big])
        XCTAssertEqual(mixed.count, RoleTermPacks.maxTerms)
        XCTAssertEqual(mixed.filter { $0.hasPrefix("S") }.count, 2)
    }

    func testSinglePackResultIsItsOwnTermsInOrder() {
        let terms = SpeakerHints(participants: "Sam (accountant)").roleTerms
        let pack = RoleTermPacks.all.first { $0.id == "uk_tax" }!
        XCTAssertEqual(terms, Array(pack.terms.prefix(RoleTermPacks.maxTerms)))
    }

    func testInfrastructurePackRespectsLanguageGate() {
        let hints = SpeakerHints(participants: "Sam (HPC architect)")
        XCTAssertFalse(hints.roleTerms(configuredLanguage: "auto", override: nil).isEmpty)
        XCTAssertFalse(hints.roleTerms(configuredLanguage: "en", override: nil).isEmpty)
        XCTAssertTrue(hints.roleTerms(configuredLanguage: "ca", override: nil).isEmpty)
        XCTAssertTrue(hints.roleTerms(configuredLanguage: "es", override: nil).isEmpty)
    }

    func testInfrastructureTermsFitTheTranscriberPrompt() {
        let terms = SpeakerHints(participants: "Sam (HPC)").roleTerms
        XCTAssertLessThanOrEqual(terms.count, RoleTermPacks.maxTerms)
        let prompt = Vocabulary.transcriberPrompt(terms)
        XCTAssertFalse(prompt.isEmpty)
        for t in terms { XCTAssertTrue(prompt.contains(t), "\(t) was cut from the prompt") }
    }
}
