import PlannerCore
import SwiftUI

/// Notes on whole nights in the Logbook (Jake, 2026-12-26): what went wrong or right, with or without hours logged.

/// The note being written: a new one (`original` nil) or one being changed, and the night to start from.
struct NoteEdit: Identifiable {
    let id = UUID()
    let night: Date
    let original: NightNote?
}

/// A night's note as a list row; tap to change it.
struct NightNoteRow: View {
    let note: NightNote
    @Binding var editing: NoteEdit?
    @Binding var deleting: NightNote?

    var body: some View {
        Button { editing = NoteEdit(night: note.night, original: note) } label: {
            Label {
                Text(note.text).font(.callout).multilineTextAlignment(.leading)
            } icon: {
                Image(systemName: "note.text").foregroundStyle(.secondary)
            }
        }
        .foregroundStyle(.primary)
        .accessibilityHint("Changes the night's note")
        .swipeActions {
            Button("Delete", role: .destructive) { deleting = note }
        }
    }
}

/// Write or change a night's note. Any past night can be picked; before noon it opens on the night that just ended.
struct NightNoteEditor: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    let edit: NoteEdit
    @State private var date: Date
    @State private var text: String
    @State private var confirmingDelete = false
    @FocusState private var focused: Bool

    init(edit: NoteEdit) {
        self.edit = edit
        _date = State(initialValue: edit.night)
        _text = State(initialValue: edit.original?.text ?? "")
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    DatePicker("Night of", selection: $date, in: ...max(model.logNight(), edit.night).addingTimeInterval(3600),
                               displayedComponents: .date)
                        .environment(\.timeZone, model.timeZone)
                } footer: {
                    Text(joinsAnother ? "This night already has a note. Saving adds this one below it."
                                      : "A night is the date its evening started on.")
                }
                Section("Note") {
                    TextField("What happened, what to change next time", text: $text, axis: .vertical)
                        .lineLimit(5...20)
                        .focused($focused)
                }
                if edit.original != nil {
                    Section {
                        Button("Delete this note", role: .destructive) { confirmingDelete = true }
                    }
                }
            }
            .appBackground()
            .navigationTitle(edit.original == nil ? "Add a night note" : "Night note")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") {
                        model.saveNightNote(text, on: night, replacing: edit.original?.night)
                        dismiss()
                    }
                    .disabled(trimmed.isEmpty)
                }
            }
            .confirmationDialog("Delete this note?", isPresented: $confirmingDelete, titleVisibility: .visible) {
                Button("Delete note", role: .destructive) {
                    if let original = edit.original { model.deleteNightNote(original) }
                    dismiss()
                }
                Button("Cancel", role: .cancel) {}
            } message: {
                Text("It can't be undone.")
            }
            .onAppear { if edit.original == nil { focused = true } }
        }
        // A swipe down must not throw away what was typed; Cancel does that.
        .interactiveDismissDisabled(trimmed != (edit.original?.text ?? ""))
    }

    private var trimmed: String { text.trimmingCharacters(in: .whitespacesAndNewlines) }
    private var night: Date { model.nightNoon(of: date) }

    /// The picked night has a note other than the one being changed.
    private var joinsAnother: Bool {
        guard model.userLog.nightNote(on: night) != nil else { return false }
        return edit.original.map { !HourLog.sameNoon($0.night, night) } ?? true
    }
}

extension AppModel {
    func saveNightNote(_ text: String, on night: Date, replacing old: Date?) {
        var log = userLog
        log.saveNightNote(text, on: night, replacing: old)
        userLog = log
    }

    func deleteNightNote(_ note: NightNote) {
        var log = userLog
        log.removeNightNote(on: note.night)
        userLog = log
    }
}

extension View {
    /// The note editor, and the question before a note is deleted from a list.
    func nightNoteSheets(editing: Binding<NoteEdit?>, deleting: Binding<NightNote?>) -> some View {
        modifier(NightNoteSheets(editing: editing, deleting: deleting))
    }
}

private struct NightNoteSheets: ViewModifier {
    @Environment(AppModel.self) private var model
    @Binding var editing: NoteEdit?
    @Binding var deleting: NightNote?

    func body(content: Content) -> some View {
        content
            .sheet(item: $editing) { NightNoteEditor(edit: $0) }
            .confirmationDialog("Delete this note?", isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } }),
                                titleVisibility: .visible, presenting: deleting) { note in
                Button("Delete note", role: .destructive) { model.deleteNightNote(note) }
                Button("Cancel", role: .cancel) {}
            } message: { note in
                Text("This removes the note on the night of \(model.day(note.night, format: "EEE d MMM yyyy")). It can't be undone.")
            }
    }
}
