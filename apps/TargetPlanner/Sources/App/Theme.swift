import SwiftUI

/// The app's look in one place (aesthetics audit A1, A2, B2). The app is dark only, so each colour is one value.
///
/// **One meaning per colour.** Use these names, never a literal `.orange` or `.teal`:
/// - `accent`: things you can tap, and nothing else.
/// - `good`, `marginal`, `poor`: verdicts, scores and factor bars; `good` also marks a goal that was reached.
/// - `warning`: something that needs action (rain, a season about to end, a setup problem, an error).
/// - `hydrogen`, `oxygen`, `sulfur`: emission lines wherever they appear, matching the map's "Red, teal, yellow".
/// - States that are not warnings (mosaic, in progress, shortlist, your own results) get no colour of their own:
///   an icon or a `StateChip` in the secondary colour.
nonisolated enum Theme {
    // MARK: Colours

    /// Amber. Also the asset catalog's AccentColor, so system controls match.
    static let accent = Color(red: 1.0, green: 0.84, blue: 0.47)
    /// Text and symbols on a filled accent button: near black, since white on the amber is hard to read.
    static let onAccent = Color(white: 0.1)
    static let good = Color.green
    static let marginal = Color.yellow
    static let poor = Color.red
    static let warning = Color.orange
    static let hydrogen = Color(red: 1.0, green: 0.36, blue: 0.32)
    static let oxygen = Color(red: 0.25, green: 0.78, blue: 0.86)
    static let sulfur = Color(red: 0.93, green: 0.80, blue: 0.30)

    /// Plan blocks and their altitude lines: numbered neutral tints, lightest first. They carry no meaning beyond
    /// "this block"; the number on the block says which entry it is.
    static let planTints: [Color] = [Color(white: 0.95), Color(white: 0.78), Color(white: 0.63), Color(white: 0.50)]
    static func planTint(_ index: Int) -> Color { planTints[((index % planTints.count) + planTints.count) % planTints.count] }

    /// Behind sheets shown over the sky map, so text keeps its contrast over bright nebula (audit C4).
    static let mapSheet = Color(red: 0.07, green: 0.07, blue: 0.09).opacity(0.92)

    // MARK: Shape and spacing (audit B2)

    /// The spacing scale: 4, 8, 12, 16, 24.
    enum Space {
        static let tight: CGFloat = 4
        static let small: CGFloat = 8
        static let medium: CGFloat = 12
        static let large: CGFloat = 16
        static let section: CGFloat = 24
    }

    /// Two corner radii: small things inside a row (chips, bars, swatches) and cards or panels.
    enum Corner {
        static let chip: CGFloat = 6
        static let card: CGFloat = 14
    }

    /// Two chart heights: a strip inside a list row, and a chart that is the subject of its section.
    enum Chart {
        static let strip: CGFloat = 130
        static let full: CGFloat = 210
    }
}

/// The five text roles (audit B2). Screen titles are the system's navigation titles; the other four are here,
/// plus the axis size kept for charts.
extension Font {
    /// A row's name: the first thing to read.
    static let rowTitle = Font.headline
    /// A number or a short fact. At least footnote size, fixed-width digits so columns line up.
    static let value = Font.subheadline.monospacedDigit()
    /// What a value is.
    static let label = Font.footnote
    /// A sentence of explanation.
    static let note = Font.caption
    /// Chart axes and legends only: the smallest size in the app.
    static let axis = Font.caption2
}

extension View {
    /// A value in the primary colour.
    func valueText() -> some View { font(.value).foregroundStyle(.primary) }
    /// A label in the secondary colour.
    func labelText() -> some View { font(.label).foregroundStyle(.secondary) }
    /// A note in the secondary colour.
    func noteText() -> some View { font(.note).foregroundStyle(.secondary) }
    /// A line that needs action.
    func warningText() -> some View { font(.label).foregroundStyle(Theme.warning) }
}

/// A state that is not a warning (mosaic, in progress, shortlist, in frame): a neutral capsule with an icon.
struct StateChip: View {
    let text: String
    var systemImage: String?

    var body: some View {
        HStack(spacing: 3) {
            if let systemImage { Image(systemName: systemImage) }
            Text(text)
        }
        .font(.caption.weight(.medium))
        .foregroundStyle(.secondary)
        .padding(.horizontal, 7)
        .padding(.vertical, 2)
        .background(Color(.tertiarySystemFill), in: Capsule())
        .accessibilityElement(children: .combine)
    }
}
