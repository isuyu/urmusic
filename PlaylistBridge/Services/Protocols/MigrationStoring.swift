import Foundation

public protocol MigrationStoring: Sendable {
    func save(_ session: MigrationSession) async throws
    func load(id: UUID) async throws -> MigrationSession?
    func loadAll() async throws -> [MigrationSession]
    func delete(id: UUID) async throws
}
