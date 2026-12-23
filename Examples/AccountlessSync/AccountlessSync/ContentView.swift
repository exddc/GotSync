import GotSync
import SwiftUI

@MainActor
struct ContentView: View {
    @ObservedObject var session: SyncSession

    var body: some View {
        if let configuration = session.configuration, let model = session.model {
            SyncRootView(
                configuration: configuration,
                model: model,
                onConfigurationChange: session.apply
            )
            .id(ObjectIdentifier(model))
        } else {
            SyncConfigurationFailureView(
                message: session.configurationError
                    ?? "This build is missing secure sync endpoints."
            )
        }
    }
}

@MainActor
private struct SyncRootView: View {
    let configuration: SyncEndpointConfiguration
    @ObservedObject var model: SyncAppModel
    let onConfigurationChange: (SyncEndpointConfiguration) -> Void

    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var presentedSheet: RelaySheet?
    @State private var isResetConfirmationPresented = false
    @State private var isUnlinkConfirmationPresented = false

    var body: some View {
        NavigationStack {
            Group {
                if let safetyCode = model.safetyCode {
                    SafetyCodeView(model: model, code: safetyCode)
                } else if let phrase = model.invitationPhrase,
                          let invitationURL = model.invitationURL
                {
                    PairingInvitationView(
                        model: model,
                        phrase: phrase,
                        invitationURL: invitationURL
                    )
                } else if model.isPaired {
                    TaskDashboardView(
                        model: model,
                        isResetConfirmationPresented: $isResetConfirmationPresented,
                        isUnlinkConfirmationPresented: $isUnlinkConfirmationPresented,
                        joinAction: { presentedSheet = .join },
                        settingsAction: developerSettingsAction
                    )
                } else if model.phase == .waitingForPeer
                            || model.phase == .provisioning
                {
                    PairingProgressView(model: model)
                } else if model.hasLocalReplicaHistory {
                    TaskDashboardView(
                        model: model,
                        isResetConfirmationPresented: $isResetConfirmationPresented,
                        isUnlinkConfirmationPresented: $isUnlinkConfirmationPresented,
                        joinAction: { presentedSheet = .join },
                        settingsAction: developerSettingsAction
                    )
                } else {
                    WelcomeView(
                        model: model,
                        joinAction: { presentedSheet = .join },
                        eraseAction: {
                            isResetConfirmationPresented = true
                        },
                        settingsAction: developerSettingsAction
                    )
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(SoftFieldBackground())
            .animation(
                reduceMotion ? nil : RelayTheme.springSoft,
                value: model.phase
            )
        }
        .tint(RelayTheme.accent)
        .preferredColorScheme(.dark)
        .sheet(item: $presentedSheet) { destination in
            switch destination {
            case .join:
                JoinSyncSheet(model: model)
            case .settings:
                DeveloperSettingsView(
                    currentRelayURL: model.relayURL,
                    onRelayURLApplied: applyRelayURL
                )
            }
        }
        .confirmationDialog(
            "Erase all local data?",
            isPresented: $isResetConfirmationPresented,
            titleVisibility: .visible
        ) {
            Button("Erase all local data", role: .destructive) {
                model.eraseLocalData()
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text(
                "This removes the sync keys and every task on this iPhone. Other linked phones are not erased."
            )
        }
        .confirmationDialog(
            "Unlink this phone?",
            isPresented: $isUnlinkConfirmationPresented,
            titleVisibility: .visible
        ) {
            Button("Unlink and keep tasks") {
                model.unlinkAndKeepTasks()
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text(ProductSyncPolicy.leaveSyncDetail)
        }
        .onOpenURL { url in
            model.joinPrivateSync(url: url)
        }
        .onChange(of: scenePhase, initial: true) { _, newPhase in
            switch newPhase {
            case .active:
                model.applicationDidBecomeActive()
            case .background:
                model.applicationDidEnterBackground()
            case .inactive:
                break
            @unknown default:
                break
            }
        }
    }

    private var developerSettingsAction: (() -> Void)? {
        #if DEBUG
        { presentedSheet = .settings }
        #else
        nil
        #endif
    }

    private func applyRelayURL(_ relayURL: URL) {
        do {
            let next = try configuration.replacingRelayURL(relayURL)
            onConfigurationChange(next)
        } catch {
            // Validation already ran in DeveloperSettingsView.
        }
    }
}

private struct SyncConfigurationFailureView: View {
    let message: String

    var body: some View {
        NavigationStack {
            ContentUnavailableView {
                Label("Build needs configuration", systemImage: "wrench.and.screwdriver.fill")
            } description: {
                Text(message)
                Text(
                    "Inject GOTSYNC_RELAY_URL and GOTSYNC_MAILBOX_URL with secure production endpoints."
                )
            }
            .padding(24)
            .navigationTitle(RelayTheme.displayName)
            .navigationBarTitleDisplayMode(.inline)
        }
        .tint(RelayTheme.accent)
    }
}

private enum RelaySheet: String, Identifiable {
    case join
    case settings

    var id: String { rawValue }
}

#if DEBUG
#Preview("Content · root") {
    ContentView(session: SyncSession())
}

#Preview("Content · missing config") {
    SyncConfigurationFailureView(
        message: "This build is missing the AccountlessSyncURL sync endpoint."
    )
    .preferredColorScheme(.dark)
}
#endif
