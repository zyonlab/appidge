import Foundation
import Security
import Core
import AppFeature

/// Looks up who signed the apps that go online, at most once an hour each and off the main thread.
@MainActor
final class SignerInspector {
    static let shared = SignerInspector()
    private static let interval: TimeInterval = 3600, cap = 2000
    private var checkedAt: [ProcessID: Date] = [:]

    func note(_ entries: [ConnectionLogEntry], in store: Store, now: Date = Date()) {
        for entry in entries where now.timeIntervalSince(checkedAt[entry.processID] ?? .distantPast) >= Self.interval {
            let app = entry.processID, state = store.state
            guard let path = state.catalog[app]?.executablePath ?? state.processes[app]?.executablePath, !path.isEmpty else { continue }
            if checkedAt.count >= Self.cap { checkedAt = [:] }
            checkedAt[app] = now
            let name = entry.processDisplayName
            Task {
                guard let signer = await Task.detached(priority: .utility, operation: { Self.signer(at: path) }).value else { return }
                store.noteSigner(signer, path: path, app: app, name: name)
            }
        }
    }

    /// Nil when the file can't be read. Reads the signature only; it doesn't hash the whole file.
    nonisolated static func signer(at path: String) -> AppSigner? {
        var code: SecStaticCode?
        guard SecStaticCodeCreateWithPath(URL(fileURLWithPath: path) as CFURL, [], &code) == errSecSuccess, let code else { return nil }
        var details: CFDictionary?
        guard SecCodeCopySigningInformation(code, SecCSFlags(rawValue: kSecCSSigningInformation), &details) == errSecSuccess,
              let info = details as? [String: Any] else { return nil }
        if let team = info[kSecCodeInfoTeamIdentifier as String] as? String, !team.isEmpty { return .developer(team: team) }
        // Built into macOS, or shipped by Apple outside it (Xcode, Safari).
        if info[kSecCodeInfoPlatformIdentifier as String] != nil { return .apple }
        var requirement: SecRequirement?
        SecRequirementCreateWithString("anchor apple" as CFString, [], &requirement)
        let light = SecCSFlags(rawValue: kSecCSDoNotValidateExecutable | kSecCSDoNotValidateResources)
        if let requirement, SecStaticCodeCheckValidity(code, light, requirement) == errSecSuccess { return .apple }
        return .unidentified
    }
}
