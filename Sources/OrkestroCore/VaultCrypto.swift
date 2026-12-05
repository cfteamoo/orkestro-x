import CArgon2
import Crypto
import Foundation

/// Vault field encryption, compatible with Orkestro.
///
/// Passwords are encrypted with AES-256-GCM. The 32-byte key is either random and kept in a key file
/// (no master password), or derived from the master password with Argon2id and never stored.
public enum VaultCrypto {
    public static let keyLength = 32
    static let ivLength = 12
    /// The file keeps sentinel = encrypt(sentinelText); if it decrypts back, the key is right.
    public static let sentinelText = "orkestro-vault-ok"

    public struct KdfParams: Equatable, Sendable {
        public var memoryCost: Int
        public var timeCost: Int
        public var parallelism: Int
        /// base64 salt.
        public var salt: String

        public init(memoryCost: Int, timeCost: Int, parallelism: Int, salt: String) {
            self.memoryCost = memoryCost
            self.timeCost = timeCost
            self.parallelism = parallelism
            self.salt = salt
        }

        /// 19 MiB, 2 passes, 1 lane (OWASP recommendation for Argon2id) — Orkestro's defaults.
        public static func new() -> KdfParams {
            KdfParams(memoryCost: 19456, timeCost: 2, parallelism: 1, salt: randomBytes(16).base64EncodedString())
        }

        public init?(json: JSONValue?) {
            guard let j = json, let m = j["memoryCost"]?.intValue, let t = j["timeCost"]?.intValue,
                let p = j["parallelism"]?.intValue, let s = j["salt"]?.stringValue
            else { return nil }
            self.init(memoryCost: m, timeCost: t, parallelism: p, salt: s)
        }

        /// Parameters come from files (the vault, a shared file) and go into C code as unsigned
        /// numbers: only what a real file can hold is accepted. Memory 8 MiB – 1 GiB, 1–10 passes,
        /// 1–8 lanes, a salt of at least 8 bytes (Argon2's own minimum).
        public var isValid: Bool {
            guard (8 * 1024...1024 * 1024).contains(memoryCost), (1...10).contains(timeCost), (1...8).contains(parallelism),
                  let s = Data(base64Encoded: salt)
            else { return false }
            return s.count >= 8 && s.count <= 1024
        }

        public var json: JSONValue {
            .object([
                "memoryCost": .number(Double(memoryCost)), "timeCost": .number(Double(timeCost)),
                "parallelism": .number(Double(parallelism)), "salt": .string(salt)
            ])
        }
    }

    public enum CryptoError: Error, Equatable {
        case badKeyLength
        case badData
        case kdfFailed(Int32)
    }

    public static func randomBytes(_ n: Int) -> Data {
        var g = SystemRandomNumberGenerator()
        return Data((0..<n).map { _ in UInt8.random(in: 0...255, using: &g) })
    }

    public static func newKey() -> Data { randomBytes(keyLength) }

    /// Argon2id, raw 32-byte output (same as @node-rs/argon2 hashRaw in Orkestro).
    public static func deriveKey(password: String, params: KdfParams) throws -> Data {
        guard params.isValid, let salt = Data(base64Encoded: params.salt) else { throw CryptoError.badData }
        let pwd = Array(password.utf8)
        let saltBytes = Array(salt)
        var out = [UInt8](repeating: 0, count: keyLength)
        let rc = pwd.withUnsafeBufferPointer { p in
            saltBytes.withUnsafeBufferPointer { s in
                out.withUnsafeMutableBufferPointer { o in
                    argon2id_hash_raw(
                        UInt32(params.timeCost), UInt32(params.memoryCost), UInt32(params.parallelism),
                        p.baseAddress, p.count, s.baseAddress, s.count, o.baseAddress, o.count)
                }
            }
        }
        guard rc == 0 else { throw CryptoError.kdfFailed(rc) }
        return Data(out)
    }

    public static func encrypt(_ plaintext: String, key: Data) throws -> Secret {
        guard key.count == keyLength else { throw CryptoError.badKeyLength }
        let nonce = try AES.GCM.Nonce(data: randomBytes(ivLength))
        let box = try AES.GCM.seal(Data(plaintext.utf8), using: SymmetricKey(data: key), nonce: nonce)
        return Secret(
            ct: box.ciphertext.base64EncodedString(),
            iv: Data(nonce).base64EncodedString(),
            tag: box.tag.base64EncodedString())
    }

    public static func decrypt(_ secret: Secret, key: Data) throws -> String {
        guard key.count == keyLength else { throw CryptoError.badKeyLength }
        guard let ct = Data(base64Encoded: secret.ct), let iv = Data(base64Encoded: secret.iv),
            let tag = Data(base64Encoded: secret.tag)
        else { throw CryptoError.badData }
        let box = try AES.GCM.SealedBox(nonce: AES.GCM.Nonce(data: iv), ciphertext: ct, tag: tag)
        let pt = try AES.GCM.open(box, using: SymmetricKey(data: key))
        guard let s = String(data: pt, encoding: .utf8) else { throw CryptoError.badData }
        return s
    }

    public static func makeSentinel(key: Data) throws -> Secret { try encrypt(sentinelText, key: key) }

    public static func checkKey(_ sentinel: Secret, key: Data) -> Bool {
        (try? decrypt(sentinel, key: key)) == sentinelText
    }
}
