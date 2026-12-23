import PlannerCore
import SwiftUI

/// Settings, Sky map storage (also from the map's Layers panel): pack sizes, the detail downloads, deleting
/// packs, cellular use for packs, and the on-demand survey cache with its cap.
struct SkyStorageView: View {
    @Bindable var map: SkyMapModel
    @State private var cacheBytes: Int64?
    @State private var confirmDelete = false

    var body: some View {
        let detail = map.regionCounts(fine: false)
        let fine = map.regionCounts(fine: true)
        let base = map.manifest?.baseFile
        List {
            Section {
                LabeledContent("Whole sky (to 103″)", value: base.map { size($0.bytes) } ?? "Not yet")
                LabeledContent("Detail (to 26″)", value: "\(detail.have) of \(detail.all) regions · \(size(detail.bytes))")
                LabeledContent("Finest (13″)", value: "\(fine.have) of \(fine.all) regions · \(size(fine.bytes))")
                LabeledContent("On this phone", value: size(map.packBytesOnDisk))
            } header: {
                Text("Tile packs")
            } footer: {
                Text(status)
            }
            Section {
                if detail.have < detail.all || !map.settings.detailDownload.downloads {
                    Button("Download detail (\(size(detail.allBytes - detail.bytes)))") {
                        if map.settings.detailDownload != .everything { map.settings.detailDownload = .accepted }
                        map.startDetail()
                    }
                }
                if fine.have < fine.all {
                    Button("Download the finest detail everywhere (\(size(fine.allBytes - fine.bytes + detail.allBytes - detail.bytes)))") {
                        map.settings.detailDownload = .everything
                        map.startDetail()
                    }
                }
                if detail.have + fine.have > 0 || !map.standIns.isEmpty {
                    Button("Delete detail packs", role: .destructive) { confirmDelete = true }
                }
                Toggle("Use cellular data for packs", isOn: $map.settings.cellularPacks)
                InfoRow(title: "How detail downloads", text: "Detail downloads nearest your view first, and each file resumes on its own. The finest detail downloads by region as you zoom in; download it everywhere before a trip to a dark site without a signal.")
            } header: {
                Text("Downloads")
            }
            Section {
                Toggle("Survey tiles when zoomed in (6″)", isOn: $map.settings.surveyDetail)
                Toggle("Remove star specks from emission layers", isOn: $map.settings.removeStarSpecks)
                    .disabled(!map.settings.surveyDetail)
                Toggle("Tone down sulfur and oxygen specks", isOn: $map.settings.toneDownSpecks)
                LabeledContent("Cache", value: cacheBytes.map(size) ?? "…")
                Picker("Cache limit", selection: $map.settings.cacheCapMB) {
                    ForEach(TileCache.capChoices, id: \.self) { mb in
                        Text(size(Int64(mb) << 20)).tag(mb)
                    }
                }
                Button("Clear cache") {
                    map.clearSurveyCache()
                    cacheBytes = 0
                }
                InfoRow(title: "On-demand tiles and specks", text: "Past the packs, emission tiles come from the survey's servers, and photos and dust from CDS, on any connection. They are kept here, oldest used first to go. The survey leaves stars fainter than magnitude 16 in its emission images as single-pixel specks; the packs have them removed, and this switch removes them from the zoomed-in survey tiles too. Planetary nebulae and other targets under a few arcminutes are left alone. Toning down also takes out the larger sulfur and oxygen specks left by brighter stars, at the two finest zoom levels; hydrogen-alpha is not changed.")
            } header: {
                Text("On-demand tiles")
            }
            TargetPictureStorage()
        }
        .appBackground()
        .navigationTitle("Sky map storage")
        .task { await refreshCache() }
        .onChange(of: map.settings.cacheCapMB) {
            let cap = Int64(map.settings.cacheCapMB) << 20
            Task {
                await Task.detached { SurveyTileFetcher.trim(cap: cap) }.value
                await refreshCache()
            }
        }
        .confirmationDialog("Delete the detail packs? The whole sky stays.", isPresented: $confirmDelete,
                            titleVisibility: .visible) {
            Button("Delete detail packs", role: .destructive) {
                Task { await map.deleteDetail() }
            }
        }
    }

    private var status: String {
        switch map.detail {
        case .idle:
            switch map.settings.detailDownload {
            case .notAsked: "The map offers the detail download once the whole sky is in."
            case .declined: "Detail is not downloading."
            case .accepted: "Detail is on; the finest detail downloads where you zoom in."
            case .everything: "Detail and the finest detail are on everywhere."
            }
        case .downloading(let p):
            "Downloading file \(p.file) of \(p.files): \(size(p.done)) of \(size(p.total))."
        case .retrying:
            "Interrupted. Trying again shortly; nothing is downloaded twice."
        case .waitingForWiFi:
            "Waiting for Wi-Fi."
        case .failed(let m):
            "Stopped: \(m)"
        }
    }

    private func refreshCache() async {
        cacheBytes = await Task.detached { SurveyTileFetcher.cacheBytes() }.value
    }

    private func size(_ bytes: Int64) -> String { ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file) }
}
