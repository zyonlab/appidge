// Prints one Developer ID Application identity (certificate + private key) as base64 PKCS#12.
// The password comes from P12_PASSWORD. macOS asks the owner before it hands over the key; nothing is written to disk.
// Usage: P12_PASSWORD=… swift scripts/export-signing-identity.swift <certificate SHA-1> [keychain path]
import CryptoKit
import Foundation
import Security

func fail(_ message: String) -> Never {
    FileHandle.standardError.write(Data((message + "\n").utf8))
    exit(1)
}

func reason(_ status: OSStatus) -> String { SecCopyErrorMessageString(status, nil) as String? ?? "error \(status)" }

guard let password = ProcessInfo.processInfo.environment["P12_PASSWORD"], !password.isEmpty else { fail("P12_PASSWORD is empty") }
guard CommandLine.arguments.count >= 2 else { fail("usage: export-signing-identity.swift <certificate SHA-1> [keychain path]") }
let wanted = CommandLine.arguments[1].uppercased()

var query: [CFString: Any] = [kSecClass: kSecClassIdentity, kSecMatchLimit: kSecMatchLimitAll, kSecReturnRef: true]
if CommandLine.arguments.count > 2 {
    var keychain: SecKeychain?
    guard SecKeychainOpen(CommandLine.arguments[2], &keychain) == errSecSuccess, let keychain else { fail("can't open the keychain") }
    query[kSecMatchSearchList] = [keychain]
}
var found: CFTypeRef?
let status = SecItemCopyMatching(query as CFDictionary, &found)
guard status == errSecSuccess, let identities = found as? [SecIdentity] else { fail("no identities: \(reason(status))") }

let match = identities.first { identity in
    var certificate: SecCertificate?
    guard SecIdentityCopyCertificate(identity, &certificate) == errSecSuccess, let certificate else { return false }
    let digest = Insecure.SHA1.hash(data: SecCertificateCopyData(certificate) as Data)
    return digest.map { String(format: "%02X", $0) }.joined() == wanted
}
guard let match else { fail("the certificate was not found") }

let passphrase = password as CFString
var parameters = SecItemImportExportKeyParameters()
parameters.version = UInt32(SEC_KEY_IMPORT_EXPORT_PARAMS_VERSION)
parameters.passphrase = Unmanaged.passUnretained(passphrase)
var data: CFData?
let exported = withExtendedLifetime(passphrase) { SecItemExport(match, .formatPKCS12, [], &parameters, &data) }
guard exported == errSecSuccess, let data else { fail("macOS did not export the key: \(reason(exported))") }
print((data as Data).base64EncodedString())
