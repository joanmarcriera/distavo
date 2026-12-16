// CueCardFolder.swift — "Open Cue Cards Folder" in the live-assist panel and in Settings. Spec: docs/live-assist.md.
//
// `prepare` creates the cards folder when it is missing and, when it holds no visible file, writes ONE example
// card whose name starts with `_`, so `CueCardLibrary` ignores it (`CueCards.swift`); the owner copies it to a
// name without the `_` to make a real card. A folder that already holds anything is never written to.

import Foundation

public enum CueCardFolder {
    public static let exampleFileName = "_example card.md"

    public static let exampleText = """
    ---
    title: Price for 50 seats
    triggers: price, pricing, how much, discount
    ---
    This file is an example and is never shown: its name starts with "_".

    One card = one .md file in this folder. To make your own, copy this file to a name that does not start
    with "_" (for example "pricing.md") and change it:

    - title: the line shown in bold on the card.
    - triggers: words or phrases, separated by commas. When the OTHER side of the call says one of them, the
      card comes up in the Live Assist panel. Whole words only: "price" does not fire on "prices", so list
      every form you want. Case and accents do not matter. Triggers shorter than 3 letters are ignored.
    - Everything after the second "---" line is the card text, shown as plain text (at most 1,500
      characters).

    A card that came up is not shown again for 5 minutes. The cards are read when a recording starts, so a
    change shows from the next recording. Live text, and so cue cards, work for English meetings only for now.
    """

    /// Creates `folder` if needed; writes the example when the folder holds no visible file. True = written.
    @discardableResult
    public static func prepare(_ folder: URL, fileManager: FileManager = .default) throws -> Bool {
        try fileManager.createDirectory(at: folder, withIntermediateDirectories: true)
        let visible = try fileManager.contentsOfDirectory(atPath: folder.path).filter { !$0.hasPrefix(".") }
        guard visible.isEmpty else { return false }
        try exampleText.write(to: folder.appendingPathComponent(exampleFileName), atomically: true, encoding: .utf8)
        return true
    }
}
