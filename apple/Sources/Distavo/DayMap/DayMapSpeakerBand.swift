import SwiftUI
import DistavoCore

/// Who spoke when in one conversation of the day (`SpeakerBands`, design amendment B): one lane per speaker,
/// a bar where that speaker talks, the share of talk beside it. Drawn only once the timed transcript exists,
/// so nothing here is a guess. The colour is never the only sign: every lane carries its label and share.
struct DayMapSpeakerBand: View {
    let bands: SpeakerBands.Bands
    /// Seconds from the start of the recording that was clicked.
    var onSeek: ((Double) -> Void)?

    private static let laneHeight: CGFloat = 9

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            ForEach(Array(bands.lanes.enumerated()), id: \.offset) { _, lane in
                HStack(spacing: 6) {
                    Text(verbatim: lane.label)
                        .font(.caption2).lineLimit(1).truncationMode(.tail)
                        .frame(width: 110, alignment: .leading)
                    GeometryReader { geo in
                        Canvas { context, size in
                            context.fill(Path(CGRect(origin: .zero, size: size)), with: .color(.secondary.opacity(0.12)))
                            guard bands.duration > 0 else { return }
                            let colour = Self.colour(lane.colourIndex)
                            for bar in lane.bars {
                                let x = CGFloat(bar.lowerBound / bands.duration) * size.width
                                let w = max(1, CGFloat((bar.upperBound - bar.lowerBound) / bands.duration) * size.width)
                                context.fill(Path(CGRect(x: x, y: 0, width: w, height: size.height)), with: .color(colour))
                            }
                        }
                        .contentShape(Rectangle())
                        .onTapGesture { point in
                            guard geo.size.width > 0 else { return }
                            onSeek?(Double(point.x / geo.size.width) * bands.duration)
                        }
                    }
                    .frame(height: Self.laneHeight)
                    Text(verbatim: "\(Int((lane.share * 100).rounded()))%")
                        .font(.caption2).monospacedDigit().foregroundStyle(.secondary)
                        .frame(width: 34, alignment: .trailing)
                }
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(Text(verbatim: "\(lane.label), \(Int((lane.share * 100).rounded())) percent of the talk"))
            }
        }
    }

    /// "#RRGGBB" of the palette as a colour; anything unreadable is grey.
    static func colour(_ index: Int) -> Color {
        let hex = SpeakerBands.colour(at: index).hex.trimmingCharacters(in: CharacterSet(charactersIn: "#"))
        guard hex.count == 6, let value = UInt32(hex, radix: 16) else { return .gray }
        return Color(red: Double((value >> 16) & 0xFF) / 255, green: Double((value >> 8) & 0xFF) / 255,
                     blue: Double(value & 0xFF) / 255)
    }
}
