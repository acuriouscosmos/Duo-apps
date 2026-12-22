import PlannerCore
import SwiftUI

/// The picture at the left of a target row: the sky at the target's field, with the type glyph on its corner. Until
/// the picture is in, the glyph stands on a grey tile of the same size, so nothing moves when it arrives.
struct TargetThumbnail: View {
    @Environment(AppModel.self) private var model
    let target: Target
    @State private var loaded: UIImage?

    static let size: CGFloat = 64
    static let corner: CGFloat = 9
    private static let shape = RoundedRectangle(cornerRadius: corner, style: .continuous)

    var body: some View {
        let pictures = model.targetPictures
        let image = loaded ?? pictures.cachedThumbnail(target.id)
        ZStack {
            if let image {
                Image(uiImage: image).resizable().scaledToFill()
                KindGlyph(kind: target.kind)
                    .foregroundStyle(.white)
                    .frame(width: 15, height: 15)
                    .padding(3)
                    .background(.black.opacity(0.65), in: Circle())
                    .padding(3)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomLeading)
            } else {
                Color(.tertiarySystemFill)
                KindGlyph(kind: target.kind).foregroundStyle(.secondary).frame(width: 26, height: 26)
            }
        }
        .frame(width: Self.size, height: Self.size)
        .clipShape(Self.shape)
        .overlay(Self.shape.strokeBorder(Theme.Backdrop.swatchEdge, lineWidth: 0.5))
        .task(id: Key(id: target.id, ready: pictures.status == .ready)) {
            loaded = await pictures.thumbnail(target.id)
        }
        // The picture is decoration; what VoiceOver reads is the type, as before.
        .accessibilityElement()
        .accessibilityLabel(target.kind.label)
    }

    private nonisolated struct Key: Hashable {
        let id: String
        let ready: Bool
    }
}

/// The top of the target page: a wide picture with the name and the score on it. A tap opens the target on the map.
/// Falls back to the plain header when pictures are off, the text is very large, or the target has no picture.
struct TargetPageHeader: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dynamicTypeSize) private var typeSize
    @AppStorage(TargetImageModel.key) private var picturesOn = true
    let row: ScoredTarget
    let subtitle: String
    @State private var thumbnail: UIImage?
    @State private var banner: UIImage?
    @State private var width: CGFloat = 0

    /// The page pictures' shape (1026 x 480), and the tallest it is drawn on a wide screen.
    private static let shape: CGFloat = 1026.0 / 480
    private static let heights: ClosedRange<CGFloat> = 160...220

    private var title: String { row.target.commonName ?? row.target.displayName }

    var body: some View {
        if picturesOn, !typeSize.isAccessibilitySize, let small = thumbnail ?? model.targetPictures.cachedThumbnail(row.target.id) {
            picture(small)
        } else {
            plain.task(id: ready) { await load() }
        }
    }

    private var ready: Bool { picturesOn && model.targetPictures.status == .ready }

    private func load() async {
        guard ready else { return }
        thumbnail = await model.targetPictures.thumbnail(row.target.id)
    }

    private var height: CGFloat { min(max(width / Self.shape, Self.heights.lowerBound), Self.heights.upperBound) }

    private func picture(_ small: UIImage) -> some View {
        Button {
            model.showOnMap(row.target.id)
        } label: {
            ZStack(alignment: .bottom) {
                sky(small)
                LinearGradient(colors: [.clear, .black.opacity(0.8)], startPoint: UnitPoint(x: 0.5, y: 0.35), endPoint: .bottom)
                HStack(alignment: .bottom, spacing: Theme.Space.medium) {
                    VStack(alignment: .leading, spacing: 3) {
                        Text(title).font(.title2.bold()).foregroundStyle(.white).lineLimit(2).minimumScaleFactor(0.85)
                        Text(subtitle).font(.label).foregroundStyle(.white.opacity(0.85)).lineLimit(2)
                    }
                    .shadow(color: .black.opacity(0.7), radius: 3)
                    Spacer(minLength: Theme.Space.small)
                    ScoreRing(score: row.score, band: row.band, dimmed: row.hidden != nil, size: 56)
                        .padding(4)
                        .background(.black.opacity(0.55), in: Circle())
                }
                .padding(Theme.Space.medium)
            }
            .frame(maxWidth: .infinity)
            .frame(height: height)
            .overlay(alignment: .topTrailing) {
                Image(systemName: "map")
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(Theme.accent)
                    .padding(7)
                    .background(.black.opacity(0.55), in: Circle())
                    .padding(Theme.Space.small)
            }
            .clipShape(RoundedRectangle(cornerRadius: Theme.Corner.card, style: .continuous))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width = $0 }
        .listRowInsets(EdgeInsets())
        .listRowBackground(Color.clear)
        .motion(value: banner != nil)
        .task(id: ready) {
            await load()
            if banner == nil { banner = await model.targetPictures.banner(row.target.id) }
        }
        .accessibilityElement(children: .combine)
        .accessibilityHint("Shows the target on the map")
    }

    /// The wide picture, or, until it is in, the thumbnail at the place and size it has in the wide one.
    private func sky(_ small: UIImage) -> some View {
        ZStack {
            Color.black
            if let banner {
                Image(uiImage: banner).resizable().scaledToFill().transition(.opacity)
            } else {
                Image(uiImage: small).resizable().scaledToFill().blur(radius: 24).opacity(0.5)
                Image(uiImage: small).resizable().scaledToFit()
                    .frame(height: max(height, width / Self.shape))
            }
        }
        .frame(width: max(width, 1), height: height)
        .clipped()
    }

    /// The header without a picture (aesthetics audit B7): the name large, what it is under it, the score at the right.
    private var plain: some View {
        HStack(alignment: .top, spacing: Theme.Space.medium) {
            VStack(alignment: .leading, spacing: 3) {
                Text(title).font(.title2.bold())
                Text(subtitle).font(.label).foregroundStyle(.secondary)
            }
            Spacer(minLength: Theme.Space.small)
            ScoreRing(score: row.score, band: row.band, dimmed: row.hidden != nil, size: 56)
        }
        .listRowInsets(EdgeInsets(top: Theme.Space.tight, leading: Theme.Space.tight, bottom: Theme.Space.tight,
                                  trailing: Theme.Space.tight))
        .listRowBackground(Color.clear)
        .accessibilityElement(children: .combine)
    }
}

/// Where the page's picture comes from, in the About section.
struct TargetPictureSourceRows: View {
    @Environment(AppModel.self) private var model
    @AppStorage(TargetImageModel.key) private var picturesOn = true
    let id: String
    @State private var source: TargetImageSource?

    var body: some View {
        Group {
            if picturesOn, let source {
                LabeledContent("Picture", value: source.label)
                InfoRow(title: "About the pictures", text: "Galaxies and clusters show a colour photo from the Digitized Sky Survey 2. Nebulae a photo barely shows are drawn from the narrowband survey instead: hydrogen-alpha in red, oxygen in teal, sulfur in yellow. Those are not true colours. A few photos are grey, where the survey has no blue plate. Each picture is brightened for its own target, so two pictures cannot be compared for brightness; the Brightness section has the measured values. North is up and east is left. Some dark nebulae and faint remnants show in neither survey, and their picture is a plain star field.")
            }
        }
        .task(id: model.targetPictures.status == .ready) { source = await model.targetPictures.source(id) }
    }
}

/// Settings, Appearance: the switch, and where the download stands.
struct TargetPictureSettings: View {
    @Environment(AppModel.self) private var model
    @AppStorage(TargetImageModel.key) private var picturesOn = true

    var body: some View {
        Section {
            Toggle("Pictures of targets", isOn: $picturesOn)
                .onChange(of: picturesOn) { model.targetPictures.retryIfStopped() }
        } header: {
            Text("Targets")
        } footer: {
            Text(picturesOn ? model.targetPictures.statusText : "Rows and target pages show no pictures.")
        }
    }
}

/// Sky map storage: the pictures' size, the switch's other half (delete), and download again.
struct TargetPictureStorage: View {
    @Environment(AppModel.self) private var model
    @AppStorage(TargetImageModel.key) private var picturesOn = true
    @State private var confirmDelete = false

    var body: some View {
        let pictures = model.targetPictures
        Section {
            LabeledContent("On this phone", value: pictures.bytesOnDisk > 0
                           ? ByteCountFormatter.string(fromByteCount: pictures.bytesOnDisk, countStyle: .file) : "None")
            if !picturesOn && pictures.bytesOnDisk == 0 {
                Button("Download target pictures") {
                    picturesOn = true
                    pictures.retryIfStopped()
                }
            } else if case .failed = pictures.status {
                Button("Try again") { pictures.retryIfStopped() }
            }
            if pictures.bytesOnDisk > 0 {
                Button("Delete target pictures", role: .destructive) { confirmDelete = true }
            }
        } header: {
            Text("Target pictures")
        } footer: {
            Text(picturesOn ? pictures.statusText : "Off in Settings, Appearance.")
        }
        .confirmationDialog("Delete the target pictures? Rows go back to symbols.", isPresented: $confirmDelete,
                            titleVisibility: .visible) {
            Button("Delete target pictures", role: .destructive) { Task { await pictures.delete() } }
        }
    }
}

extension TargetImageModel {
    /// One line on the download, for Settings.
    var statusText: String {
        func size(_ bytes: Int64) -> String { ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file) }
        return switch status {
        case .idle: "The pictures download once."
        case .waitingForWiFi: "The pictures download once Wi-Fi is available."
        case .downloading(let done, let total): "Downloading: \(size(done)) of \(size(total))."
        case .retrying: "Interrupted. Trying again shortly; nothing is downloaded twice."
        case .ready: "Wide pictures on target pages download as you open them."
        case .failed(let reason): "Stopped: \(reason)"
        }
    }
}
