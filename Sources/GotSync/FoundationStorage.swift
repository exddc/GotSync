import Foundation
import Security

/// Sync files use the same class as the MLS state key: readable after first
/// unlock, so background receive can persist while the device is locked, and
/// excluded from backups, so they never leave this device.
enum ProtectedStorage {
    static var directoryAttributes: [FileAttributeKey: Any] {
        var attributes: [FileAttributeKey: Any] = [.posixPermissions: 0o700]
        #if os(iOS)
        attributes[.protectionKey] = FileProtectionType.completeUntilFirstUserAuthentication
        #endif
        return attributes
    }

    static var fileAttributes: [FileAttributeKey: Any] {
        var attributes: [FileAttributeKey: Any] = [.posixPermissions: 0o600]
        #if os(iOS)
        attributes[.protectionKey] = FileProtectionType.completeUntilFirstUserAuthentication
        #endif
        return attributes
    }

    static func write(_ data: Data, to url: URL) throws {
        var options: Data.WritingOptions = .atomic
        #if os(iOS)
        options.insert(.completeFileProtectionUntilFirstUserAuthentication)
        #endif
        try data.write(to: url, options: options)
        try FileManager.default.setAttributes(fileAttributes, ofItemAtPath: url.path)
        var excluded = URLResourceValues()
        excluded.isExcludedFromBackup = true
        var target = url
        try target.setResourceValues(excluded)
    }

    /// Whether `error` means that the device is locked, so the same access can
    /// succeed later. Data protection refuses a file with `EPERM`, which macOS
    /// also uses for permanent sandbox refusals.
    static func isLocked(_ error: any Error) -> Bool {
        if case KeychainError.unexpectedStatus(errSecInteractionNotAllowed) = error { return true }
        #if os(iOS)
        var current: NSError? = error as NSError
        while let candidate = current {
            if candidate.domain == NSPOSIXErrorDomain, candidate.code == Int(EPERM) { return true }
            current = candidate.userInfo[NSUnderlyingErrorKey] as? NSError
        }
        #endif
        return false
    }
}
