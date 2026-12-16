import Foundation
import Observation

@Observable
@MainActor
public final class SettingsViewModel {
    public var authStates: [MusicPlatform: DestinationAuthState] = [:]
    public var authErrors: [MusicPlatform: String] = [:]
    public var savedSessionCount: Int = 0
    public var isBusy: Bool = false

    public init() {}

    public func refresh(container: AppContainer) async {
        for platform in MusicPlatform.allCases {
            let service = container.destinationService(for: platform)
            authStates[platform] = await service.authorizationState()
        }
        savedSessionCount = (try? await container.migrationStore.loadAll().count) ?? 0
    }

    public func authorize(platform: MusicPlatform, container: AppContainer) async {
        isBusy = true
        authErrors[platform] = nil
        defer { isBusy = false }

        let service = container.destinationService(for: platform)
        do {
            authStates[platform] = try await service.authorize()
        } catch GoogleOAuthError.userCancelled {
            authStates[platform] = await service.authorizationState()
        } catch {
            authErrors[platform] = error.localizedDescription
            authStates[platform] = await service.authorizationState()
        }
    }

    public func signOut(platform: MusicPlatform, container: AppContainer) async {
        isBusy = true
        authErrors[platform] = nil
        defer { isBusy = false }

        let service = container.destinationService(for: platform)
        try? await service.signOut()
        authStates[platform] = await service.authorizationState()
    }

    public func clearAllHistory(container: AppContainer) async {
        isBusy = true
        defer { isBusy = false }
        let sessions = (try? await container.migrationStore.loadAll()) ?? []
        for session in sessions {
            try? await container.migrationStore.delete(id: session.id)
        }
        savedSessionCount = 0
    }
}
