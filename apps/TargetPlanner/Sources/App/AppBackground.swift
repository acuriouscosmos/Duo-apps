import SwiftUI

/// What sits behind every list in the app. Plain black "feels very flat and undynamic" (Jake, 2026-12-21), so there
/// are four styles to choose from in Settings, Appearance. All of them stay very dark, and none moves: the app is
/// used at the telescope.
nonisolated enum AppBackgroundStyle: String, CaseIterable, Identifiable, Sendable {
    /// The system's black, as the app was before.
    case black
    /// One even dark grey.
    case graphite
    /// Deep blue at the top that fades to near black, with a soft lighter patch.
    case twilight
    /// A darker sky with faint stars.
    case starfield

    /// The `UserDefaults` key (`@AppStorage`). A look, not a planning setting, so it is not in `PlannerSettings` and
    /// not in backups. Simulator scenes set it with the launch argument `-backgroundStyle <name>`.
    static let key = "backgroundStyle"
    /// The style a fresh install shows: the one Jake "gravitated towards" on build 270.1 (2026-12-21).
    static let standard = AppBackgroundStyle.starfield

    var id: String { rawValue }

    var title: String {
        switch self {
        case .black: "Black"
        case .graphite: "Graphite"
        case .twilight: "Twilight"
        case .starfield: "Starfield"
        }
    }

    var note: String {
        switch self {
        case .black: "Plain black, as before"
        case .graphite: "An even dark grey"
        case .twilight: "Deep blue at the top, fading to black"
        case .starfield: "A darker sky with faint stars"
        }
    }

    // MARK: Drawing

    /// How far down the gradients run, in points from the top of the window. The tallest window (the inner display
    /// in portrait) is 951 points; below the fade the base colour carries on.
    static let fade: CGFloat = 760

    /// One faint star of the Starfield style, in points from the window's top left.
    nonisolated struct Star: Sendable {
        let x, y, radius: CGFloat
        let opacity: Double
        /// 0 white, 1 warm, 2 blue.
        let tint: Int
    }

    /// The same stars on every launch and every screen: a small fixed generator, not `random`. They cover 1,000 by
    /// 1,000 points, more than the largest window, and thin out towards the bottom.
    static let stars: [Star] = {
        var state: UInt64 = 0x5DEECE66D
        func next() -> Double {
            state = state &* 6364136223846793005 &+ 1442695040888963407
            return Double(state >> 11) / Double(1 << 53)
        }
        var out: [Star] = []
        // 252 tries leave 181 stars. Jake on build 270.1 (161 stars): "slightly fainter but also denser by like
        // 10-15%". The first 161 are where they were; 20 joined them, and every star is about 15% fainter.
        for _ in 0..<252 {
            let x = next() * 1000, y = next() * 1000
            let size = next(), light = next(), tint = next(), keep = next()
            // Fewer stars lower down, where most of the reading happens.
            if keep < (y / 1000) * 0.55 { continue }
            out.append(Star(x: x, y: y, radius: 0.35 + size * size * size * 0.95,
                            opacity: 0.085 + light * light * 0.357,
                            tint: tint < 0.14 ? 1 : (tint > 0.84 ? 2 : 0)))
        }
        return out
    }()

    /// Draws the style into a canvas whose top left corner sits at `origin` in the window. Everything is placed in
    /// window coordinates, so two panes side by side (or one above the other) show one continuous background.
    /// `scale` shrinks the whole design for the swatches in Settings (1 on a screen).
    static func draw(_ style: AppBackgroundStyle, in ctx: inout GraphicsContext, size: CGSize, origin: CGPoint,
                     scale: CGFloat = 1) {
        ctx.translateBy(x: -origin.x, y: -origin.y)
        let area = Path(CGRect(origin: origin, size: size))
        let top = CGPoint(x: 0, y: 0), bottom = CGPoint(x: 0, y: fade * scale)
        switch style {
        case .black:
            ctx.fill(area, with: .color(.black))
        case .graphite:
            ctx.fill(area, with: .color(Theme.Backdrop.graphite))
        case .twilight:
            let sky = Gradient(stops: [.init(color: Theme.Backdrop.twilightTop, location: 0),
                                       .init(color: Theme.Backdrop.twilightMiddle, location: 0.42),
                                       .init(color: Theme.Backdrop.base, location: 1)])
            ctx.fill(area, with: .linearGradient(sky, startPoint: top, endPoint: bottom))
            let glow = Gradient(colors: [Theme.Backdrop.twilightGlow.opacity(0.55), Theme.Backdrop.twilightGlow.opacity(0)])
            ctx.fill(area, with: .radialGradient(glow, center: CGPoint(x: 150 * scale, y: -60 * scale),
                                           startRadius: 0, endRadius: 460 * scale))
        case .starfield:
            let sky = Gradient(stops: [.init(color: Theme.Backdrop.nightTop, location: 0),
                                       .init(color: Theme.Backdrop.nightMiddle, location: 0.45),
                                       .init(color: Theme.Backdrop.base, location: 1)])
            ctx.fill(area, with: .linearGradient(sky, startPoint: top, endPoint: bottom))
            let visible = CGRect(origin: origin, size: size).insetBy(dx: -2, dy: -2)
            // The swatch keeps the stars' size and brings them closer together, or it would hold none.
            let spread = scale == 1 ? 1 : scale * 3.5
            for star in stars {
                let centre = CGPoint(x: star.x * spread, y: star.y * spread)
                guard visible.contains(centre) else { continue }
                let colour = star.tint == 1 ? Theme.Backdrop.starWarm : (star.tint == 2 ? Theme.Backdrop.starBlue : Theme.Backdrop.star)
                let dot = CGRect(x: centre.x - star.radius, y: centre.y - star.radius, width: star.radius * 2, height: star.radius * 2)
                ctx.fill(Path(ellipseIn: dot), with: .color(colour.opacity(star.opacity)))
            }
        }
    }
}

/// The background itself, drawn once per size. It reads where it sits in the window so the pattern is anchored to
/// the window, not to the view: the two panes of the inner display then share one sky.
struct AppBackground: View {
    let style: AppBackgroundStyle

    var body: some View {
        GeometryReader { proxy in
            let origin = proxy.frame(in: .global).origin
            Canvas(opaque: true) { ctx, size in
                AppBackgroundStyle.draw(style, in: &ctx, size: size, origin: origin)
            }
        }
        .ignoresSafeArea()
    }
}

private struct AppBackgroundModifier: ViewModifier {
    @AppStorage(AppBackgroundStyle.key) private var style = AppBackgroundStyle.standard

    func body(content: Content) -> some View {
        // Black is the system's own look, untouched.
        content
            .scrollContentBackground(style == .black ? .automatic : .hidden)
            .background { if style != .black { AppBackground(style: style) } }
    }
}

/// A plain list's rows are opaque black, so the Targets list hid the background (Jake's screenshot of build 273.1).
/// This makes a row clear; the selected row of the two-pane list gets its own tint, since a row background replaces
/// the system's highlight.
private struct AppBackgroundRowModifier: ViewModifier {
    @AppStorage(AppBackgroundStyle.key) private var style = AppBackgroundStyle.standard
    let selected: Bool

    func body(content: Content) -> some View {
        // Black keeps the system's rows and highlight.
        content.listRowBackground(style == .black ? Color?.none : (selected ? Theme.Backdrop.selectedRow : Color.clear))
    }
}

extension View {
    /// For the rows of a plain-style list (grouped lists keep the system's grey cards): lets the background show
    /// through. `selected` marks the chosen row of a `List(selection:)`.
    func appBackgroundRow(selected: Bool = false) -> some View { modifier(AppBackgroundRowModifier(selected: selected)) }

    /// Puts the chosen background behind a screen. Every `List` and `Form` outside the sky map's sheets carries it,
    /// and so do the few screens that are only a message. A screen draws no background of its own.
    func appBackground() -> some View { modifier(AppBackgroundModifier()) }
}

/// Settings, Appearance: the four backgrounds, each with a swatch of itself, and the switch for target pictures.
struct AppearanceSettingsPage: View {
    @AppStorage(AppBackgroundStyle.key) private var style = AppBackgroundStyle.standard

    var body: some View {
        List {
            Section {
                ForEach(AppBackgroundStyle.allCases) { option in
                    Button {
                        style = option
                    } label: {
                        HStack(spacing: Theme.Space.medium) {
                            AppBackgroundSwatch(style: option)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(option.title).foregroundStyle(.primary)
                                Text(option.note).noteText()
                            }
                            Spacer()
                            if option == style {
                                Image(systemName: "checkmark").fontWeight(.semibold).foregroundStyle(Theme.accent)
                            }
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityAddTraits(option == style ? .isSelected : [])
                }
            } header: {
                Text("Background")
            } footer: {
                Text("Every style stays dark for use at the telescope.")
            }
            TargetPictureSettings()
        }
        .appBackground()
        .navigationTitle("Appearance")
        .navigationBarTitleDisplayMode(.inline)
    }
}

/// A background in small: the same drawing, shrunk so the whole fade fits in the swatch.
private struct AppBackgroundSwatch: View {
    let style: AppBackgroundStyle

    var body: some View {
        Canvas(opaque: true) { ctx, size in
            AppBackgroundStyle.draw(style, in: &ctx, size: size, origin: .zero, scale: size.height / (AppBackgroundStyle.fade * 0.7))
        }
        .frame(width: 56, height: 40)
        .clipShape(RoundedRectangle(cornerRadius: Theme.Corner.chip))
        .overlay(RoundedRectangle(cornerRadius: Theme.Corner.chip).strokeBorder(Theme.Backdrop.swatchEdge, lineWidth: 1))
        .accessibilityHidden(true)
    }
}
