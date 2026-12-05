import Foundation

/// One message in a saved chat.
struct ChatTurn: Codable, Equatable, Identifiable {
    enum Note: String, Codable {
        /// The person pressed Stop.
        case stopped
        /// The connection failed after some of the reply had arrived.
        case cutOff
        /// The provider's length limit ended the reply.
        case lengthLimit
        /// The provider declined to answer.
        case declined
    }

    var id = UUID()
    var role: AIChatMessage.Role
    var text: String
    var date: Date
    /// Display name of the model that wrote an assistant turn.
    var model: String?
    /// The opening request the app sends for the person. Not shown in the panel.
    var isKickoff = false
    var note: Note?
}

/// A chat about one journal entry. Stored as a readable JSON file.
struct ChatSession: Codable, Equatable, Identifiable {
    var id = UUID()
    /// The entry's `.md` filename, for example `[UUID]-[2026-12-05-09-30-00].md`.
    var entryFilename: String
    var createdAt: Date
    var updatedAt: Date
    var turns: [ChatTurn] = []

    /// Turns the panel draws.
    var visibleTurns: [ChatTurn] {
        turns.filter { !$0.isKickoff }
    }

    /// What goes to the provider: every turn that has text, in order.
    var wireMessages: [AIChatMessage] {
        turns
            .filter { !$0.text.isEmpty }
            .map { AIChatMessage(role: $0.role, text: $0.text) }
    }
}

/// Reads and writes chats under `Freewrite/Chats/<entry name>/`. The entry
/// loader only looks at `.md` files in the Freewrite folder itself, so these
/// never show up as entries.
struct ChatSessionStore {
    let directory: URL
    private let fileManager = FileManager.default

    init(directory: URL) {
        self.directory = directory
    }

    init(entriesDirectory: URL) {
        self.init(directory: entriesDirectory.appendingPathComponent("Chats", isDirectory: true))
    }

    /// The folder for one entry's chats, or nil when the name is not a plain
    /// entry filename (so nothing can point outside the Chats folder).
    func folder(forEntry entryFilename: String) -> URL? {
        let name = (entryFilename as NSString).deletingPathExtension
        guard !name.isEmpty,
              entryFilename == (entryFilename as NSString).lastPathComponent,
              !name.hasPrefix("."),
              !name.contains("/"),
              !name.contains("..") else {
            return nil
        }
        return directory.appendingPathComponent(name, isDirectory: true)
    }

    /// The most recent chat for an entry, by start time and then last activity.
    func latest(forEntry entryFilename: String) -> ChatSession? {
        guard let folder = folder(forEntry: entryFilename),
              let names = try? fileManager.contentsOfDirectory(atPath: folder.path) else {
            return nil
        }
        return names
            .filter { $0.hasSuffix(".json") }
            .compactMap { name -> ChatSession? in
                guard let data = try? Data(contentsOf: folder.appendingPathComponent(name)),
                      let session = try? Self.decoder.decode(ChatSession.self, from: data),
                      session.entryFilename == entryFilename else {
                    return nil
                }
                return session
            }
            .max { ($0.createdAt, $0.updatedAt) < ($1.createdAt, $1.updatedAt) }
    }

    func save(_ session: ChatSession) throws {
        guard let folder = folder(forEntry: session.entryFilename) else {
            throw CocoaError(.fileWriteInvalidFileName)
        }
        try fileManager.createDirectory(at: folder, withIntermediateDirectories: true)
        let data = try Self.encoder.encode(session)
        try data.write(to: folder.appendingPathComponent(Self.filename(for: session)), options: .atomic)
    }

    /// Removes every chat for an entry, used when the entry is deleted.
    func deleteAll(forEntry entryFilename: String) throws {
        guard let folder = folder(forEntry: entryFilename),
              fileManager.fileExists(atPath: folder.path) else {
            return
        }
        try fileManager.removeItem(at: folder)
    }

    /// Filenames of entries that have at least one saved chat.
    func entriesWithChats() -> Set<String> {
        guard let folders = try? fileManager.contentsOfDirectory(atPath: directory.path) else {
            return []
        }
        return Set(folders.compactMap { name in
            let files = (try? fileManager.contentsOfDirectory(atPath: directory.appendingPathComponent(name).path)) ?? []
            return files.contains { $0.hasSuffix(".json") } ? name + ".md" : nil
        })
    }

    /// Named by start time so the folder reads in order; the id keeps names unique.
    static func filename(for session: ChatSession) -> String {
        "\(timestampFormatter.string(from: session.createdAt))-\(session.id.uuidString.prefix(8)).json"
    }

    private static let timestampFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(identifier: "UTC")
        formatter.dateFormat = "yyyy-MM-dd-HH-mm-ss"
        return formatter
    }()

    private static let encoder: JSONEncoder = {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        return encoder
    }()

    private static let decoder: JSONDecoder = {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return decoder
    }()
}
