import Foundation

/// Actor-isolated atomic JSON persistence for migration sessions and checkpoints.
public actor MigrationStore: MigrationStoring {
    private let baseDirectory: URL
    private let fileManager: FileManager
    private let encoder: JSONEncoder
    private let decoder: JSONDecoder

    public init(
        baseDirectory: URL? = nil,
        fileManager: FileManager = .default
    ) {
        self.fileManager = fileManager
        if let baseDirectory {
            self.baseDirectory = baseDirectory
        } else {
            let appSupport = fileManager.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
                ?? fileManager.temporaryDirectory
            self.baseDirectory = appSupport
                .appendingPathComponent("PlaylistBridge", isDirectory: true)
                .appendingPathComponent("sessions", isDirectory: true)
        }

        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        self.encoder = encoder

        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        self.decoder = decoder
    }

    public func save(_ session: MigrationSession) async throws {
        try ensureDirectoryExists()
        var stamped = session
        stamped.updatedAt = Date()
        let data = try encoder.encode(stamped)
        let targetURL = fileURL(for: stamped.id)
        try data.write(to: targetURL, options: [.atomic])
    }

    public func load(id: UUID) async throws -> MigrationSession? {
        let targetURL = fileURL(for: id)
        guard fileManager.fileExists(atPath: targetURL.path) else {
            return nil
        }
        let data = try Data(contentsOf: targetURL)
        return try decoder.decode(MigrationSession.self, from: data)
    }

    public func loadAll() async throws -> [MigrationSession] {
        guard fileManager.fileExists(atPath: baseDirectory.path) else {
            return []
        }
        let urls = try fileManager.contentsOfDirectory(
            at: baseDirectory,
            includingPropertiesForKeys: nil,
            options: [.skipsHiddenFiles]
        )
        var sessions: [MigrationSession] = []
        for url in urls where url.pathExtension.lowercased() == "json" {
            let data = try Data(contentsOf: url)
            if let session = try? decoder.decode(MigrationSession.self, from: data) {
                sessions.append(session)
            }
        }
        return sessions.sorted { $0.updatedAt > $1.updatedAt }
    }

    public func delete(id: UUID) async throws {
        let targetURL = fileURL(for: id)
        guard fileManager.fileExists(atPath: targetURL.path) else { return }
        try fileManager.removeItem(at: targetURL)
    }

    private func ensureDirectoryExists() throws {
        if !fileManager.fileExists(atPath: baseDirectory.path) {
            try fileManager.createDirectory(at: baseDirectory, withIntermediateDirectories: true)
        }
    }

    private func fileURL(for id: UUID) -> URL {
        baseDirectory.appendingPathComponent("\(id.uuidString).json")
    }
}
