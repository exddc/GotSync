# GotSync

<p align="center">
  Accountless, end-to-end encrypted sync between your Apple devices.
</p>

<p align="center">
  <a href="https://github.com/exddc/GotSync/releases/latest"><img alt="Latest release" src="https://img.shields.io/github/v/release/exddc/GotSync?label=release&filter=v*"></a>
  <img alt="Requires iOS 18 or macOS 14 or later" src="https://img.shields.io/badge/platforms-iOS%2018%2B%20%7C%20macOS%2014%2B-blue?logo=apple">
  <a href="LICENSE"><img alt="MIT license" src="https://img.shields.io/github/license/exddc/GotSync"></a>
</p>

GotSync is a local-first Swift sync engine that links your Apple devices into one encrypted group: eight with the default profile, up to ten with a custom one. Devices pair with a link or a 17-word phrase, and every change travels end to end encrypted through a relay you run. No accounts and no iCloud, and the relay never sees your application data in plaintext.

- **MLS groups.** Devices form one MLS group (RFC 9420, through OpenMLS). The relay stores encrypted MLS messages plus the KeyPackages, cursors, hashes, and timestamps it needs to deliver and expire them.
- **Verified pairing.** Both devices show a safety code derived from their fingerprints and the group ID, and the inviter approves it before anything links.
- **Local first.** Edits save on the device before upload, stay editable offline, and catch up from the relay's ordered log on the next sync.
- **Device management.** Any linked device can invite another or remove a lost one. A removed device keeps its data but reads no later changes.
- **Your own records.** The built-in model replicates tasks. The [host journal API](docs/API.md#host-journal-and-blob-api) carries an application's own records instead, and a separate blob API transfers encrypted images and data through relays that enable the blob lane.
- **No Rust toolchain.** The package links a prebuilt OpenMLS XCFramework that SwiftPM downloads and verifies by checksum.

The engine is under active development and has not been independently audited. Read the [limits](docs/LIMITS.md) and the [threat model](docs/THREAT-MODEL.md) before you use it with sensitive data.

## Install

Requires Swift 6 and iOS 18 or macOS 14 or later.

In Xcode, choose **File > Add Package Dependencies**, enter `https://github.com/exddc/GotSync`, and add the `GotSync` product. In a `Package.swift`:

```swift
.package(url: "https://github.com/exddc/GotSync.git", from: "0.1.2")
```

GotSync speaks only protocol version 2. Upgrading from version 1 clears existing links and keeps local tasks, so every device must pair again. Deploy the relay before the clients; [compatibility](docs/COMPATIBILITY.md#breaking-cutover-from-version-1) covers the cutover.

## Run a Relay

The engine needs a relay. Install [uv](https://docs.astral.sh/uv/getting-started/installation/) and Python 3.11 or later, then clone this repository and start one on your Mac from its root:

```sh
git clone https://github.com/exddc/GotSync.git
cd GotSync
scripts/uv.sh gotsync-server
```

The relay listens on loopback: pairing on `ws://127.0.0.1:8765/v2/pairing` and delivery on `http://127.0.0.1:8767/v2/mls`. The iOS Simulator reaches it at `127.0.0.1`; a physical device needs a deployed TLS endpoint. `scripts/uv.sh` installs the locked Python dependencies into a cache outside the repository. The [server README](server/README.md) covers Docker, ports, persistence, TLS, and [deploying a public relay](server/README.md#deploy-a-public-relay). This repository does not provide a hosted relay.

## Usage

Create the engine on the main actor with your endpoints, a storage directory, and a Keychain service of your own:

```swift
import Foundation
import GotSync

@MainActor
func makeEngine(storageDirectory: URL) throws -> SyncEngine {
    let configuration = try SyncConfiguration(
        relayURL: URL(string: "wss://sync.example.com/v2/pairing")!,
        mailboxURL: URL(string: "https://sync.example.com/v2/mls")!,
        storageDirectory: storageDirectory,
        invitationURLScheme: "example-app-sync"
    )
    return SyncEngine(
        configuration: configuration,
        secretStore: KeychainStore(service: "com.example.app.sync")
    )
}
```

`mailboxURL` is the MLS delivery endpoint, and its path must be exactly `/v2/mls`. The path of `relayURL` must be exactly `/v2/pairing`, and the engine opens that WebSocket only while pairing. For a ten-member group, pass a `groupProfile` as [the API docs](docs/API.md#group-profiles-and-member-limits) show. Production policy requires `wss://` and `https://` endpoints in every build. To use the local relay from the previous section, pass its endpoints and opt in to plaintext on loopback:

```swift
let configuration = try SyncConfiguration(
    relayURL: URL(string: "ws://127.0.0.1:8765/v2/pairing")!,
    mailboxURL: URL(string: "http://127.0.0.1:8767/v2/mls")!,
    storageDirectory: storageDirectory,
    invitationURLScheme: "example-app-sync",
    endpointPolicy: .localDevelopment
)
```

To link two devices:

1. Observe `engine.states()`, an `AsyncStream<SyncState>`.
2. Call `createPrivateSync()` on the first device and share its invitation link or phrase.
3. Call `joinPrivateSync(url:)` or `joinPrivateSync(phrase:)` on the second device.
4. Compare the safety codes on both screens, then call `approveSafetyCode()` on the inviting device within 10 minutes.

After that, change tasks with `addTask(title:)`, `toggleTask(_:)`, and `deleteTasks(ids:)`. Forward `applicationDidBecomeActive()` and `applicationDidEnterBackground()`, and call `await engine.stop()` before you dispose of the engine. Invite more devices with `inviteToGroup()`, remove one from `SyncState.linkedDevices` with `removeDevice(_:)`, or leave with `unlinkAndKeepTasks()`.

See [the public API](docs/API.md) for every type, error, and lifecycle rule, and [the protocol](docs/PROTOCOL.md) for how pairing and delivery work.

## Development

Install Xcode with Swift 6 and uv. Then run the relay tests and the package's Swift tests against a real relay on loopback:

```sh
scripts/uv.sh pytest server/tests -q
scripts/test-integration.sh
```

SwiftPM uses the pinned MLS binary. Only when you change `mls/`, install [rustup](https://rustup.rs) and rebuild it with `scripts/build-mls.sh`.

To try the demo, start the relay and open `Examples/AccountlessSync/AccountlessSync.xcodeproj`. Run the `AccountlessSync` scheme on two iPhone simulators, choose **Create link** on one and **Join link** on the other, then use **Manage sync** to invite more. Debug builds connect to the relay on your Mac; physical devices need endpoints they can reach.

[CONTRIBUTING.md](CONTRIBUTING.md) lists every test suite, what CI runs, and how to publish a new MLS binary.

## Contributing

Issues and pull requests are welcome. Review of the MLS integration and pairing construction is the most useful help right now; the [red-team findings](docs/SECURITY-RED-TEAM.md) show what has been checked so far.

## License

MIT. See [LICENSE](LICENSE).
