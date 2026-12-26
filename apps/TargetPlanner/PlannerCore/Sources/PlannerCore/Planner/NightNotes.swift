import Foundation

/// A free note on a whole night (Jake, 2026-12-26: a meridian flip that failed while he slept). It belongs to the
/// night, not to a target, and needs no logged hours.
public struct NightNote: Codable, Sendable, Equatable, Identifiable {
    /// Local noon of the date the evening started on, as for a log.
    public var night: Date
    public var text: String
    public var id: Date { night }

    public init(night: Date, text: String) {
        self.night = night
        self.text = text
    }
}

extension UserLog {
    /// The note on a night, nil when there is none.
    public func nightNote(on night: Date) -> String? {
        nightNotes.first { HourLog.sameNoon($0.night, night) }?.text
    }

    /// Saves a night's note. `old` is the night it was on before an edit (nil: a new note). Nothing written is lost: a
    /// note landing on another night that already has one goes below it. An empty text removes the edited note.
    public mutating func saveNightNote(_ text: String, on night: Date, replacing old: Date?) {
        var notes = nightNotes
        if let old { notes.removeAll { HourLog.sameNoon($0.night, old) } }
        let new = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if !new.isEmpty {
            if let i = notes.firstIndex(where: { HourLog.sameNoon($0.night, night) }) {
                notes[i].text += "\n\n" + new
            } else {
                notes.append(NightNote(night: night, text: new))
            }
        }
        nightNotes = notes.sorted { $0.night < $1.night }
    }

    public mutating func removeNightNote(on night: Date) {
        nightNotes.removeAll { HourLog.sameNoon($0.night, night) }
    }
}
