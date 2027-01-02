import Foundation

/// Who is who, read from the greetings. "Good morning, Daniel" is said TO Daniel, yet gemma4:12b took the speaker for Daniel
/// in 2 of 6 notes and gave that person's tasks to the other (2 Jan 2027). Text is enough to settle it, so the prompt says it.
/// Two speakers: the one greeted is the other one. More: only who it is not. Speakers that contradict each other, or
/// a speaker who greets two names, say nothing. Part of `summarise.name_check`. Pure.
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
        "a", "tothom", "todos", "todas", "equip", "equipo", "tous", "monsieur", "madame", "zusammen", "alle", "herr", "frau",
        "allemaal", "iedereen", "meneer", "mevrouw", "tutti", "signora", "signor", "pessoal", "yes", "so", "thanks", "and", "how",
    ]
    private static let greeting = try! NSRegularExpression(
        pattern: #"(?:^|[.!?¡¿]\s*)(?:(?:and|i|y|et|und|en|e) )?(?i:"# + words.sorted { $0.count > $1.count }.joined(separator: "|")
            + #")[,]? (\p{Lu}[\p{L}'’-]+)(?=[,.!?;]|$)"#)

    /// Speaker label -> the one name it greets, in the order of the transcript.
    static func greeted(in transcript: String) -> (speakers: [String], names: [(speaker: String, name: String)]) {
        var speakers: [String] = [], found: [String: [String]] = [:], current: String?
        for raw in transcript.components(separatedBy: "\n") {
            let line = raw.trimmingCharacters(in: .whitespaces)
            if line.hasPrefix("[SPEAKER_"), line.hasSuffix("]") {
                let label = String(line.dropFirst().dropLast())
                if !speakers.contains(label) { speakers.append(label) }
                current = label
                continue
            }
            guard let speaker = current else { continue }
            for m in greeting.matches(in: line, range: NSRange(line.startIndex..., in: line)) {
                guard let r = Range(m.range(at: 1), in: line), !notNames.contains(line[r].lowercased()) else { continue }
                let name = String(line[r])
                if !(found[speaker] ?? []).contains(name) { found[speaker, default: []].append(name) }
            }
        }
        // A turn with both sides of the greeting in it ("Good morning, Daniel. Morning, Nora.") proves nothing.
        return (speakers, speakers.compactMap { s in found[s].flatMap { $0.count == 1 ? (s, $0[0]) : nil } })
    }

    static func promptBlock(_ transcript: String, owner: String = "") -> String {
        let (speakers, names) = greeted(in: transcript)
        guard speakers.count > 1, !names.isEmpty, Set(names.map(\.name)).count == names.count || speakers.count > 2 else { return "" }
        var lines = names.map { speaker, name -> String in
            let said = "\(speaker) greets \(name), so \(speaker) is not \(name)"
            guard speakers.count == 2, let other = speakers.first(where: { $0 != speaker }) else { return "- \(said)." }
            return "- \(said): \(name) is \(other)."
        }
        // One of two people is known, so the owner can only be the other. Not when the name may be a misheard owner's
        // ("Mark" for "Marc"): then the same first letter is enough to keep quiet.
        if speakers.count == 2, names.count == 1, OwnerName.isPersonName(owner), let mine = initial(owner), let theirs = initial(names[0].name), mine != theirs {
            lines.append("- \(owner), the note owner, can only be \(names[0].speaker).")
        }
        return "\nWho is who, from the greetings in the transcript (a greeting names the person spoken to, never the speaker):\n"
            + lines.joined(separator: "\n") + "\n\n"
    }

    private static func initial(_ name: String) -> Character? {
        name.trimmingCharacters(in: .whitespaces).folding(options: [.diacriticInsensitive, .caseInsensitive], locale: nil).first
    }
}
