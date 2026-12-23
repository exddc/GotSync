import Combine
import Foundation
import GotSync

/// Owns the model outside any view, because the system can launch the application for a
/// background task without showing a scene.
@MainActor
final class SyncSession: ObservableObject {
    @Published private(set) var model: SyncAppModel?
    private(set) var configuration: SyncEndpointConfiguration?
    private(set) var configurationError: String?

    init(bundle: Bundle = .main) {
        do {
            apply(try SyncEndpointConfiguration.load(bundle: bundle))
        } catch {
            configurationError = (error as? LocalizedError)?.errorDescription
                ?? "This build cannot start private sync."
        }
    }

    func apply(_ configuration: SyncEndpointConfiguration) {
        self.configuration = configuration
        configurationError = nil
        model = SyncAppModel(
            relayURL: configuration.relayURL,
            mailboxURL: configuration.mailboxURL
        )
    }
}
