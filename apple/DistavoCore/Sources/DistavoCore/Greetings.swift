import Foundation

/// Who is who, read from the greetings. "Good morning, Daniel" is said TO Daniel, yet gemma4:12b took the speaker for Daniel
/// in most notes of one meeting and gave each person the other's tasks (2 Jan 2027, docs/who-is-who.md). The prompt says it instead.
/// A false identity is worse than none, so anything in doubt says nothing: a transcript with names or unknown voices among
/// its labels, a speaker who greets two people, two who greet the same one, and "X is the other one" only from a greeting that opens
/// the meeting. Part of `summarise.name_check`. Pure.
enum Greetings {
    private static let words = [
        "good morning", "good afternoon", "good evening", "morning", "hello", "hi", "hey", "welcome",
        "bon dia", "bona tarda", "hola", "buenos días", "buenos dias", "buenas tardes", "buenas",
        "bonjour", "bonsoir", "salut", "guten morgen", "guten tag", "guten abend", "hallo", "morgen",
        "goedemorgen", "goedemiddag", "goedenavond", "goedendag", "hoi", "dag",
        "buongiorno", "buonasera", "ciao", "bom dia", "boa tarde", "boa noite", "olá", "ola",
    ]
    /// Capitalised words that follow a greeting and are nobody's name.
    private static let notNames: Set<String> = [
        "everyone", "everybody", "all", "team", "there", "again", "both", "sir", "madam", "doctor", "mr", "mrs", "ms", "dr",
        "folks", "guys", "ladies", "gentlemen", "professor", "boss", "chef", "mate", "mum", "mom", "dad", "siri", "alexa", "google",
        "a", "tothom", "todos", "todas", "equip", "equipo", "amics", "amigos", "companys", "gente", "señor", "señora", "senyor", "senyora",
        "profesor", "profesora", "doctora", "mamá", "papá",
        "tous", "toutes", "monsieur", "madame", "docteur", "professeur", "maître", "maman", "papa",
        "zusammen", "alle", "herr", "frau", "leute", "kollegen", "kolleginnen", "freunde", "doktor", "mama",
        "allemaal", "iedereen", "meneer", "mevrouw", "mensen", "jongens", "dokter",
        "tutti", "signora", "signor", "signore", "dottore", "dottoressa", "ragazzi", "professore",
        "pessoal", "senhor", "senhora", "doutor", "doutora", "yes", "so", "thanks", "and", "how",
        "colleague", "colleagues", "kollege", "kollegin", "collega", "collègue", "compañero", "compañera", "company", "companya",
        // "Morgen Abend", "Morgen, Dienstag": tomorrow, not good morning.
        "früh", "vormittag", "mittag", "nachmittag", "abend", "ochtend", "middag", "avond",
        "montag", "dienstag", "mittwoch", "donnerstag", "freitag", "samstag", "sonntag",
        "maandag", "dinsdag", "woensdag", "donderdag", "vrijdag", "zaterdag", "zondag",
    ]
    /// "Guten Tag, Müller, von der Firma Weber.", "Hi, Tom, from Acme.": the speaker says who they are.
    private static let ownCompany = #"(?i:(?:from|of|von|vom|van|de|del|della|dello|dell['’]|di|da|do(?! (?:you|we|they|i)\b)|d['’]|chez|speaking|am apparat|al (?:aparato|aparell)|à l['’]appareil)\b|(?:here|hier|aquí|ici)\s*(?:[.,!]|$))"#
    private static let anyWord = "(?i:" + words.sorted { $0.count > $1.count }.joined(separator: "|") + ")"
    /// The name must end the greeting. A capitalised word or another greeting after the comma may be a second person
    /// ("Hi Ana, Tom.") or the speaker's own introduction ("Guten Tag, Müller, Firma Weber."); English "I" is neither.
    private static let greeting = try! NSRegularExpression(
        pattern: #"(?:^|[.!?¡¿]\s*)(?:(?:and|i|y|et|und|en|e) )?"# + anyWord
            + #"[,]? (\p{Lu}[\p{L}'’-]+)(?=[!?;]|$|\.(?!\s*(?i:from|von|vom|van|de|del|della|chez)\b)|,(?!\s*(?:(?!I\b)\p{Lu}|"#
            + anyWord + #"\b|"# + ownCompany + #")))"#)
    /// Familiar names whose first letter is not the formal one's: "Hi Bob" may greet the owner Robert.
    private static let formalInitial: [String: String] = [
        "bob": "r", "bobby": "r", "bill": "w", "billy": "w", "dick": "r", "ted": "et", "teddy": "et", "ned": "e", "peggy": "m", "polly": "m",
        "liz": "e", "lizzie": "e", "beth": "e", "betty": "e", "lisa": "e", "bess": "e", "tony": "a", "toni": "a", "tonio": "a", "nacho": "i",
        "pepe": "j", "pep": "j", "pepa": "j", "paco": "f", "pancho": "f", "kiko": "f", "quico": "f", "curro": "f", "xisco": "f", "cesc": "f",
        "nando": "f", "chema": "j", "lola": "d", "charo": "r", "quim": "j", "ximo": "j", "xavi": "j", "xavier": "j", "javi": "x", "sasha": "a",
        "sandro": "a", "sandra": "a", "hans": "j", "sepp": "j", "beppe": "g", "pino": "g", "gino": "l", "zé": "j", "zeca": "j", "chico": "f",
        "tina": "cm", "kate": "c", "katie": "c", "kathy": "c", "nelly": "eh", "nell": "eh", "alex": "sx", "rick": "er", "harry": "h", "jack": "j",
    ]

    struct Found {
        var speakers: [String] = []
        /// `opens`: said in the first turn of one of the first two speakers, where a greeting is for somebody in the call.
        var names: [(speaker: String, name: String, opens: Bool)] = []
    }

    /// The labels, and for every speaker who greets exactly one name that name, in the order of the transcript.
    static func greeted(in transcript: String) -> Found {
        var out = Found(), found: [String: [(name: String, opens: Bool)]] = [:], current: String?, turn = 0
        for raw in transcript.components(separatedBy: "\n") {
            let line = raw.trimmingCharacters(in: .whitespaces)
            if line.count > 2, line.count <= 80, line.hasPrefix("["), line.hasSuffix("]"), !line.dropFirst().dropLast().contains(where: { "[]".contains($0) }) {
                let label = String(line.dropFirst().dropLast())
                if !out.speakers.contains(label) { out.speakers.append(label) }
                if label != current { turn += 1 }
                current = label
                continue
            }
            guard let speaker = current else { continue }
            for m in greeting.matches(in: line, range: NSRange(line.startIndex..., in: line)) {
                guard let r = Range(m.range(at: 1), in: line), !notNames.contains(line[r].lowercased()) else { continue }
                let name = String(line[r])
                if !(found[speaker] ?? []).contains(where: { $0.name == name }) { found[speaker, default: []].append((name, turn <= 2)) }
            }
        }
        out.names = out.speakers.compactMap { s in found[s].flatMap { $0.count == 1 ? (s, $0[0].name, $0[0].opens) : nil } }
        return out
    }

    /// `ownerSpeaker`: the owner's label when the app knows it; then nothing is said about the owner here.
    static func promptBlock(_ transcript: String, owner: String = "", ownerSpeaker: String = "") -> String {
        let found = greeted(in: transcript), speakers = found.speakers, pair = speakers.count == 2
        guard speakers.count > 1, speakers.allSatisfy({ $0.range(of: #"^SPEAKER_\d+$"#, options: .regularExpression) != nil }),
              Set(found.names.map(\.name)).count == found.names.count else { return "" }
        let known = speakers.contains(ownerSpeaker)
        let names = found.names.filter { greet in
            guard pair else { return true }
            // The known owner greeted under another name adds nothing; the known owner greeting themselves is a wrong label.
            return greet.opens && !(known && (greet.speaker != ownerSpeaker || mayBe(greet.name, owner)))
        }
        guard !names.isEmpty else { return "" }
        var lines = names.map { greet -> String in
            let said = "\(greet.speaker) greets \(greet.name), so \(greet.speaker) is not \(greet.name)"
            guard pair, let other = speakers.first(where: { $0 != greet.speaker }) else { return "- \(said)." }
            return "- \(said): \(greet.name) is \(other)."
        }
        // One of two people is known, so the owner, if in the call, is the other. Not when the name may be the owner's own.
        if pair, !known, names.count == 1, OwnerName.isPersonName(owner), !mayBe(names[0].name, owner) {
            lines.append("- If \(owner), the note owner, is one of the two, that is \(names[0].speaker).")
        }
        return "\nWho is who, from the greetings in the transcript (a greeting names the person spoken to, never the speaker):\n"
            + lines.joined(separator: "\n") + "\n\n"
    }

    /// Label to name, only where the greetings settle both: two speakers who open the meeting by greeting each other.
    /// The known owner goes by the owner's own name, and nothing is said when the greeting was for somebody else.
    static func bothNames(in transcript: String, owner: String = "", ownerSpeaker: String = "") -> [String: String] {
        let found = greeted(in: transcript)
        guard found.speakers.count == 2, found.names.count == 2, found.names.allSatisfy(\.opens), found.names[0].name != found.names[1].name,
              found.speakers.allSatisfy({ $0.range(of: #"^SPEAKER_\d+$"#, options: .regularExpression) != nil }) else { return [:] }
        var names = [found.names[0].speaker: found.names[1].name, found.names[1].speaker: found.names[0].name]
        if let heard = names[ownerSpeaker], OwnerName.isPersonName(owner) {
            guard mayBe(heard, owner) else { return [:] }
            names[ownerSpeaker] = owner.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        return names
    }

    /// The finished note with those names instead of the labels: the downloaded model left "SPEAKER_00" in its French and Catalan
    /// notes. The Speakers section keeps the label beside the name, as in the transcript. A note that says otherwise stays as it is.
    static func naming(_ note: String, _ names: [String: String]) -> String {
        guard !names.isEmpty else { return note }
        func label(_ l: String) -> String { l.replacingOccurrences(of: "_", with: #"\\?_"#) + #"(?!\d)"# }
        func name(_ n: String) -> String { #"(?<!\p{L})"# + NSRegularExpression.escapedPattern(for: n) + #"(?!\p{L})"# }
        func has(_ text: String, _ pattern: String) -> Bool { text.range(of: pattern, options: .regularExpression) != nil }
        for (l, n) in names {
            for (other, otherName) in names where other != l {
                if has(note, name(otherName) + #"\*{0,2} ?[(\[]"# + label(l)) || has(note, label(l) + #"\*{0,2}(?: ?[(\[]|: ?\*{0,2} ?)"# + name(otherName)) { return note }
            }
            if n.contains("SPEAKER_") { return note }
        }
        var inSpeakers = false
        return note.components(separatedBy: "\n").map { line in
            if line.hasPrefix("#") {
                inSpeakers = line.trimmingCharacters(in: CharacterSet(charactersIn: " \t*:#_")).lowercased() == "speakers"
            }
            var out = line
            for (l, n) in names.sorted(by: { $0.key < $1.key }) {
                if inSpeakers, has(out, name(n)) { continue }
                let plain = NSRegularExpression.escapedTemplate(for: n)
                let steps = inSpeakers ? [(label(l), "\(plain) (\(l))")]
                    : [(name(n) + #" ?[(\[]"# + label(l) + #"[)\]]"#, plain), (label(l) + #" ?[(\[]"# + name(n) + #"[)\]]"#, plain), (label(l), plain)]
                for (pattern, with) in steps { out = out.replacingOccurrences(of: pattern, with: with, options: .regularExpression) }
            }
            return out
        }.joined(separator: "\n")
    }

    /// Could `name` be the owner, misheard ("Mark" for "Marc"), by another of their names, or by a familiar one ("Bob")?
    static func mayBe(_ name: String, _ owner: String) -> Bool {
        func fold(_ s: String) -> String { s.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: nil).lowercased() }
        /// Letters that sound alike at the start of a name: Carl and Karl, Geoff and Jeff, Philip and Filip, Yvan and Ivan.
        func sounds(_ name: String, _ more: String) -> Set<Character> {
            func one(_ word: String) -> Set<Character> {
                guard let c = word.first else { return [] }
                let next = word.dropFirst().first
                switch c {
                case "c": return next.map { "eiy".contains($0) } == true ? ["s"] : ["k"]
                case "q": return ["k"]
                case "g": return ["j"]
                case "z": return ["s"]
                case "v", "w": return ["b"]
                case "p": return next == "h" ? ["f"] : ["p"]
                case "y": return ["i", "j"]
                case "h": return next.map { one(String($0)).union(["h"]) } ?? ["h"]   // Hélène, Elena
                default: return [c]
                }
            }
            return more.reduce(into: one(fold(name))) { $0.formUnion(one(String($1))) }
        }
        let said = name.lowercased()
        let initials = sounds(name, formalInitial[said] ?? formalInitial[fold(name)] ?? "")
        return owner.split(separator: " ").contains { word in
            !sounds(String(word), formalInitial[word.lowercased()] ?? "").isDisjoint(with: initials)
        }
    }
}
