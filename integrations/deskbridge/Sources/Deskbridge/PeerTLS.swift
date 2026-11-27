import Crypto
import Foundation
import Network
import Security
import X509

/// TLS for the link between the two Macs. Each Mac keeps its own key in
/// `~/.deskbridge`. The first time a certificate is seen, its fingerprint is
/// saved. A later connection with a different fingerprint is refused, so a
/// machine that merely shares the LAN cannot take the place of the other Mac.
enum PeerTLS {
    static func parameters() throws -> NWParameters {
        try mutualParameters { PeerTrust.allow($0) }
    }

    /// Accepts only this Mac's own certificate. Used by `TLSSelfTest`.
    static func selfTestParameters() throws -> NWParameters {
        let own = fingerprint(try material().certificateDER)
        return try mutualParameters { PeerTrust.leafFingerprint($0) == own }
    }

    private static func mutualParameters(
        verify: @escaping @Sendable (sec_trust_t) -> Bool
    ) throws -> NWParameters {
        let identity = try localIdentity()
        let tls = NWProtocolTLS.Options()
        sec_protocol_options_set_min_tls_protocol_version(tls.securityProtocolOptions, .TLSv12)
        sec_protocol_options_set_local_identity(tls.securityProtocolOptions, identity)
        sec_protocol_options_set_peer_authentication_required(tls.securityProtocolOptions, true)
        sec_protocol_options_set_verify_block(tls.securityProtocolOptions, { _, trust, complete in
            complete(verify(trust))
        }, DispatchQueue(label: "com.kabir.deskbridge.tls"))

        // Notice a Mac that went to sleep or left the network without hanging up.
        let tcp = NWProtocolTCP.Options()
        tcp.enableKeepalive = true
        tcp.keepaliveIdle = 10
        tcp.keepaliveInterval = 5
        tcp.keepaliveCount = 3
        let params = NWParameters(tls: tls, tcp: tcp)
        params.includePeerToPeer = true
        return params
    }

    static func localFingerprint() -> String? {
        guard let der = try? material().certificateDER else { return nil }
        return fingerprint(der)
    }

    /// TLS for the phone control page. Authentication is handled by the HTTP
    /// layer's 256-bit enrollment token; the server still uses the same durable
    /// local identity as the pinned Mac-to-Mac link.
    static func controlServerParameters() throws -> NWParameters {
        let tls = NWProtocolTLS.Options()
        sec_protocol_options_set_min_tls_protocol_version(tls.securityProtocolOptions, .TLSv12)
        sec_protocol_options_set_local_identity(tls.securityProtocolOptions, try localIdentity())
        let params = NWParameters(tls: tls, tcp: NWProtocolTCP.Options())
        params.includePeerToPeer = true
        return params
    }

    // MARK: - Identity

    private static let identityLock = NSLock()
    private static var cachedIdentity: sec_identity_t?

    private static func localIdentity() throws -> sec_identity_t {
        identityLock.lock()
        defer { identityLock.unlock() }
        if let cachedIdentity { return cachedIdentity }
        let identity = try importIdentity(material())
        cachedIdentity = identity
        return identity
    }

    private struct Material {
        var certificatePEM: String
        var keyPEM: String
        var certificateDER: Data
    }

    private static func material() throws -> Material {
        if !FileManager.default.fileExists(atPath: Config.peerIdentityFile.path) {
            try writeNewIdentity()
        }
        let text = try String(contentsOf: Config.peerIdentityFile, encoding: .utf8)
        guard let keyStart = text.range(of: "-----BEGIN PRIVATE KEY-----") else {
            throw Failure("The peer identity file has no private key.")
        }
        let certificatePEM = String(text[..<keyStart.lowerBound])
        let keyPEM = String(text[keyStart.lowerBound...])
        let certificate = try Certificate(pemEncoded: certificatePEM)
        let der = Data(try certificate.serializeAsPEM().derBytes)
        return Material(certificatePEM: certificatePEM, keyPEM: keyPEM, certificateDER: der)
    }

    private static func writeNewIdentity() throws {
        let key = P256.Signing.PrivateKey()
        let signingKey = Certificate.PrivateKey(key)
        let host = Host.current().localizedName ?? "mac"
        let name = try DistinguishedName {
            CommonName("Deskbridge \(Config.side.rawValue) \(host)")
        }
        let certificate = try Certificate(
            version: .v3,
            serialNumber: Certificate.SerialNumber(),
            publicKey: signingKey.publicKey,
            notValidBefore: Date(),
            notValidAfter: Date().addingTimeInterval(60 * 60 * 24 * 365 * 10),
            issuer: name,
            subject: name,
            signatureAlgorithm: .ecdsaWithSHA256,
            extensions: Certificate.Extensions(),
            issuerPrivateKey: signingKey
        )
        let pem = try certificate.serializeAsPEM().pemString + "\n" + signingKey.serializeAsPEM().pemString + "\n"
        try FileManager.default.createDirectory(at: Config.supportDirectory, withIntermediateDirectories: true)
        try Data(pem.utf8).write(to: Config.peerIdentityFile, options: .atomic)
        try FileManager.default.setAttributes(
            [.posixPermissions: 0o600],
            ofItemAtPath: Config.peerIdentityFile.path
        )
        log("created a TLS identity for this Mac")
    }

    /// Network.framework wants a `SecIdentity`. It is built in memory from the
    /// saved key and certificate, so nothing goes through the keychain. Adding the
    /// key to the keychain failed on the work Mac with errSecParam (-50), and a
    /// PKCS#12 import returned no identity for this key.
    private static func importIdentity(_ material: Material) throws -> sec_identity_t {
        let privateKey = try P256.Signing.PrivateKey(pemRepresentation: material.keyPEM)
        var keyError: Unmanaged<CFError>?
        guard let key = SecKeyCreateWithData(
            privateKey.x963Representation as CFData,
            [
                kSecAttrKeyType as String: kSecAttrKeyTypeECSECPrimeRandom,
                kSecAttrKeyClass as String: kSecAttrKeyClassPrivate,
                kSecAttrKeySizeInBits as String: 256
            ] as CFDictionary,
            &keyError
        ) else {
            throw Failure("Could not read the TLS private key\(keyError.map { ": \($0.takeRetainedValue().localizedDescription)" } ?? "").")
        }
        guard let certificate = SecCertificateCreateWithData(nil, material.certificateDER as CFData) else {
            throw Failure("Could not read the TLS certificate.")
        }
        // Returns nil if the key does not belong to the certificate.
        guard let identity = SecIdentityCreate(nil, certificate, key),
              let wrapped = sec_identity_create(identity) else {
            throw Failure("Could not build the TLS identity.")
        }
        return wrapped
    }

    fileprivate static func fingerprint(_ der: Data) -> String {
        SHA256.hash(data: der).map { String(format: "%02x", $0) }.joined()
    }
}

enum PeerTrust {
    private static let lock = NSLock()

    static var pinned: String? {
        lock.lock()
        defer { lock.unlock() }
        guard let text = try? String(contentsOf: Config.peerFingerprintFile, encoding: .utf8) else { return nil }
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    static func leafFingerprint(_ trust: sec_trust_t) -> String? {
        let secTrust = sec_trust_copy_ref(trust).takeRetainedValue()
        guard let chain = SecTrustCopyCertificateChain(secTrust) as? [SecCertificate],
              let leaf = chain.first else { return nil }
        return PeerTLS.fingerprint(SecCertificateCopyData(leaf) as Data)
    }

    static func allow(_ trust: sec_trust_t) -> Bool {
        guard let fingerprint = leafFingerprint(trust) else {
            log("TLS handshake had no peer certificate")
            return false
        }
        return decide(fingerprint)
    }

    private static func decide(_ fingerprint: String) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        if let saved = try? String(contentsOf: Config.peerFingerprintFile, encoding: .utf8) {
            let trimmed = saved.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty {
                if trimmed == fingerprint { return true }
                log("refusing the other Mac: its certificate changed (\(fingerprint)). If you meant to replace that Mac, delete ~/.deskbridge/peer-fingerprint on both sides.")
                return false
            }
        }
        do {
            try FileManager.default.createDirectory(at: Config.supportDirectory, withIntermediateDirectories: true)
            try Data(fingerprint.utf8).write(to: Config.peerFingerprintFile, options: .atomic)
            try FileManager.default.setAttributes(
                [.posixPermissions: 0o600],
                ofItemAtPath: Config.peerFingerprintFile.path
            )
        } catch {
            log("could not save the other Mac's certificate fingerprint: \(error.localizedDescription)")
            return false
        }
        log("trusted the other Mac for the first time, certificate \(fingerprint)")
        return true
    }
}
