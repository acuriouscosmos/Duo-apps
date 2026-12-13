import Foundation

/// Test fixtures copied into the test bundle (Package.swift: resources .copy("Fixtures")).
enum Fixture {
    static func url(_ path: String) throws -> URL {
        guard let base = Bundle.module.resourceURL else { throw CocoaError(.fileNoSuchFile) }
        return base.appending(path: "Fixtures/\(path)")
    }

    static func data(_ path: String) throws -> Data {
        try Data(contentsOf: url(path))
    }

    static func text(_ path: String) throws -> String {
        try String(decoding: data(path), as: UTF8.self)
    }

    /// USNO year table cell: `kind` 0 = rise/begin, 1 = set/end; returns minutes after local midnight.
    /// Each month is 11 characters wide starting at column 4 ("21  0707 1647  0632 1726 …").
    static func usnoTable(_ name: String, day: Int, month: Int, kind: Int) throws -> Int? {
        let prefix = String(format: "%02d ", day)
        guard let line = try text("usno/\(name)").split(separator: "\n").first(where: { $0.hasPrefix(prefix) })
        else { return nil }
        let chars = Array(line)
        let start = 4 + (month - 1) * 11 + kind * 5
        guard chars.count >= start + 4 else { return nil }
        let cell = String(chars[start..<start + 4])
        guard let v = Int(cell) else { return nil }
        return (v / 100) * 60 + v % 100
    }
}
