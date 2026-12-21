import Foundation
import PlannerCore
import SwiftUI
import UniformTypeIdentifiers

/// Saves, daily copies, export and import (audit B1, F10).
extension AppModel {
    var appBuild: String? { Bundle.main.infoDictionary?["CFBundleVersion"] as? String }

    func currentBackup(at date: Date = .now) -> Backup {
        Backup(created: date, appBuild: appBuild, settings: settings, userLog: userLog)
    }

    /// Writes a save, or records why it failed. Files whose unreadable original wasn't kept are never saved over.
    func persist(_ file: String, _ write: () throws -> Void) {
        guard !isSaveBlocked(file) else { return }
        do {
            try write()
            clearSaveError()
        } catch {
            recordSaveError("Couldn't save \(file): \(error.localizedDescription)")
        }
    }

    /// Today's copy in Backups (newest five kept). Skipped while a launch read problem is unresolved, so a
    /// fresh default file never pushes good copies out.
    func writeDailyBackup() {
        guard !hadLoadProblem else { return }
        do {
            try DailyBackups.write(currentBackup(), in: Self.backupsURL, timeZone: timeZone)
        } catch {
            recordSaveError("Couldn't write today's backup copy: \(error.localizedDescription)")
        }
    }

    /// Reads a file picked in Files: a backup, or a kept settings.json or userlog.json.
    func readBackup(at url: URL) throws -> Backup.Contents {
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        return try Backup.read(Data(contentsOf: url))
    }

    /// Replaces settings and/or records with an imported file's. The current ones are saved to Backups first.
    func restore(_ contents: Backup.Contents) throws {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyy-MM-dd-HHmmss"
        try FileManager.default.createDirectory(at: Self.backupsURL, withIntermediateDirectories: true)
        try currentBackup().encoded()
            .write(to: Self.backupsURL.appending(path: "Target Planner before import \(f.string(from: .now)).json"))
        unblockSaves()
        if let s = contents.settings { settings = s }
        if let log = contents.userLog { userLog = log }
        storageProblems = []
    }
}

/// The exported file.
struct BackupDocument: FileDocument {
    static let readableContentTypes: [UTType] = [.json]
    var data: Data

    init(data: Data) { self.data = data }

    init(configuration: ReadConfiguration) throws {
        data = configuration.file.regularFileContents ?? Data()
    }

    func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper {
        FileWrapper(regularFileWithContents: data)
    }
}

/// Settings, Backup: export, import with a confirmation, and where the daily copies are.
struct BackupSection: View {
    @Environment(AppModel.self) private var model
    @State private var exportDoc: BackupDocument?
    @State private var showExporter = false
    @State private var showImporter = false
    @State private var pending: Backup.Contents?
    @State private var message: String?

    var body: some View {
        Section {
            Button {
                do {
                    exportDoc = BackupDocument(data: try model.currentBackup().encoded())
                    showExporter = true
                } catch {
                    message = "Couldn't make the backup: \(error.localizedDescription)"
                }
            } label: { Label("Export backup", systemImage: "square.and.arrow.up") }
            Button { showImporter = true } label: { Label("Import backup", systemImage: "square.and.arrow.down") }
            if let message {
                Text(message).font(.footnote).foregroundStyle(.secondary)
            }
        } header: {
            Text("Backup")
        } footer: {
            Text("A backup holds your settings, horizon, rigs, flags, plans, logged hours and integration results. The Astrospheric key isn't included. A copy is also saved each day (newest five kept) in Files, On My iPhone, Target Planner, Backups.")
        }
        .fileExporter(isPresented: $showExporter, document: exportDoc, contentType: .json,
                      defaultFilename: Backup.fileName(at: .now, timeZone: model.timeZone)) { result in
            switch result {
            case .success(let url): message = "Saved \(url.lastPathComponent)."
            case .failure(let error): message = "Export failed: \(error.localizedDescription)"
            }
        }
        .fileImporter(isPresented: $showImporter, allowedContentTypes: [.json]) { result in
            switch result {
            case .success(let url):
                do { pending = try model.readBackup(at: url) }
                catch { message = error.localizedDescription }
            case .failure(let error):
                message = "Import failed: \(error.localizedDescription)"
            }
        }
        .confirmationDialog(importTitle, isPresented: Binding(get: { pending != nil }, set: { if !$0 { pending = nil } }),
                            titleVisibility: .visible, presenting: pending) { contents in
            Button("Replace with this backup", role: .destructive) {
                do {
                    try model.restore(contents)
                    message = "Imported \(contents.summary)."
                } catch {
                    message = "Import failed: \(error.localizedDescription)"
                }
            }
            Button("Cancel", role: .cancel) {}
        } message: { contents in
            Text(importMessage(contents))
        }
    }

    private var importTitle: String { "Import this backup?" }

    private func importMessage(_ c: Backup.Contents) -> String {
        var lines: [String] = []
        if let created = c.created {
            lines.append("Saved \(created.formatted(date: .abbreviated, time: .shortened)).")
        }
        lines.append("It holds \(c.summary).")
        if c.settings == nil { lines.append("Your settings stay as they are.") }
        if c.userLog == nil { lines.append("Your plans and logs stay as they are.") }
        if c.partial { lines.append("Some parts couldn't be read and are left out.") }
        lines.append("What it replaces is saved to Backups first.")
        return lines.joined(separator: " ")
    }
}

/// Shown above every tab when a saved file failed to read at launch or a save failed.
struct StorageBanner: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        let lines = model.storageProblems.map(\.message) + [model.saveError].compactMap { $0 }
        if !lines.isEmpty {
            HStack(alignment: .top, spacing: 10) {
                Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(Theme.warning)
                VStack(alignment: .leading, spacing: 4) {
                    ForEach(lines, id: \.self) { Text($0).font(.footnote) }
                }
                Spacer(minLength: 0)
                Button("Dismiss") { model.dismissStorageBanner() }
                    .font(.footnote.weight(.semibold))
            }
            .padding(12)
            .background(.thinMaterial, in: RoundedRectangle(cornerRadius: Theme.Corner.card))
            .padding(.horizontal)
        }
    }
}
