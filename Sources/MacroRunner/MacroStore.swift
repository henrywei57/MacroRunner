import Foundation

/// Saves each macro as one JSON file in
/// `~/Library/Application Support/MacroRunner/Macros`.
final class MacroStore {
    let directory: URL

    init(directory: URL? = nil) {
        if let directory {
            self.directory = directory
        } else {
            let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            self.directory = base.appendingPathComponent("MacroRunner/Macros", isDirectory: true)
        }
        try? FileManager.default.createDirectory(at: self.directory, withIntermediateDirectories: true)
    }

    static func encode(_ macro: Macro) throws -> Data {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.sortedKeys]
        return try encoder.encode(macro)
    }

    static func decode(_ data: Data) throws -> Macro {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return try decoder.decode(Macro.self, from: data)
    }

    func loadAll() -> [Macro] {
        let files = (try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)) ?? []
        return files
            .filter { $0.pathExtension == "json" }
            .compactMap { url in
                guard let data = try? Data(contentsOf: url) else { return nil }
                return try? MacroStore.decode(data)
            }
            .sorted { $0.createdAt > $1.createdAt }
    }

    @discardableResult
    func save(_ macro: Macro) -> Bool {
        do {
            try MacroStore.encode(macro).write(to: url(for: macro.id), options: .atomic)
            return true
        } catch {
            return false
        }
    }

    /// Moves the macro's file to the Trash, so a mistaken delete is recoverable.
    func delete(_ id: UUID) {
        let file = url(for: id)
        do {
            try FileManager.default.trashItem(at: file, resultingItemURL: nil)
        } catch {
            try? FileManager.default.removeItem(at: file)
        }
    }

    private func url(for id: UUID) -> URL {
        directory.appendingPathComponent("\(id.uuidString).json")
    }
}
