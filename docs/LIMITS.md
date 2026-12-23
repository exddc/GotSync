# Delivery, limits, and privacy

This page covers how GotSync delivers changes, the limits of a group and a replica, the security properties an application can rely on, and privacy text for applications that embed the library. The delivery, limits, and privacy text describe the built-in task model. Host journal groups have their own limits, listed in [the API docs](API.md#host-journal-and-blob-api), and the relay's optional blob lane keeps finished blob parts for 30 days; see the [server README](../server/README.md#encrypted-blob-parts-optional).

## Delivery

Edits save locally before transmission. Every group, from two members to its member limit, sends task changes as MLS application messages through the relay's ordered delivery log. While the application is active, the engine polls that log every two seconds by default; `setSyncInterval(_:)` changes the interval, and `applicationDidResignActive(syncInterval:)` slows polling for an app that stays resident while inactive. There are no inbound push notifications and no live socket for task changes. An iOS application that schedules background refresh also receives while it is suspended, at times the operating system picks: typically tens of minutes to several hours apart, and never after a force-quit, with Background App Refresh off, or in Low Power Mode. Background upload also depends on the execution time the operating system grants and retries on the next launch. See [push and background receive](PUSH-AND-BACKGROUND-RECEIVE.md) for the design.

## Group and replica limits

A group holds at most its profile's member limit at a time: ten at most, and eight for groups without a profile. Its task history holds edits from at most 128 devices over its lifetime, including removed devices, so devices can be replaced long after the group first fills. Once the history has no free slot, no further device can be linked to it; see [replica capacity](PROTOCOL.md#replica-capacity).

A replica holds at most 1,000 tasks including deleted ones, 10,000 retained changes, and changes from 128 origins over its lifetime. When valid changes from linked devices would exceed a limit, the engine keeps them on the device without showing them and reports `SyncError.replicaCapacityReached` instead of a completed sync. Pairing devices whose combined tasks exceed a limit links them and reports the same error.

## Failure recovery

If the relay serves a commit that this device cannot verify, sync stops at that point and the engine reports `SyncError.syncHistoryBlocked`. Local tasks stay editable; unlink and pair again to keep syncing. A device that stays offline longer than the relay keeps its unread updates reports `SyncError.syncHistoryExpired` and recovers the same way.

## Security limits

All linked devices share access to the group's tasks. A live invitation is an admission capability. The safety code protects against accidental pairing and key substitution, but does not recover the secrecy of a stolen invitation. There is no account recovery when every device is lost.

Removing a device stops it from reading later changes, but it keeps the tasks it already has and cannot be wiped remotely. Any member can remove any other member; there is no administrator. The MLS integration and the pairing-frame construction have not received an independent review, so do not describe this library as audited. Read the [threat model](THREAT-MODEL.md) and [red-team findings](SECURITY-RED-TEAM.md) before using it with sensitive data.

## Privacy

The relay stores only encrypted data and deletes it on a fixed schedule. The [server README](../server/README.md#retention) gives the full policy. Apps that use this library can show this text in their privacy policy:

> Your tasks are end-to-end encrypted on your devices. The sync service cannot read them. It keeps an encrypted update only until every linked device has received it, and for at most 90 days. If none of your devices connects for 90 days, the service deletes your sync group. Invitation data is deleted after 15 minutes at most, and records of removed devices after 24 hours.

Change the numbers if the relay runs with a different `--retention-days`. The relay cannot delete backups. Add "Server backups are deleted within 90 days." only if the operator enforces that.
