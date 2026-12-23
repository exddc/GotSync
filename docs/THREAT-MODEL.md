# Threat model

This document is for consumers assessing GotSync and operators deploying its
relay. It describes the implemented task-sync model of protocol version 2, which
runs on MLS (RFC 9420) through OpenMLS, rather than a security certification. See PROTOCOL.md for formats and SECURITY-RED-TEAM.md for findings.

## Assets and trust boundaries

Device-local storage contains task plaintext and replication history. The
injected `SecretStore` holds the device identity and the key that encrypts the
local MLS state. The MLS state itself, including signing keys and epoch
secrets, lives in an AES-GCM-encrypted SQLite file under the storage
directory. The production Keychain implementation disables synchronisation,
binds every item to this device, and separates consumers by an explicitly
supplied service name. In-memory test stores provide no production protection.

The MLS state keys and the install device ID use
`AfterFirstUnlockThisDeviceOnly`. The ID is a random replica identifier, not
key material. This lets a background sync open the MLS state while the device
is locked, after the first unlock since boot. The MLS
database, the replication checkpoint, and the task replica match it: they use
`completeUntilFirstUserAuthentication` protection and are excluded from
backups. A background cycle on a locked device can therefore persist received
tasks and acknowledge them.

The trade-off is that someone with code execution on a locked device, after
that first unlock, can read the task plaintext, the install device ID, the
state key, and the MLS state. `complete` protection would keep the tasks unreadable until the next
unlock, but it would also stop locked receive from persisting anything.
Excluding the files from backups means a backup restored to another device
contains no tasks or link; the tasks return only by pairing with a device that
still has them.

The relay serves only the `/v2/pairing` WebSocket room and the `/v2/mls`
delivery log; it stores no version 1 mailbox data. It receives MLS ciphertext,
commits, Welcome messages, KeyPackages, writer-token hashes, cursors, and
epochs. It also observes IP addresses,
timing, sizes, group IDs, and co-membership in pairing rooms. It sees the
pairing token when the inviter fetches a KeyPackage, but not the invitation
secret it is derived from. The server has no application decryption keys. Its
SQLite database and backups still need access controls and encrypted storage.
The relay deletes stored records on the schedule in the
[server README](../server/README.md#retention). Anyone who knows a group ID can
learn whether the relay still holds that group, because requests for a deleted
group return `historyExpired` instead of `unauthorized`.

A group has up to ten devices; its group profile sets the limit, and a group
without one has up to eight. Every member can read and edit all tasks and
invite additional members. There is no administrator role or privacy boundary
between members. TLS protects transport between a device and the deployment;
MLS protects message contents from the relay.

## Adversaries considered

MLS authenticates every commit and application message to a group member and
rejects modified, replayed, and non-member messages. The engine skips a
rejected application message and keeps syncing. It stops at a commit it cannot
verify and reports the blocked log instead of skipping it. An active relay can
delay, reorder, drop, or replay traffic and withhold the log, but cannot create
valid task changes without device secrets. Receivers persist task changes
before acknowledging MLS delivery.

A one-time random invitation authorizes a join attempt. The invitation URL
binds the group ID and the inviter's MLS fingerprint; a joiner using the phrase
learns them from an offer sealed under a key derived from the invitation
secret. The joiner's KeyPackage reference and fingerprint return under a second
derived key. The inviter rejects a KeyPackage whose hash or signing key does not
match, and the joiner rejects a Welcome that the expected inviter did not sign.
Both devices show a safety code over the group ID, both fingerprints, and a
nonce from each device; the inviter adds the joiner only after approval. The
joiner commits to its KeyPackage, fingerprint, and nonce before it learns the
inviter's nonce, and the inviter accepts one commitment per invitation. Someone
holding the invitation therefore cannot search offline for a KeyPackage whose
code matches the real joiner's code. Each attempt matches with probability
10⁻⁶ and costs a visible pairing attempt. The code still cannot defeat an
attacker who holds the invitation and wins the race to respond, but then the
real joiner shows a different value. The inviter's approval wait ends after 10
minutes, before the relay discards the KeyPackage.

A group profile names the application, payload schema, and member limit of a
group. It lives in the authenticated MLS group context and cannot change after
creation. Profiled pairings carry the descriptor in sealed frames and bind it
into the commitment and the safety code, so devices configured for different
applications, schemas, or limits refuse each other before anything is
published or approved, and a holder of the invitation who rewrites the
descriptor breaks the commitment or the code. A profile is not a secret and
grants nothing: it stops accidental cross-application pairing and silent
downgrades, not an attacker who holds a valid invitation for the right
profile. The relay neither sees nor enforces profiles; it caps every group at
ten writers.

## Removal and leave

Any member can remove another device with an MLS Remove commit. The commit
starts a new epoch whose secrets the removed leaf cannot derive, so a removed
or stolen device fails to decrypt later application messages even with a full
copy of its MLS state. The relay revokes the removed device's writer token in
the same step: it refuses its appends at once and serves its reads only up to
the removal commit, for at most 24 hours or until the device acknowledges that
commit. Removal requests are saved before they are sent and are retried until
they succeed.

Leaving publishes an MLS proposal that removes this device, and the next member
to sync commits it. The relay revokes the leaving device when the proposal
arrives. Until then the departure journal keeps the old MLS state and key on
the device, so an offline leave is completed later rather than lost. A device
that learns it was removed erases its MLS state. An added member that never
sends a message is removed after 15 minutes, so a joiner that cancels does not
leave a hidden member behind.

These mechanisms have limits:

- A compromised member defeats confidentiality for the whole group, since
  every member reads every message.
- There is no administrator. Any member, including a thief using an unlocked
  stolen device, can remove any other member. Whoever commits first wins.
- Removal and leave do not delete tasks the device already received, and
  cannot wipe a device remotely.
- A device that never comes online again stays a member until someone
  removes it. Its missing acknowledgements keep the relay from pruning the
  log until entries reach the 90-day retention limit, and the log can fill
  up after 10,000 entries or 16 MiB before then.
- A leaving device keeps its old MLS state and key in the departure journal
  until the relay accepts its proposal. If the device is stolen before the
  proposal reaches the relay, the other members do not know it left, and the
  thief can read new messages until a member removes the device.
- For up to 24 hours after removal, a removed device can still fetch log
  entries from before its removal that it had not acknowledged, and decrypt
  them with its retained state. These are messages it was entitled to read
  while it was a member.
- The relay trusts the `removeWriter` field of a commit entry and does not
  parse MLS. A member can revoke another member's relay access with an entry
  whose MLS content does not remove it.

## Forward secrecy and key updates

The group uses OpenMLS with `max_past_epochs(0)`. A device's state, taken after
an epoch change, cannot decrypt application messages from earlier epochs, and
the per-sender ratchet deletes each message key once it is used. Ciphertext
the relay retains from earlier epochs is therefore safe from a later state
compromise. This does not cover plaintext: the task replica on each device
holds every task it has received.

Epochs change only on membership commits. Members do not send periodic Update
commits, so state copied from a device without its removal keeps decrypting
new messages until the next Add or Remove. Removing the device ends this.

## Unresolved limits

Pairing frames on the relay WebSocket use ChaCha20-Poly1305 with keys derived
from the invitation secret through HKDF-SHA256. They carry only the group ID,
fingerprints, nonces, a commitment, and a KeyPackage reference. MLS secures
everything after the Welcome. This pairing composition and the MLS integration
have not received an independent review.

The relay can deny service. The delivery service accepts any opaque payload
from a current writer as a commit, so the relay itself, or a member, can
append a commit that no client can verify. Every client then stops at that
entry and reports `SyncError.syncHistoryBlocked` until its device pairs again.
The relay enforces per-source connection and request rate limits, per-source
concurrency limits, and optional deployment admission by network allowlist or
proxy-injected token. These bound what one address or IPv6 `/64` can consume,
but anonymous clients spread across many addresses can still exhaust capacity
despite bounded rooms, request bodies, group and package quotas, and delivery logs.
Operators remain responsible for the TLS proxy, trusted-proxy configuration,
perimeter rate limits and DDoS protection, firewalling the relay ports, backup
policy, and deployment monitoring. See the relay README for the perimeter
checklist.

## Hosting

A relay host often runs more than the relay: the TLS proxy, a container
platform that controls Docker with root privileges, or unrelated
applications. An attacker who compromises any of them, or the hosting
provider, gains the position of the malicious relay described above. That
position yields ciphertext, group IDs, IP addresses, timing, and sizes, and
allows denial of service. The TLS proxy also sees pairing frames after TLS
ends; those frames stay encrypted under keys derived from the invitation
secret. MLS keeps task contents out of reach.

The [example deployment](../server/README.md#deploy-a-public-relay) keeps
requests on the relay routes out of the proxy access log and keeps no backups.
The relay keeps client addresses only in memory for rate limiting.

## Delivery and loss

The engine receives while its application is active and, on iOS, during
background refreshes. Background receive and send are best effort; iOS
suspension and force-quit can prevent delivery until the next launch.
An edit that never reaches another replica or the delivery log can be lost with
its source device. The relay prunes log entries once every current member has
acknowledged them, and deletes them after 90 days in any case. A device offline
for longer misses those entries and must pair again; it reports
`SyncError.syncHistoryExpired`. There is no recovery if every copy of a group's
secrets and data is lost.
