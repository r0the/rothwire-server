import CryptoKit
import Foundation

/// WireGuard key helpers. WireGuard uses Curve25519 keys in base64 form.
/// Generating keys with CryptoKit keeps the app independent of the `wg` binary
/// for key generation; `wg` is only needed to apply configurations.
public enum WireGuardKey {
    /// 32 random bytes, clamped like `wg genkey` does.
    public static func generatePrivateKey() -> String {
        var bytes = [UInt8](repeating: 0, count: 32)
        for i in 0..<32 {
            bytes[i] = UInt8.random(in: 0...255)
        }
        bytes[0] &= 248
        bytes[31] &= 127
        bytes[31] |= 64
        return Data(bytes).base64EncodedString()
    }

    /// A preshared key is 32 unclamped random bytes.
    public static func generatePresharedKey() -> String {
        var bytes = [UInt8](repeating: 0, count: 32)
        for i in 0..<32 {
            bytes[i] = UInt8.random(in: 0...255)
        }
        return Data(bytes).base64EncodedString()
    }

    public static func publicKey(fromPrivateKey base64: String) -> String? {
        guard let data = Data(base64Encoded: base64), data.count == 32 else { return nil }
        guard let key = try? Curve25519.KeyAgreement.PrivateKey(rawRepresentation: data) else {
            return nil
        }
        return key.publicKey.rawRepresentation.base64EncodedString()
    }

    public static func isValidKey(_ base64: String) -> Bool {
        guard let data = Data(base64Encoded: base64) else { return false }
        return data.count == 32
    }

    public static func isValidPrivateKey(_ base64: String) -> Bool {
        guard let data = Data(base64Encoded: base64), data.count == 32 else { return false }
        return (try? Curve25519.KeyAgreement.PrivateKey(rawRepresentation: data)) != nil
    }
}
