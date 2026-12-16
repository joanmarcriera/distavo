// RecordingNotice.swift — the line the owner can paste into the call chat when a recording starts.
// Spec: docs/live-assist.md. Pure: the app decides when to offer it and does the clipboard and the
// notification (a later lane); nothing is ever sent anywhere by Distavo.
//
// Config (the `recording` section, `RecordingOptions`): `notice_enabled` (off for a config predating the key
// and for fresh installs) and `notice_text` (the owner's own wording; empty or blank = the built-in text).
// `RecordingNotice.text(config:language:)` is nil when the notice is off.
//
// Built-in texts exist in English, Catalan and Spanish; `language` is a code such as "ca", "ES_es" or "ca-ES"
// (case and region ignored); nil, empty or any other language gets English. The Catalan and Spanish texts speak
// to the group (a call usually has several people): "Digueu-m'ho", "Avisadme". The owner's own text is
// trimmed and capped at `maxCharacters` (500, the last character "…" when cut) so it still fits a chat message.

import Foundation

public enum RecordingNotice {
    public static let maxCharacters = 500

    public static func text(config: Config, language: String?) -> String? {
        guard config.recording.noticeEnabled else { return nil }
        let own = config.recording.noticeText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !own.isEmpty else { return defaultText(language: language) }
        return own.count <= maxCharacters ? own : String(own.prefix(maxCharacters - 1)) + "…"
    }

    public static func defaultText(language: String?) -> String {
        switch normalised(language) {
        case "ca":
            return "Estic gravant aquesta trucada per a les meves notes. La gravació es queda al meu ordinador. Digueu-m'ho si preferiu que no ho faci."
        case "es":
            return "Estoy grabando esta llamada para mis propias notas. La grabación se queda en mi ordenador. Avisadme si preferís que no lo haga."
        default:
            return "I'm recording this call for my own notes. The recording stays on my computer. Tell me if you'd rather I didn't."
        }
    }

    /// "ca", "es" or "en".
    static func normalised(_ language: String?) -> String {
        let base = (language ?? "").trimmingCharacters(in: .whitespaces).lowercased()
            .split(whereSeparator: { $0 == "-" || $0 == "_" }).first.map(String.init) ?? ""
        return base == "ca" || base == "es" ? base : "en"
    }
}
