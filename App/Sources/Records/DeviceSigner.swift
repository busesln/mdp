import CryptoKit
import Foundation
import MDPEngine

/// Kayıt imzalayıcı: iPhone'da Secure Enclave P-256 anahtarı (dışarı çıkarılamaz).
///
/// Anahtar bloğu Keychain yerine uygulama klasöründe (Application Support) saklanır: ücretsiz Apple ID ile
/// Sideloadly her 7 günde yeniden imzaladığında takım kimliği/Keychain erişim grubu değişebilir; dosya ise
/// uygulama verisiyle birlikte kalır. Secure Enclave bloğu yalnız bu cihazın SE'sinde açılır — kopyalamak işe yaramaz.
/// Simülatörde SE yok: yazılımsal P-256 anahtarı (YALNIZ test).
final class DeviceSigner: RecordSigner, SignatureVerifier, @unchecked Sendable {
    enum Kind: String { case secureEnclave, software }

    let kind: Kind
    let publicKey: Data
    private let signFn: (Data) throws -> Data

    init() throws {
        let dir = try FileManager.default.url(for: .applicationSupportDirectory, in: .userDomainMask,
                                              appropriateFor: nil, create: true)
        var url = dir.appendingPathComponent("record-signing-key.bin")
        if SecureEnclave.isAvailable {
            let key: SecureEnclave.P256.Signing.PrivateKey
            if let blob = try? Data(contentsOf: url),
               let k = try? SecureEnclave.P256.Signing.PrivateKey(dataRepresentation: blob) {
                key = k
            } else {
                key = try SecureEnclave.P256.Signing.PrivateKey()
                try key.dataRepresentation.write(to: url, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
            }
            kind = .secureEnclave
            publicKey = key.publicKey.rawRepresentation
            signFn = { try key.signature(for: $0).derRepresentation }
        } else {
            url = dir.appendingPathComponent("record-signing-key-software.bin")
            let key: P256.Signing.PrivateKey
            if let raw = try? Data(contentsOf: url), let k = try? P256.Signing.PrivateKey(rawRepresentation: raw) {
                key = k
            } else {
                key = P256.Signing.PrivateKey()
                try key.rawRepresentation.write(to: url, options: .atomic)
            }
            kind = .software
            publicKey = key.publicKey.rawRepresentation
            signFn = { try key.signature(for: $0).derRepresentation }
        }
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try? url.setResourceValues(values)
    }

    func sign(_ digest: Data) throws -> Data { try signFn(digest) }

    func verify(signature: Data, digest: Data, publicKey: Data) -> Bool {
        guard let pk = try? P256.Signing.PublicKey(rawRepresentation: publicKey),
              let sig = try? P256.Signing.ECDSASignature(derRepresentation: signature) else { return false }
        return pk.isValidSignature(sig, for: digest)
    }

    /// Hızlı dosya hash'i (CryptoKit, donanım hızlandırmalı) — Engine'in saf Swift SHA-256'sı ile aynı sonuç.
    static func hashFile(at url: URL) throws -> (hex: String, bytes: Int) {
        let fh = try FileHandle(forReadingFrom: url)
        defer { try? fh.close() }
        var h = CryptoKit.SHA256()
        var total = 0
        while let chunk = try fh.read(upToCount: 4 << 20), !chunk.isEmpty {
            total += chunk.count
            h.update(data: chunk)
        }
        return (h.finalize().map { String(format: "%02x", $0) }.joined(), total)
    }
}
