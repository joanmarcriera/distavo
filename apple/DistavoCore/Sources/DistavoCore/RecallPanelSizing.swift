// RecallPanelSizing.swift — how tall the recall panel of the late "who was there?" form may be (Vikunja #4021).
//
// Pure. The form's own rows and the Save/Skip row must always fit on screen, so the panel gets only what is left
// of the screen's visible height after the form and the alert's own chrome (icon, message, informative text,
// buttons, margins); under `minimum` it is not shown at all.
import Foundation

public enum RecallPanelSizing {
    public static let preferred: Double = 180
    public static let minimum: Double = 80
    /// NSAlert's own title text, informative text, button row and margins around the accessory view, estimated.
    public static let chrome: Double = 250

    /// nil = do not show the panel.
    public static func height(visibleHeight: Double, formHeight: Double) -> Double? {
        guard visibleHeight.isFinite, formHeight.isFinite, visibleHeight > 0, formHeight >= 0 else { return nil }
        let room = visibleHeight - formHeight - chrome
        guard room >= minimum else { return nil }
        return min(preferred, room.rounded(.down))
    }
}
