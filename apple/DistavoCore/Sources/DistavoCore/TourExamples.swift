import Foundation

// Tour examples (spec: docs/app-tour.md, "What a step teaches"). The content of the small illustrations the tour window
// draws beside a step whose subject is not a Settings control. INVENTED data only: three people who do not exist, short
// lines, a day that never happened; never anything read from the user's notes. Everything that can drift is computed from
// the app's own helpers, so an example cannot disagree with the real window:
//  * colours come from `SpeakerColours.indexes` (the transcript window's helper) and the app draws them with
//    `SpeakerColour`;
//  * the right-click menu is what `SpeakerNaming.plan` offers for that label, with the titles the transcript window uses
//    (`SpeakerNaming.Item.menuTitle`).
// Every example carries the word "Example" so nobody reads it as their own meeting.

public enum TourExamples {

    public struct SpeakerLine: Equatable, Sendable {
        public let time: String
        public let speaker: String
        public let text: String
        /// Palette index (`SpeakerBands.palette`) from `SpeakerColours.indexes`.
        public let colourIndex: Int
    }

    public struct Callout: Equatable, Sendable {
        /// The speaker the arrow points at.
        public let label: String
        /// What a right-click on that name offers, top to bottom.
        public let menu: [String]
    }

    public struct SpeakerNamingExample: Equatable, Sendable {
        public let badge: String
        /// The note owner of the example, so "This Is Me" is offered.
        public let noteOwner: String
        public let lines: [SpeakerLine]
        public let callout: Callout
        /// What a right-click on a speaker who already has a name offers.
        public let namedMenu: [String]
    }

    public struct DayBoardExample: Equatable, Sendable {
        public struct Session: Equatable, Sendable { public let start: String, title: String, people: String }
        public let badge: String
        public let sessions: [Session]
        public let tasks: [String]
        public let objectives: [String]
    }

    public static let speakerNaming: SpeakerNamingExample = {
        let owner = "Anna"
        let raw: [(String, String, String)] = [
            ("00:12", "Anna", "Shall we start?"),
            ("00:19", "Joan", "I have the new figures."),
            ("00:31", "SPEAKER_02", "One thing first, please."),
        ]
        let colours = SpeakerColours.indexes(labels: raw.map(\.1))
        let lines = raw.map { SpeakerLine(time: $0.0, speaker: $0.1, text: $0.2, colourIndex: colours[$0.1] ?? SpeakerBands.othersColourIndex) }
        func menu(_ label: String) -> [String] {
            SpeakerNaming.plan(label: label, noteOwner: owner, voiceProfilesOn: false).items.map(\.menuTitle)
        }
        return SpeakerNamingExample(badge: "Example", noteOwner: owner, lines: lines,
                                    callout: Callout(label: "SPEAKER_02", menu: menu("SPEAKER_02")),
                                    namedMenu: menu("Joan"))
    }()

    public static let dayBoard = DayBoardExample(
        badge: "Example",
        sessions: [
            .init(start: "09:30", title: "Weekly planning", people: "Anna, Joan"),
            .init(start: "11:00", title: "Supplier call", people: "Anna, Maria"),
            .init(start: "14:15", title: "Design review", people: "Anna, Joan, Maria"),
        ],
        tasks: ["Send the revised figures", "Book the room for Friday"],
        objectives: ["Finish the budget draft", "Reply to Maria"])
}
