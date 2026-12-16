import SwiftUI
import DistavoCore

/// The day map window: stage 1 (the proposal), "cutting", stage 2 (the day). Words and numbers come from
/// `DayMapStop` (DistavoCore, tested); this file only lays them out. Every string from outside (names the owner
/// typed) is shown with `Text(verbatim:)` or in a field, never interpreted.
///
/// One picture carries both stages (design pass of 2026-12-09, after "it's not clear what each colour means"):
/// the recording as a bar, where a kind is never told by colour alone (a conversation is solid, working alone is
/// striped, silence is a thin line), a cut is a line through the bar, and every part has a badge under the bar
/// that its row repeats. One name per idea: "Conversation", "Working alone" (what was heard), "Day log" (the
/// recording the working-alone stretches are joined into).
struct DayMapView: View {
    @ObservedObject var model: DayMapModel

    var body: some View {
        Group {
            switch model.stage {
            case .proposal: DayMapProposalView(model: model)
            case .cutting:
                VStack(spacing: 12) {
                    ProgressView()
                    Text("Cutting the recording. Every second goes into one of the parts.")
                        .foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, minHeight: 200)
            case .day: DayMapDayView(model: model)
            case .closed:
                Text("Nothing to show.").foregroundStyle(.secondary).frame(maxWidth: .infinity, minHeight: 200)
            }
        }
        .frame(width: 640)
        .fixedSize(horizontal: false, vertical: true)
    }
}

// MARK: - The picture

private extension DayMap.Kind {
    var tint: Color {
        switch self {
        case .conversation: return .blue
        case .solo: return .orange
        case .silence: return Color(nsColor: .tertiaryLabelColor)
        }
    }
    /// What was heard, as the legend and the accessibility labels say it.
    var heard: String {
        switch self {
        case .conversation: return "Conversation"
        case .solo: return "Working alone"
        case .silence: return "Silence"
        }
    }
}

/// One kind of stretch, drawn the same way in the bar and in the legend.
private func drawStretch(_ kind: DayMap.Kind, in rect: CGRect, context: inout GraphicsContext) {
    switch kind {
    case .conversation:
        context.fill(Path(rect), with: .color(kind.tint))
    case .solo:
        context.fill(Path(rect), with: .color(kind.tint.opacity(0.85)))
        var stripes = context
        stripes.clip(to: Path(rect))
        var lines = Path()
        var x = rect.minX - rect.height
        while x < rect.maxX {
            lines.move(to: CGPoint(x: x, y: rect.maxY))
            lines.addLine(to: CGPoint(x: x + rect.height, y: rect.minY))
            x += 5
        }
        stripes.stroke(lines, with: .color(.primary.opacity(0.28)), lineWidth: 1)
    case .silence:
        let h = max(2, rect.height * 0.22)
        context.fill(Path(CGRect(x: rect.minX, y: rect.midY - h / 2, width: rect.width, height: h)), with: .color(kind.tint))
    }
}

/// The badge of a part: the number of a conversation, a person for the day log. Colour and content both say which.
private struct DayMapBadge: View {
    let kind: DayMap.Kind
    /// 1, 2, … for a conversation; ignored for the day log.
    let number: Int
    var size: CGFloat = 18

    var body: some View {
        ZStack {
            Circle().fill(kind.tint)
            if kind == .conversation {
                Text(verbatim: "\(number)").font(.system(size: size * 0.6, weight: .bold)).foregroundStyle(.white)
            } else {
                Image(systemName: "person.fill").font(.system(size: size * 0.5, weight: .bold)).foregroundStyle(.white)
            }
        }
        .frame(width: size, height: size)
        .accessibilityHidden(true)
    }
}

/// What the bar needs of a part.
private struct DayMapBarPart: Equatable {
    var kind: DayMap.Kind
    var start: Double
    var end: Double
    /// The conversation's number (0 for the day log).
    var number: Int
}

private func barParts(_ map: DayMap.Map) -> [DayMapBarPart] {
    var n = 0
    return map.parts.map { part in
        if part.kind == .conversation { n += 1 }
        return DayMapBarPart(kind: part.kind, start: part.start, end: part.end, number: part.kind == .conversation ? n : 0)
    }
}

/// The recording as one bar with the clock above it and the parts under it.
private struct DayMapBar: View {
    let map: DayMap.Map
    let takeStart: Date
    var barHeight: CGFloat = 28
    var showHours = true
    /// The part whose row the pointer is on.
    var highlighted: Int?

    var body: some View {
        let parts = barParts(map)
        let total = max(map.duration, 1)
        VStack(spacing: 3) {
            if showHours {
                GeometryReader { geo in
                    let ticks = DayMapStop.hourTicks(takeStart: takeStart, duration: map.duration)
                    ZStack(alignment: .topLeading) {
                        Text(verbatim: clock(0)).position(x: 16, y: 6)
                        Text(verbatim: clock(map.duration)).position(x: geo.size.width - 16, y: 6)
                        ForEach(Array(ticks.enumerated()), id: \.offset) { _, tick in
                            let x = geo.size.width * tick.offset / total
                            if x > 52, x < geo.size.width - 52 {   // never over the two ends
                                Text(verbatim: tick.label).foregroundStyle(.tertiary).position(x: x, y: 6)
                            }
                        }
                    }
                    .font(.caption2.monospacedDigit())
                    .foregroundStyle(.secondary)
                }
                .frame(height: 13)
                .accessibilityHidden(true)
            }
            Canvas { context, size in
                let bar = CGRect(x: 0, y: 4, width: size.width, height: size.height - 8)
                context.fill(Path(roundedRect: bar, cornerRadius: 5), with: .color(Color(nsColor: .separatorColor).opacity(0.5)))
                var inside = context
                inside.clip(to: Path(roundedRect: bar, cornerRadius: 5))
                for band in DayMapStop.bands(map: map) {
                    let x0 = size.width * band.start / total, x1 = size.width * band.end / total
                    drawStretch(band.kind, in: CGRect(x: x0, y: bar.minY, width: max(1, x1 - x0), height: bar.height), context: &inside)
                }
                for tick in DayMapStop.hourTicks(takeStart: takeStart, duration: map.duration) where showHours {
                    let x = size.width * tick.offset / total
                    context.fill(Path(CGRect(x: x - 0.5, y: 0, width: 1, height: 4)), with: .color(.secondary))
                }
                // A cut: a line through the bar, a little longer than it.
                for cut in map.cuts {
                    let x = size.width * cut / total
                    context.fill(Path(CGRect(x: x - 1, y: 0, width: 2, height: size.height)), with: .color(.primary))
                }
            }
            .frame(height: barHeight + 8)
            .accessibilityElement()
            .accessibilityLabel(Text(verbatim: "Timeline: " + DayMapStop.bands(map: map)
                .map { "\($0.kind.heard), \(clock($0.start)) to \(clock($0.end))" }.joined(separator: "; ")))
            // Under the bar: one bracket per part with its badge.
            GeometryReader { geo in
                ForEach(Array(parts.enumerated()), id: \.offset) { index, part in
                    let x0 = geo.size.width * part.start / total, x1 = geo.size.width * part.end / total
                    let strong = highlighted == index
                    ZStack {
                        Rectangle().fill(part.kind.tint.opacity(strong ? 1 : 0.55))
                            .frame(width: max(2, x1 - x0 - 4), height: strong ? 3 : 1.5)
                        DayMapBadge(kind: part.kind, number: part.number, size: 16)
                            .background(Circle().fill(Color(nsColor: .windowBackgroundColor)).padding(-2))
                    }
                    .position(x: (x0 + x1) / 2, y: 9)
                }
            }
            .frame(height: 18)
            .accessibilityHidden(true)
        }
    }

    private func clock(_ offset: Double) -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_GB_POSIX")
        f.dateFormat = "HH:mm"
        return f.string(from: takeStart.addingTimeInterval(offset))
    }
}

/// What each drawing in the bar means and what becomes of it.
private struct DayMapLegend: View {
    var body: some View {
        HStack(spacing: 16) {
            item(.conversation, "Conversation", "its own note")
            item(.solo, "Working alone", "joined into the day log")
            item(.silence, "Silence", "stays inside its part")
            Spacer(minLength: 0)
        }
        .font(.caption)
    }

    private func item(_ kind: DayMap.Kind, _ name: String, _ what: String) -> some View {
        HStack(spacing: 5) {
            Canvas { context, size in
                var c = context
                c.clip(to: Path(roundedRect: CGRect(origin: .zero, size: size), cornerRadius: 2))
                drawStretch(kind, in: CGRect(origin: .zero, size: size), context: &c)
            }
            .frame(width: 20, height: 11)
            .accessibilityHidden(true)
            (Text(name).fontWeight(.medium) + Text(verbatim: ": ") + Text(what)).foregroundStyle(.secondary)
        }
        .accessibilityElement(children: .combine)
    }
}

// MARK: - Stage 1

private struct DayMapProposalView: View {
    @ObservedObject var model: DayMapModel
    @State private var hovered: Int?

    var body: some View {
        if let map = model.map {
            let rows = DayMapStop.rows(map: map, takeStart: model.takeStart, timeZone: .current)
            let parts = barParts(map)
            let files = map.outputs.count
            VStack(alignment: .leading, spacing: 14) {
                VStack(alignment: .leading, spacing: 3) {
                    Text(verbatim: "Your recording, \(DayMapStop.length(map.duration))").font(.title3.weight(.semibold))
                    Text(verbatim: "Distavo heard \(DayMapStop.summary(map).lowercased()). Check the parts, then cut, or keep it as one.")
                        .font(.callout).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                VStack(alignment: .leading, spacing: 8) {
                    DayMapBar(map: map, takeStart: model.takeStart, highlighted: hovered)
                    DayMapLegend()
                }
                Divider()
                Grid(alignment: .leadingFirstTextBaseline, horizontalSpacing: 10, verticalSpacing: 9) {
                    ForEach(rows, id: \.index) { row in
                        GridRow {
                            DayMapBadge(kind: row.kind, number: row.index < parts.count ? parts[row.index].number : 0)
                                .alignmentGuide(.firstTextBaseline) { $0[VerticalAlignment.center] + 4 }
                            Text(verbatim: row.clock).monospacedDigit()
                            Text(verbatim: row.minutes).foregroundStyle(.secondary)
                            Menu(row.kindTitle) {
                                Button("Conversation") { model.relabel(row.index, as: .conversation) }
                                Button("Day log") { model.relabel(row.index, as: .solo) }
                            }
                            .fixedSize()
                            .help("A conversation gets its own note. Day log: your own work, joined with the other stretches into one recording.")
                            Text(verbatim: row.silenceNote ?? "").font(.caption).foregroundStyle(.secondary)
                                .frame(maxWidth: .infinity, alignment: .leading)
                            if row.index > 0 {
                                Button("Join with the one above") { model.mergeWithPrevious(row.index) }
                                    .buttonStyle(.link).font(.caption)
                            } else {
                                Color.clear.frame(width: 1, height: 1)
                            }
                        }
                        .onHover { inside in hovered = inside ? row.index : (hovered == row.index ? nil : hovered) }
                        .accessibilityElement(children: .contain)
                    }
                }
                HStack(alignment: .top, spacing: 6) {
                    Image(systemName: "checkmark.shield").foregroundStyle(.green)
                    Text("Nothing you said is deleted: every second goes into one of these parts. Only a long silence at the very end of a part is trimmed, as for any recording. Who was there is asked afterwards, in this window.")
                        .fixedSize(horizontal: false, vertical: true)
                }
                .font(.caption).foregroundStyle(.secondary)
                HStack {
                    Spacer()
                    Button("Save as One Recording") { model.saveAsOne() }
                        .keyboardShortcut(.cancelAction)
                    Button(files >= 2 ? "Cut into \(files) Recordings" : "Cut and Save") { model.cutAndSave() }
                        .keyboardShortcut(.defaultAction)
                        .disabled(!DayMapStop.canCut(map))
                }
            }
            .padding(20)
        }
    }
}

// MARK: - Stage 2

private struct DayMapDayView: View {
    @ObservedObject var model: DayMapModel

    var body: some View {
        // Conversations are numbered in the order of the day, as in the bar.
        let numbers = Dictionary(uniqueKeysWithValues: model.rows.filter { $0.kind == .conversation }
            .enumerated().map { ($1.base, $0 + 1) })
        VStack(alignment: .leading, spacing: 14) {
            VStack(alignment: .leading, spacing: 3) {
                Text("Your day").font(.title3.weight(.semibold))
                Text("Each recording gets its own note. Add who was there and that note is written again with the names; the earlier version is kept.")
                    .font(.callout).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if let map = model.map {   // the same picture as before the cut; not there for a day opened from the menu later
                DayMapBar(map: map, takeStart: model.takeStart, barHeight: 16, showHours: true)
            }
            Divider()
            VStack(alignment: .leading, spacing: 12) {
                ForEach(model.rows) { row in
                    DayMapDayRow(model: model, row: row, number: numbers[row.base] ?? 0)
                    if row.id != model.rows.last?.id { Divider() }
                }
            }
        }
        .padding(20)
    }
}

private struct DayMapDayRow: View {
    @ObservedObject var model: DayMapModel
    let row: DayMapRow
    let number: Int
    @State private var text = ""
    @FocusState private var focused: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .center, spacing: 10) {
                DayMapBadge(kind: row.kind, number: number)
                VStack(alignment: .leading, spacing: 1) {
                    Text(verbatim: "\(row.clock)  ·  \(row.minutes)").monospacedDigit()
                    Text(row.kindTitle).font(.caption).foregroundStyle(.secondary)
                }
                .frame(width: 170, alignment: .leading)
                if row.asksWhoWasThere {
                    TextField("Who was there? Anna, Pere", text: $text)
                        .textFieldStyle(.roundedBorder)
                        .frame(minWidth: 180)
                        .focused($focused)
                        .onSubmit { text = model.commitNames(base: row.base, text: text) }
                        .onChange(of: focused) { _, now in
                            if !now { text = model.commitNames(base: row.base, text: text) }
                        }
                        .onAppear { text = row.names }
                        .help("Names, separated by commas. The number of speakers and the spoken language cannot be changed here.")
                } else {
                    Text("Your own work: no names needed").font(.caption).foregroundStyle(.tertiary)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                status.frame(width: 118, alignment: .trailing)
                Button("Open Note") { model.openNote(row.base) }
                    .controlSize(.small)
                    .disabled(!row.noteExists)
                    .help(row.noteExists ? "Open the note" : "Available once the note is written")
            }
            if let bands = row.bands, !bands.lanes.isEmpty {
                VStack(alignment: .leading, spacing: 3) {
                    Text("Who spoke when (click to open the transcript)").font(.caption2).foregroundStyle(.tertiary)
                    DayMapSpeakerBand(bands: bands) { model.openTranscript(row.base, $0) }
                }
                .padding(.leading, 28)
            }
        }
    }

    private var status: some View {
        let (symbol, colour): (String, Color) = {
            switch row.status {
            case .waiting: return ("clock", .secondary)
            case .transcribing: return ("waveform", .accentColor)
            case .noteWritten: return ("checkmark.circle.fill", .green)
            case .failed: return ("exclamationmark.triangle.fill", .orange)
            }
        }()
        return HStack(spacing: 4) {
            Image(systemName: symbol).foregroundStyle(colour)
            Text(DayMapStop.statusLine(row.status)).foregroundStyle(.secondary)
        }
        .font(.caption)
    }
}
