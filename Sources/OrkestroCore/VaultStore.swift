import Foundation

/// Where Orkestro keeps its files (0.90: the folders lost the X with the app's name).
public struct VaultPaths: Sendable {
    /// ~/Documents/Orkestro/Connections.orkestro
    public var vault: URL
    /// ~/Documents/Orkestro/Backups — the standard backup folder (Settings can choose another:
    /// VaultStore.backupDir is where backups really go).
    public var backupDir: URL
    /// ~/Library/Application Support/Orkestro/vault.key — the key of a file without a password
    /// (up to 0.60, and Orkestro's files). Since 0.61 every file has a password; this one is
    /// read to open an older file and removed once that file has its password.
    public var keyFile: URL
    /// ~/Library/Application Support/Orkestro/master.key — this Mac's copy of the password's
    /// key ("Remember the password on this Mac"), so that the password is not asked at a start.
    public var rememberedFile: URL
    /// App version that last opened the vault.
    public var versionFile: URL
    /// ~/Library/Application Support/Orkestro/master.password — this Mac's copy of the
    /// default password (DefaultPassword), beside the copy of its key: the text file among the
    /// backups is written again from it. It is there only while the default password is in use.
    public var localPasswordFile: URL { rememberedFile.deletingLastPathComponent().appendingPathComponent("master.password") }

    public init(vault: URL, backupDir: URL, keyFile: URL, versionFile: URL, rememberedFile: URL? = nil) {
        self.vault = vault
        self.backupDir = backupDir
        self.keyFile = keyFile
        self.versionFile = versionFile
        self.rememberedFile = rememberedFile ?? keyFile.deletingLastPathComponent().appendingPathComponent("master.key")
    }

    public init(documents: URL, support: URL) {
        self.init(
            vault: documents.appendingPathComponent("Connections.orkestro"),
            backupDir: documents.appendingPathComponent("Backups"),
            keyFile: support.appendingPathComponent("vault.key"),
            versionFile: support.appendingPathComponent("last-version"))
    }

    /// The app's own folders.
    public static func standard(home: URL = FileManager.default.homeDirectoryForCurrentUser) -> VaultPaths {
        VaultPaths(
            documents: home.appendingPathComponent("Documents/Orkestro"),
            support: home.appendingPathComponent("Library/Application Support/Orkestro"))
    }

    /// The Electron Orkestro Classic's own folders.
    public static func classic(home: URL = FileManager.default.homeDirectoryForCurrentUser) -> VaultPaths {
        VaultPaths(
            documents: home.appendingPathComponent("Documents/Orkestro Classic"),
            support: home.appendingPathComponent("Library/Application Support/Orkestro Classic"))
    }

    /// The folders with connections, backups and keys — this app's and Orkestro Classic's: what
    /// the helpers' sandboxes hide from them.
    public static func privateFolders(home: URL = FileManager.default.homeDirectoryForCurrentUser) -> [String] {
        [standard(home: home), classic(home: home)].flatMap {
            [$0.vault.deletingLastPathComponent().path, $0.keyFile.deletingLastPathComponent().path]
        }
    }
}

public enum VaultStatus: Equatable, Sendable { case locked, unlocked }

public enum VaultError: Error, Equatable {
    case wrongPassword
    case noKey
    case notOpen
    case locked
    case masterNotOn
    case invalidBackup
    /// A backup made with another key (another Mac, or before the master password was turned on).
    case backupOtherKey
    /// A backup locked by a password the app does not know: it is asked for (restoreBackup).
    case backupNeedsPassword
    /// Asked to save a password that the file's key does not open (see VaultStore.save).
    case secretOfAnotherKey
    case io(String)

    public var message: String {
        switch self {
        case .wrongPassword: return L.t("vault.wrongMaster")
        case .noKey: return L.t("vault.noKey")
        case .notOpen: return L.t("vault.notOpen")
        case .locked: return L.t("vault.locked")
        case .masterNotOn: return L.t("vault.masterNotOn")
        case .invalidBackup: return L.t("vault.damagedObject")
        case .backupOtherKey: return L.t("vault.backupOtherKey")
        case .backupNeedsPassword: return L.t("vault.backupNeedsPassword")
        case .secretOfAnotherKey: return L.t("vault.secretOfAnotherKey")
        case .io(let s): return s
        }
    }
}

public struct BackupInfo: Equatable, Sendable {
    public enum Kind: String, Sendable { case auto, manual, restore, update }
    /// Can it be opened here: as the file itself is (the open password, or a key file), with
    /// another password that will be asked for, not at all (made with another key), or the file
    /// is damaged.
    public enum Access: String, Sendable { case key, master, otherKey, damaged }
    public var name: String
    public var time: Date
    public var size: Int64
    public var kind: Kind
    public var version: String?
    /// Filled by listBackups(checkAccess: true); `.key` otherwise.
    public var access: Access = .key
}

/// Atomic write: a temp file next to the target, flushed to disk, then renamed over it.
public func writeAtomic(_ data: Data, to url: URL, permissions: Int? = nil) throws {
    let fm = FileManager.default
    try fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
    let tmp = url.deletingLastPathComponent()
        .appendingPathComponent(".\(url.lastPathComponent).\(ProcessInfo.processInfo.processIdentifier).\(UUID().uuidString.prefix(8)).tmp")
    guard fm.createFile(atPath: tmp.path, contents: nil, attributes: permissions.map { [.posixPermissions: $0] }) else {
        throw VaultError.io(L.t("vault.writeFailed"))
    }
    do {
        let h = try FileHandle(forWritingTo: tmp)
        try h.write(contentsOf: data)
        try h.synchronize()
        try h.close()
        if rename(tmp.path, url.path) != 0 { throw VaultError.io(String(cString: strerror(errno))) }
    } catch {
        try? fm.removeItem(at: tmp)
        throw error
    }
}

/// The connections file plus its key. Not thread-safe: use from one actor/queue.
public final class VaultStore {
    public let paths: VaultPaths
    public private(set) var file: VaultFile?
    private var key: Data?

    /// This computer's name, for the name of its password file among the backups.
    public var computerName: String

    public init(paths: VaultPaths, computerName: String? = nil) {
        self.paths = paths
        self.computerName = computerName ?? ProcessInfo.processInfo.hostName
    }

    /// The one default password of 0.61 – 0.68, the same for everybody. A file that still has
    /// it opens with it and is given a password of its own at once (DefaultPassword).
    public static let legacyDefaultPassword = "cloudforest"

    /// What became of this Mac's copy of the password's key when the file was opened.
    public enum Remembered: Equatable, Sendable {
        /// "Remember the password on this Mac" is off.
        case off
        /// The copy opened the file (or was written just now).
        case used
        /// There is no copy here: the password is asked for.
        case missing
        /// The copy is of another password: the password is asked for.
        case didNotFit
    }

    /// What setting a password of the user's own did (for the window shown after it).
    public struct OwnPasswordResult: Equatable, Sendable {
        /// The default password the file had: backups copied elsewhere earlier still open with it.
        public var previous: String?
        /// Backups that could not be re-encrypted. Above 0 the password file stays among the
        /// backups, so that those can still be opened.
        public var skipped: Int
    }

    public var status: VaultStatus { key == nil ? .locked : .unlocked }
    public var hasMasterPassword: Bool { file?.kdf != nil }
    public private(set) var remembered: Remembered = .off
    /// Why the file could not be given its default password at this start (for the log).
    public private(set) var passwordError: String?
    /// The open file is locked by a default password (known only once it is unlocked).
    public private(set) var usesDefaultPassword = false
    /// That default password (nil with the user's own, and with the old common one).
    public private(set) var defaultPasswordText: String?
    /// The user has set a password of their own.
    public var hasOwnPassword: Bool { file?.kdf != nil && !usesDefaultPassword }
    public var exists: Bool { FileManager.default.fileExists(atPath: paths.vault.path) }

    public var nodes: [Node] { file?.nodes ?? [] }
    public var settings: Settings { file?.settings ?? Settings() }

    /// Open the vault; a missing file is created (with a default password). The file unlocks
    /// right away with this Mac's copy of the key, with a password file among the backups, or
    /// with the old common password; a file with the user's own password and no copy of its key
    /// here stays locked until unlock(). A file of before 0.61 that has no password is opened
    /// with its key file. Whatever opened with a key file or the old common password is given a
    /// default password of its own.
    @discardableResult
    public func open() throws -> VaultStatus {
        if !exists {
            try createNew()
            return status
        }
        let data = try Data(contentsOf: paths.vault)
        file = try VaultFile.parse(data)
        key = nil
        usesDefaultPassword = false
        defaultPasswordText = nil
        remembered = .off
        passwordError = nil
        // Before 0.41 an imported .rdm left RDM's own copy of every password in the file, readable
        // without the key. It is removed here, from the file and from the backups made of it.
        if Rdm.scrubForeign(&file!.nodes) {
            try? write()
            scrubBackups()
        }
        var renew = false
        if file!.kdf == nil {
            if let k = readKeyFile(), VaultCrypto.checkKey(file!.sentinel, key: k) {
                key = k
            } else if let k = keptKey(for: file!.sentinel) {
                // The key file is not this file's key, but an earlier key kept beside it is
                // (the connections file was put back by hand, say): it becomes the key again.
                try writeKey(k)
                key = k
            } else {
                throw VaultError.noKey
            }
            renew = true
        } else {
            renew = autoUnlock()
        }
        if renew { giveDefaultPassword() }
        // Backups made in the standard folder while the chosen one was away come back to it;
        // the password file is looked at (gatherBackups ends with that).
        gatherBackups()
        return status
    }

    /// A default password of its own for a file opened with a key file or with the old common
    /// password. Should that fail (a backup that can't be rewritten, a full disk), the file is
    /// open all the same, as it was, and the next start tries again.
    /// The password is this Mac's copy when there is one: an attempt that failed half-way
    /// (see setPassword) is taken up again with the same password, not a new one.
    private func giveDefaultPassword() {
        do {
            _ = try setPassword(readLocalPassword() ?? DefaultPassword.generate(), isDefault: true, backupKeep: nil)
            passwordError = nil
        } catch {
            passwordError = (error as? VaultError)?.message ?? "\(error)"
        }
    }

    // Keys from passwords the app knows by itself (the default ones). Argon2 is slow on
    // purpose, and the list of backups asks for the same key again and again.
    private var derived: [String: Data] = [:]

    private func derive(_ password: String, _ kdf: VaultCrypto.KdfParams) -> Data? {
        let id = "\(kdf.salt)|\(kdf.memoryCost)|\(kdf.timeCost)|\(kdf.parallelism)|\(password)"
        if let k = derived[id] { return k }
        guard let k = try? VaultCrypto.deriveKey(password: password, params: kdf) else { return nil }
        derived[id] = k
        return k
    }

    private func readLocalPassword() -> String? { DefaultPassword.read(paths.localPasswordFile) }

    /// The default passwords found here: this Mac's copy, then the password files among the
    /// backups (this computer's and others'), each once.
    private func knownPasswords() -> [String] {
        var out: [String] = []
        if let p = readLocalPassword() { out.append(p) }
        for dir in backupDirs {
            let names = ((try? FileManager.default.contentsOfDirectory(atPath: dir.path)) ?? []).filter(DefaultPassword.isFileName).sorted()
            for name in names {
                if let p = DefaultPassword.read(dir.appendingPathComponent(name)), !out.contains(p) { out.append(p) }
            }
        }
        return Array(out.prefix(32))
    }

    /// The key of a file locked by a password, when one of the passwords the app knows by
    /// itself opens it: a default one, or the old common one.
    private func knownKey(_ sentinel: Secret, _ kdf: VaultCrypto.KdfParams) -> (key: Data, password: String)? {
        for p in knownPasswords() + [Self.legacyDefaultPassword] {
            if let k = derive(p, kdf), VaultCrypto.checkKey(sentinel, key: k) { return (k, p) }
        }
        return nil
    }

    /// Unlock without asking: with this Mac's copy of the key, and without a copy that fits,
    /// with a password the app knows by itself. Returns true when the file still has the old
    /// common password (it then gets a default password of its own).
    private func autoUnlock() -> Bool {
        guard let f = file, let kdf = f.kdf else { return false }
        if let k = Self.readKey(paths.rememberedFile) {
            if VaultCrypto.checkKey(f.sentinel, key: k) {
                key = k
                remembered = .used
                // Whose key is it: a default password's, or the user's own?
                if let p = knownPasswords().first(where: { derive($0, kdf) == k }) {
                    adoptDefault(p)
                } else if derive(Self.legacyDefaultPassword, kdf) == k {
                    usesDefaultPassword = true
                    return true
                }
                return false
            }
            remembered = f.settings.rememberMaster ? .didNotFit : .off
        } else {
            remembered = f.settings.rememberMaster ? .missing : .off
        }
        guard let found = knownKey(f.sentinel, kdf) else { return false }
        key = found.key
        usesDefaultPassword = true
        if found.password == Self.legacyDefaultPassword { return true }
        adoptDefault(found.password)
        return false
    }

    /// The open file's password is the default password `p`: this Mac keeps it and its key.
    private func adoptDefault(_ p: String) {
        usesDefaultPassword = true
        defaultPasswordText = p
        if readLocalPassword() != p {
            try? writeAtomic(Data(p.utf8), to: paths.localPasswordFile, permissions: 0o600)
        }
        syncRemembered()
    }

    /// Bring this Mac's copy of the key in line with the setting: written while it is on,
    /// removed while it is off. A default password is always remembered. Only with an unlocked
    /// file.
    private func syncRemembered() {
        guard let k = key, let f = file, f.kdf != nil else { return }
        if usesDefaultPassword || f.settings.rememberMaster {
            if Self.readKey(paths.rememberedFile) != k {
                try? writeAtomic(Data(k.base64EncodedString().utf8), to: paths.rememberedFile, permissions: 0o600)
            }
            remembered = .used
        } else {
            try? FileManager.default.removeItem(at: paths.rememberedFile)
            remembered = .off
        }
    }

    /// Settings → Security → "Remember the password on this Mac".
    public func setRemember(_ on: Bool) throws {
        try requireUnlocked()
        file!.settings.rememberMaster = on
        try write()
        syncRemembered()
    }

    /// `remember`: the checkbox of the password window (nil: as the setting says).
    public func unlock(password: String, remember: Bool? = nil) throws {
        guard let kdf = file?.kdf else { throw VaultError.masterNotOn }
        let k = try VaultCrypto.deriveKey(password: password, params: kdf)
        guard VaultCrypto.checkKey(file!.sentinel, key: k) else { throw VaultError.wrongPassword }
        key = k
        usesDefaultPassword = false
        defaultPasswordText = nil
        if password == Self.legacyDefaultPassword {
            // The old common password, typed: the file gets a default password of its own.
            usesDefaultPassword = true
            giveDefaultPassword()
        } else if DefaultPassword.looksGenerated(password) {
            // A default password read from its text file on another computer and typed here.
            adoptDefault(password)
        } else if let remember, remember != file!.settings.rememberMaster {
            file!.settings.rememberMaster = remember
            try? write()
        }
        syncRemembered()
        ensurePasswordFile()
    }

    public func lock() { if file?.kdf != nil { key = nil } }

    /// Is this the master password? (Asked again before an export of passwords.)
    public func isMasterPassword(_ password: String) -> Bool {
        guard let f = file, let kdf = f.kdf, let k = try? VaultCrypto.deriveKey(password: password, params: kdf) else { return false }
        return VaultCrypto.checkKey(f.sentinel, key: k)
    }

    /// Shortest master password accepted.
    public static let minMasterPassword = 4

    private func requireUnlocked() throws {
        guard file != nil else { throw VaultError.notOpen }
        guard key != nil else { throw VaultError.locked }
    }

    /// The saved passwords of `nodes`.
    private static func secrets(_ nodes: [Node]) -> [Secret] {
        nodes.flatMap { n in [n.password, Secret(json: n.raw["passphrase"])].compactMap { $0 } }
    }

    /// Every password that is new or changed must open with the file's key; otherwise nothing
    /// is written. (Up to 0.61 the app kept the connections it had read before a change of the
    /// password, and its next save put their passwords — of the earlier key — into the file,
    /// where nothing opens them any more.) A password that is in the file already is not
    /// looked at: a file that has a dead one must still be saved.
    public func save(nodes: [Node], settings: Settings? = nil) throws {
        try requireUnlocked()
        let have = Self.secrets(file!.nodes)
        for s in Self.secrets(nodes) where !have.contains(s) {
            guard (try? VaultCrypto.decrypt(s, key: key!)) != nil else { throw VaultError.secretOfAnotherKey }
        }
        file!.nodes = nodes
        if let settings { file!.settings = settings }
        try write()
    }

    public func save(settings: Settings) throws {
        guard file != nil else { throw VaultError.notOpen }
        file!.settings = settings
        try write()
    }

    public func encrypt(_ plaintext: String) throws -> Secret {
        try requireUnlocked()
        return try VaultCrypto.encrypt(plaintext, key: key!)
    }

    public func decrypt(_ secret: Secret) throws -> String {
        try requireUnlocked()
        return try VaultCrypto.decrypt(secret, key: key!)
    }

    // MARK: Trust

    public func trust() -> [TrustEntry] {
        guard let t = file?.trust, let k = key, let text = try? VaultCrypto.decrypt(t, key: k),
            let list = try? JSONValue.parse(text).arrayValue
        else { return [] }
        return list.compactMap(TrustEntry.init(json:))
    }

    public func save(trust entries: [TrustEntry]) throws {
        try requireUnlocked()
        file!.trust = entries.isEmpty
            ? nil : try VaultCrypto.encrypt(JSONValue.array(entries.map(\.json)).serialized(pretty: false), key: key!)
        try write()
    }

    // MARK: Backup folder

    // Settings → Security → Backups → Folder. Backups live in one folder: the chosen one, or
    // the standard one beside the connections file. While the chosen folder is not there (a
    // disk that is not plugged in, a network folder), backups go to the standard folder, so
    // that none is missed; once it is back, they are moved into it.

    private var backupFolderSetting: String {
        if let f = file { return f.settings.string("backupFolder") }
        // Before open() (the backup before a new version): read from the file as it is.
        guard let data = try? Data(contentsOf: paths.vault), let f = try? VaultFile.parse(data) else { return "" }
        return f.settings.string("backupFolder")
    }

    /// The folder chosen in Settings; nil: the standard one.
    public var chosenBackupDir: URL? {
        let s = backupFolderSetting
        return s.hasPrefix("/") ? URL(fileURLWithPath: s, isDirectory: true) : nil
    }

    static func usable(_ dir: URL) -> Bool {
        var isDir: ObjCBool = false
        return FileManager.default.fileExists(atPath: dir.path, isDirectory: &isDir) && isDir.boolValue
            && FileManager.default.isWritableFile(atPath: dir.path)
    }

    /// A folder is chosen and cannot be used right now.
    public var chosenBackupDirMissing: Bool { chosenBackupDir.map { !Self.usable($0) } ?? false }

    /// Where backups are written and listed now.
    public var backupDir: URL {
        if let c = chosenBackupDir, Self.usable(c) { return c }
        return paths.backupDir
    }

    /// Choose the backup folder (nil, or the standard folder itself: back to the standard one).
    /// The backups there are so far are moved into it.
    public func setBackupFolder(_ url: URL?) throws {
        guard file != nil else { throw VaultError.notOpen }
        let before = backupDir
        var value = ""
        if let url, url.standardizedFileURL.path != paths.backupDir.standardizedFileURL.path {
            guard Self.usable(url) else { throw VaultError.io(L.t("backup.folderNotWritable")) }
            value = url.standardizedFileURL.path
        }
        file!.settings.set("backupFolder", value)
        try write()
        gatherBackups(from: before)
    }

    /// Move the backups lying in the standard folder (and in `from`) into the backup folder of
    /// now. Only files named as our backups are touched; one whose name is already there
    /// stays where it is. Returns how many were moved.
    @discardableResult
    public func gatherBackups(from: URL? = nil) -> Int {
        let fm = FileManager.default
        let to = backupDir
        var moved = 0
        for src in [paths.backupDir] + (from.map { [$0] } ?? []) where src.standardizedFileURL.path != to.standardizedFileURL.path {
            guard let names = try? fm.contentsOfDirectory(atPath: src.path) else { continue }
            for name in names where Self.isBackupName(name) {
                if Self.moveFile(src.appendingPathComponent(name), into: to) { moved += 1 }
            }
            // The password files go where the backups go: once no backup is left here, they
            // move too (one that is there already, with the same password, is only removed).
            let left = ((try? fm.contentsOfDirectory(atPath: src.path)) ?? []).contains(where: Self.isBackupName)
            if !left {
                for name in names where DefaultPassword.isFileName(name) {
                    let a = src.appendingPathComponent(name), b = to.appendingPathComponent(name)
                    if !fm.fileExists(atPath: b.path) {
                        _ = Self.moveFile(a, into: to)
                    } else if DefaultPassword.read(a) == DefaultPassword.read(b) {
                        try? fm.removeItem(at: a)
                    }
                }
            }
        }
        ensurePasswordFile()
        return moved
    }

    /// Move a file into a folder; false when a file of that name is there already.
    private static func moveFile(_ a: URL, into dir: URL) -> Bool {
        let fm = FileManager.default
        let b = dir.appendingPathComponent(a.lastPathComponent)
        if fm.fileExists(atPath: b.path) { return false }
        try? fm.createDirectory(at: dir, withIntermediateDirectories: true)
        if (try? fm.moveItem(at: a, to: b)) != nil { return true }
        // Another disk, and the move did not copy by itself: copy, then remove.
        guard (try? fm.copyItem(at: a, to: b)) != nil else { return false }
        try? fm.removeItem(at: a)
        return true
    }

    /// Does the folder hold backups already? (Choosing such a folder is warned about: "keep the
    /// last N" counts them with one's own.)
    public func hasBackups(in folder: URL) -> Bool {
        ((try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []).contains(where: Self.isBackupName)
    }

    // MARK: Password file

    /// The default password as a text file among the backups — "Connections-password-<computer>
    /// .txt", holding the password and nothing else. Looked at when the file is opened and
    /// before every backup: written when it is missing or holds something else, and other
    /// password files with the same password (left from an earlier name of this computer)
    /// removed. Files with other passwords are not touched. Nothing with the user's own
    /// password.
    public func ensurePasswordFile() {
        guard key != nil, usesDefaultPassword, let pw = defaultPasswordText else { return }
        writePasswordFile(pw)
    }

    /// Write `pw` as this computer's password file in the backup folder. Another password that
    /// lies under this computer's name is not lost: its backups need it (an earlier
    /// installation on a computer of the same name, say), so that file is kept as "…-2.txt"
    /// ("-3"…). Only something that is no default password — the file was edited by hand — is
    /// overwritten.
    private func writePasswordFile(_ pw: String) {
        let fm = FileManager.default
        let dir = backupDir
        let name = DefaultPassword.fileName(computer: computerName)
        let mine = dir.appendingPathComponent(name)
        let there = DefaultPassword.read(mine)
        if there != pw {
            if let there, DefaultPassword.looksGenerated(there) {
                let base = String(name.dropLast(DefaultPassword.fileSuffix.count))
                var n = 2
                var kept = dir.appendingPathComponent("\(base)-\(n)\(DefaultPassword.fileSuffix)")
                while fm.fileExists(atPath: kept.path) {
                    n += 1
                    kept = dir.appendingPathComponent("\(base)-\(n)\(DefaultPassword.fileSuffix)")
                }
                guard (try? fm.moveItem(at: mine, to: kept)) != nil else { return }
            }
            guard (try? writeAtomic(Data(pw.utf8), to: mine, permissions: 0o600)) != nil else { return }
        }
        for other in (try? fm.contentsOfDirectory(atPath: dir.path)) ?? []
        where DefaultPassword.isFileName(other) && other != name {
            let url = dir.appendingPathComponent(other)
            if DefaultPassword.read(url) == pw { try? fm.removeItem(at: url) }
        }
    }

    /// Remove the password files that hold `password` from the backup folders.
    private func removePasswordFiles(_ password: String) {
        let fm = FileManager.default
        for dir in backupDirs {
            for name in (try? fm.contentsOfDirectory(atPath: dir.path)) ?? [] where DefaultPassword.isFileName(name) {
                let url = dir.appendingPathComponent(name)
                if DefaultPassword.read(url) == password { try? fm.removeItem(at: url) }
            }
        }
    }

    static func isBackupName(_ name: String) -> Bool {
        backupPattern.firstMatch(in: name, range: NSRange(name.startIndex..., in: name)) != nil
    }

    /// The folders whose backups follow a change of the password: the one in use, and the
    /// standard one when it is another.
    private var backupDirs: [URL] {
        let now = backupDir
        return now.standardizedFileURL.path == paths.backupDir.standardizedFileURL.path ? [now] : [now, paths.backupDir]
    }

    // MARK: Master password

    // The password and the backups. A backup always opens with what opens the file itself.
    // So whenever the file gets another password, every backup that the old keys open is
    // re-encrypted with the new one — first into temporary files that are read back and
    // checked, and only when all of them are good do they replace the backups. A backup no key
    // here opens (a damaged file, another Mac's key, a password of an earlier time) stays as
    // it is.

    /// Give the file a password: a key from it, the file and the backups re-encrypted with it,
    /// then the key file and the earlier keys kept beside it removed (they open nothing any
    /// more), and this Mac's copies brought up to date. `isDefault`: a default password — it is
    /// kept here and written among the backups; otherwise the user's own — the default one is
    /// forgotten here, and its file among the backups goes when every backup was re-encrypted.
    /// `backupKeep`: make a backup right away (keeping that many).
    /// Returns how many backups of the old key could not be re-encrypted.
    private func setPassword(_ password: String, isDefault: Bool, backupKeep: Int?) throws -> Int {
        try requireUnlocked()
        let before = defaultPasswordText
        let kdf = VaultCrypto.KdfParams.new()
        let newKey = try VaultCrypto.deriveKey(password: password, params: kdf)
        if isDefault {
            // A password nobody has typed is written down before anything is re-encrypted with
            // it — here, and among the backups. Should the change stop half-way (the backups
            // done, the connections file not), the password is not lost, and the next start
            // goes on with the same one.
            if readLocalPassword() != password {
                try writeAtomic(Data(password.utf8), to: paths.localPasswordFile, permissions: 0o600)
            }
            writePasswordFile(password)
        }
        var keys = [key!]
        if let k = readKeyFile() { keys.append(k) }
        keys += keptKeyFiles().compactMap(Self.readKey)
        let (backups, skipped) = try prepareBackups(keys: keys, newKey: newKey, kdf: kdf)
        try commitBackups(backups)
        try rekey(newKey)
        file!.kdf = kdf
        file!.settings.masterPassword = true
        try write()
        try? FileManager.default.removeItem(at: paths.keyFile)
        for url in keptKeyFiles() { try? FileManager.default.removeItem(at: url) }
        usesDefaultPassword = isDefault
        defaultPasswordText = nil
        if isDefault {
            adoptDefault(password)
            // The file of the password before it (a default one too) opens nothing any more.
            if let before, before != password, skipped == 0 { removePasswordFiles(before) }
            ensurePasswordFile()
        } else {
            try? FileManager.default.removeItem(at: paths.localPasswordFile)
            syncRemembered()
            if let before, skipped == 0 { removePasswordFiles(before) }
        }
        if let keep = backupKeep { _ = try? backup(label: "auto", keep: keep) }
        return skipped
    }

    /// Set a password of the user's own in place of the default one.
    @discardableResult
    public func enableMasterPassword(_ password: String, backupKeep: Int? = nil) throws -> OwnPasswordResult {
        try requireUnlocked()
        let previous = usesDefaultPassword ? (defaultPasswordText ?? Self.legacyDefaultPassword) : nil
        let skipped = try setPassword(password, isDefault: false, backupKeep: backupKeep)
        return OwnPasswordResult(previous: previous, skipped: skipped)
    }

    /// Change the user's own password: the current one is asked for first. The file and every
    /// backup the current password opens are re-encrypted with the new one. (There is no way
    /// back to a default password.)
    public func changeMasterPassword(current: String, to password: String, backupKeep: Int? = nil) throws {
        try requireUnlocked()
        guard file?.kdf != nil else { throw VaultError.masterNotOn }
        guard isMasterPassword(current) else { throw VaultError.wrongPassword }
        _ = try setPassword(password, isDefault: false, backupKeep: backupKeep)
    }

    /// `f` with every secret re-encrypted from `old` to `new`. `keepDead`: a secret that `old`
    /// does not open stays as it is (it was dead before and is dead after) instead of stopping
    /// the whole change — for the file itself, which must not be left without a way to change
    /// its password because of one such secret.
    private static func rekeyed(_ f: VaultFile, from old: Data, to new: Data, keepDead: Bool = false) throws -> VaultFile {
        func re(_ s: Secret) throws -> Secret {
            guard let plain = try? VaultCrypto.decrypt(s, key: old) else {
                if keepDead { return s }
                throw VaultError.io(L.t("vault.backupRekeyFailed"))
            }
            return try VaultCrypto.encrypt(plain, key: new)
        }
        var f = f
        f.nodes = try f.nodes.map { n in
            var n = n
            if let p = n.password { n.password = try re(p) }
            if let s = Secret(json: n.raw["passphrase"]) { n.raw["passphrase"] = try re(s).json }
            return n
        }
        if let t = f.trust { f.trust = try re(t) }
        f.sentinel = try VaultCrypto.makeSentinel(key: new)
        return f
    }

    private func rekey(_ newKey: Data) throws {
        file = try Self.rekeyed(file!, from: key!, to: newKey, keepDead: true)
        key = newKey
    }

    /// Does `key` open every secret of `f`?
    private static func opensEverything(_ f: VaultFile, key: Data) -> Bool {
        guard VaultCrypto.checkKey(f.sentinel, key: key) else { return false }
        do {
            for n in f.nodes {
                if let p = n.password { _ = try VaultCrypto.decrypt(p, key: key) }
                if let s = Secret(json: n.raw["passphrase"]) { _ = try VaultCrypto.decrypt(s, key: key) }
            }
            if let t = f.trust { _ = try VaultCrypto.decrypt(t, key: key) }
            return true
        } catch {
            return false
        }
    }

    /// Re-encrypt, into temporary files, every backup that one of `keys` opens, for `newKey`
    /// (with the master password's `kdf`, or none). Each one is read back and checked: every
    /// secret must open with the new key. Nothing is replaced yet; on any failure the temporary
    /// files go and the error is thrown, so nothing has changed. Returns (temporary, backup).
    /// `skipped`: backups one of the keys opens that hold a password that key does not open
    /// (left as they are).
    private func prepareBackups(keys: [Data], newKey: Data, kdf: VaultCrypto.KdfParams?) throws -> (done: [(URL, URL)], skipped: Int) {
        var done: [(URL, URL)] = []
        var skipped = 0
        do {
            for dir in backupDirs { for b in listBackups(in: dir) {
                let url = dir.appendingPathComponent(b.name)
                // Damaged, made with a key that is not here, or holding a password its own key
                // does not open: left as it is.
                guard let data = try? Data(contentsOf: url), let f = try? VaultFile.parse(data),
                    let old = keys.first(where: { VaultCrypto.checkKey(f.sentinel, key: $0) })
                else { continue }
                guard Self.opensEverything(f, key: old) else {
                    skipped += 1
                    continue
                }
                var next = try Self.rekeyed(f, from: old, to: newKey)
                next.kdf = kdf
                next.settings.masterPassword = kdf != nil
                let tmp = dir.appendingPathComponent(b.name + ".rekey.tmp")
                try writeAtomic(next.serialized(), to: tmp)
                done.append((tmp, url))
                guard let back = try? VaultFile.parse(Data(contentsOf: tmp)), Self.opensEverything(back, key: newKey) else {
                    throw VaultError.io(L.t("vault.backupRekeyFailed"))
                }
            } }
            return (done, skipped)
        } catch {
            for (tmp, _) in done { try? FileManager.default.removeItem(at: tmp) }
            throw error
        }
    }

    /// Put the checked temporary files in place of their backups.
    private func commitBackups(_ list: [(URL, URL)]) throws {
        for (tmp, url) in list {
            if rename(tmp.path, url.path) != 0 { throw VaultError.io(String(cString: strerror(errno))) }
        }
    }

    // MARK: Files

    /// A new, empty connections file, locked by a default password. When this Mac still has the
    /// default password of an earlier file (the connections file was deleted, the backups are
    /// there), the new file gets that one, so that those backups keep opening without a
    /// question. A key file left from an earlier file is not touched either.
    private func createNew() throws {
        let earlier = readLocalPassword()
            ?? DefaultPassword.read(backupDir.appendingPathComponent(DefaultPassword.fileName(computer: computerName)))
        let password = earlier ?? DefaultPassword.generate()
        let kdf = VaultCrypto.KdfParams.new()
        let k = try VaultCrypto.deriveKey(password: password, params: kdf)
        var settings = Settings()
        settings.masterPassword = true
        file = VaultFile(kdf: kdf, sentinel: try VaultCrypto.makeSentinel(key: k), nodes: [], settings: settings, trust: nil)
        key = k
        try write()
        adoptDefault(password)
        ensurePasswordFile()
    }

    private func readKeyFile() -> Data? { Self.readKey(paths.keyFile) }

    private static func readKey(_ url: URL) -> Data? {
        guard let text = try? String(contentsOf: url, encoding: .utf8) else { return nil }
        let k = Data(base64Encoded: text.trimmingCharacters(in: .whitespacesAndNewlines))
        return k?.count == VaultCrypto.keyLength ? k : nil
    }

    // MARK: Keys

    // The key files of a file without a password (before 0.61, and Orkestro's own). Such a key
    // is never overwritten or deleted (but for giving the file a password, see setPassword):
    // backups can only be opened with the key they were made with. Whenever the key file gets
    // another key, the one it held is kept beside it as "vault.key.<date>-<time>".

    /// The earlier keys kept beside the key file, newest first.
    private func keptKeyFiles() -> [URL] {
        let dir = paths.keyFile.deletingLastPathComponent()
        let prefix = paths.keyFile.lastPathComponent + "."
        let names = (try? FileManager.default.contentsOfDirectory(atPath: dir.path)) ?? []
        return names.filter { $0.hasPrefix(prefix) && !$0.hasSuffix(".tmp") }.sorted(by: >).map { dir.appendingPathComponent($0) }
    }

    /// The kept key that opens a file with this sentinel, if there is one.
    private func keptKey(for sentinel: Secret) -> Data? {
        for url in keptKeyFiles() {
            if let k = Self.readKey(url), VaultCrypto.checkKey(sentinel, key: k) { return k }
        }
        return nil
    }

    /// Keep what the key file holds now beside it (also when it is not a usable key: nothing of
    /// a key file is thrown away). Nothing is kept twice.
    private func keepCurrentKey() throws {
        let fm = FileManager.default
        guard let now = try? Data(contentsOf: paths.keyFile), !now.isEmpty else { return }
        if keptKeyFiles().contains(where: { (try? Data(contentsOf: $0)) == now }) { return }
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyyMMdd-HHmmss"
        let base = paths.keyFile.path + "." + f.string(from: Date())
        var path = base
        var n = 2
        while fm.fileExists(atPath: path) {
            path = base + "-\(n)"
            n += 1
        }
        try writeAtomic(now, to: URL(fileURLWithPath: path), permissions: 0o600)
    }

    /// Make `k` the key in the key file; the key it replaces is kept.
    private func writeKey(_ k: Data) throws {
        if readKeyFile() == k { return }
        try keepCurrentKey()
        try writeAtomic(Data(k.base64EncodedString().utf8), to: paths.keyFile, permissions: 0o600)
    }

    private func write() throws {
        guard let file else { throw VaultError.notOpen }
        try writeAtomic(file.serialized(), to: paths.vault)
    }

    /// Bring connections from another (unlocked) store into this one: folders matched by name and
    /// place, connections by name + address (updated), others added. Returns (added, updated).
    @discardableResult
    public func merge(from other: VaultStore) throws -> (added: Int, updated: Int) {
        try requireUnlocked()
        guard other.status == .unlocked else { throw VaultError.locked }
        var nodes = file!.nodes
        var added = 0, updated = 0
        var idMap: [String: String] = [:]
        // Parents before children.
        let ordered = Tree.flattenAll(other.nodes)
        for src in ordered {
            let parent = src.parentId.flatMap { idMap[$0] }
            if src.parentId != nil && parent == nil { continue }
            var n = src
            n.parentId = parent
            if let p = src.password { n.password = try encrypt(try other.decrypt(p)) }
            if let s = Secret(json: src.raw["passphrase"]) { n.raw["passphrase"] = try encrypt(try other.decrypt(s)).json }
            if src.isFolder {
                if let existing = nodes.first(where: { $0.isFolder && $0.parentId == parent && $0.name == src.name }) {
                    idMap[src.id] = existing.id
                    continue
                }
                n.id = Node.newId()
                n.order = Tree.nextOrder(nodes, parentId: parent)
                idMap[src.id] = n.id
                nodes.append(n)
                added += 1
            } else if let i = nodes.firstIndex(where: {
                !$0.isFolder && $0.kind == src.kind && $0.parentId == parent && $0.name == src.name && $0.host == src.host
            }) {
                n.id = nodes[i].id
                n.order = nodes[i].order
                nodes[i] = n
                updated += 1
            } else {
                n.id = Node.newId()
                n.order = Tree.nextOrder(nodes, parentId: parent)
                nodes.append(n)
                added += 1
            }
        }
        try save(nodes: nodes)
        return (added, updated)
    }

    // MARK: Backups

    static let backupPattern = try! NSRegularExpression(
        pattern: #"^Connections-(\d{4}-\d{2}-\d{2}T\d{2}-\d{2}-\d{2}-\d{3}Z)-(.+)\.orkestro$"#)

    static func stamp(_ date: Date) -> String {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        f.timeZone = TimeZone(identifier: "UTC")
        return f.string(from: date).replacingOccurrences(of: ":", with: "-").replacingOccurrences(of: ".", with: "-")
    }

    static func stampDate(_ stamp: String) -> Date? {
        // 2026-11-29T12-00-00-000Z → 2026-11-29T12:00:00.000Z
        let c = Array(stamp)
        guard c.count == 24 else { return nil }
        var s = stamp
        let idx = { (i: Int) in s.index(s.startIndex, offsetBy: i) }
        s.replaceSubrange(idx(13)...idx(13), with: ":")
        s.replaceSubrange(idx(16)...idx(16), with: ":")
        s.replaceSubrange(idx(19)...idx(19), with: ".")
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return f.date(from: s)
    }

    /// "Keep the last N" of Settings, read from the file as it is when it is not open yet.
    private var backupKeepSetting: Int {
        if let f = file { return f.settings.int("backupKeep") }
        guard let data = try? Data(contentsOf: paths.vault), let f = try? VaultFile.parse(data) else { return 7 }
        return f.settings.int("backupKeep")
    }

    /// Copy the file into the backup folder. label: auto | manual | restore | before-<version>.
    /// `keep`: how many backups stay, not counting those made before an update (nil: as Settings
    /// say). `sparing`: a backup that is not thrown away this time, however old (the one being
    /// restored).
    @discardableResult
    public func backup(label: String, keep: Int? = nil, sparing: String? = nil) throws -> URL {
        let fm = FileManager.default
        let backupDir = self.backupDir
        gatherBackups()
        try fm.createDirectory(at: backupDir, withIntermediateDirectories: true)
        ensurePasswordFile()
        let safe = label.replacingOccurrences(of: #"[^A-Za-z0-9.\-]"#, with: "_", options: .regularExpression)
        // Two backups within one millisecond (the name's stamp) got one name and the second
        // replaced the first: the later one is a millisecond on (0.90, as Orkestro W).
        var when = Date()
        var dest = backupDir.appendingPathComponent("Connections-\(Self.stamp(when))-\(safe).orkestro")
        while fm.fileExists(atPath: dest.path) {
            when = when.addingTimeInterval(0.001)
            dest = backupDir.appendingPathComponent("Connections-\(Self.stamp(when))-\(safe).orkestro")
        }
        try writeAtomic(try Data(contentsOf: paths.vault), to: dest)
        prune(keep: keep ?? backupKeepSetting, sparing: sparing)
        return dest
    }

    /// Take RDM's passwords out of the backups too (see open()). A file that can't be read or
    /// written stays as it is.
    func scrubBackups() {
        let fm = FileManager.default
        guard let names = try? fm.contentsOfDirectory(atPath: backupDir.path) else { return }
        for name in names where name.hasSuffix(".orkestro") {
            let url = backupDir.appendingPathComponent(name)
            guard let data = try? Data(contentsOf: url), let clean = Rdm.scrubFile(data) else { continue }
            try? writeAtomic(clean, to: url)
        }
    }

    /// Can this backup be opened here? `keyFile` is the key in the key file, if there is one;
    /// an earlier key kept beside it does as well (restoring makes it the key again).
    private func backupAccess(_ url: URL, keyFile: Data?) -> BackupInfo.Access {
        guard let data = try? Data(contentsOf: url), let f = try? VaultFile.parse(data) else { return .damaged }
        // A password: the one that is open now or one the app knows by itself (a password file
        // among the backups, the old common password), or another one that will be asked for.
        // A backup whose own key does not open every password in it is damaged (it was made of
        // a file spoilt as save() describes).
        if let kdf = f.kdf {
            if let k = key, VaultCrypto.checkKey(f.sentinel, key: k) { return Self.opensEverything(f, key: k) ? .key : .damaged }
            if let k = knownKey(f.sentinel, kdf)?.key { return Self.opensEverything(f, key: k) ? .key : .damaged }
            return .master
        }
        if let k = keyFile, VaultCrypto.checkKey(f.sentinel, key: k) { return .key }
        return keptKey(for: f.sentinel) != nil ? .key : .otherKey
    }

    /// Backups, newest first. With `checkAccess` each file is read to see whether it can be
    /// opened here (for the list in Settings).
    public func listBackups(checkAccess: Bool = false, in folder: URL? = nil) -> [BackupInfo] {
        let fm = FileManager.default
        let backupDir = folder ?? self.backupDir
        guard let names = try? fm.contentsOfDirectory(atPath: backupDir.path) else { return [] }
        var out: [BackupInfo] = []
        for name in names {
            let range = NSRange(name.startIndex..., in: name)
            guard let m = Self.backupPattern.firstMatch(in: name, range: range),
                let r1 = Range(m.range(at: 1), in: name), let r2 = Range(m.range(at: 2), in: name),
                let time = Self.stampDate(String(name[r1]))
            else { continue }
            let label = String(name[r2])
            let size = (try? fm.attributesOfItem(atPath: backupDir.appendingPathComponent(name).path)[.size] as? NSNumber)?
                .int64Value ?? 0
            var kind = BackupInfo.Kind.manual
            var version: String?
            switch label {
            case "auto": kind = .auto
            case "manual": kind = .manual
            case "restore": kind = .restore
            default:
                if label.hasPrefix("before-") { kind = .update; version = String(label.dropFirst(7)) }
            }
            out.append(BackupInfo(name: name, time: time, size: size, kind: kind, version: version))
        }
        if checkAccess {
            let k = readKeyFile()
            for i in out.indices {
                out[i].access = backupAccess(backupDir.appendingPathComponent(out[i].name), keyFile: k)
            }
        }
        return out.sorted { $0.time > $1.time }
    }

    /// Automatic backup when due: daily / weekly since the newest auto or manual backup, or on
    /// every launch. Returns the backup, or nil when none was due.
    @discardableResult
    public func autoBackupIfDue(frequency: String, keep: Int, now: Date = Date()) throws -> URL? {
        guard exists else { return nil }
        if frequency != "launch", let last = listBackups().first(where: { $0.kind == .auto || $0.kind == .manual }) {
            let day: TimeInterval = 24 * 60 * 60
            let interval = frequency == "weekly" ? 7 * day : day
            if now.timeIntervalSince(last.time) < interval { return nil }
        }
        return try backup(label: "auto", keep: keep)
    }

    /// Back up the file before the first launch of a new app version.
    @discardableResult
    public func backupIfNewVersion(_ version: String) throws -> URL? {
        let last = (try? String(contentsOf: paths.versionFile, encoding: .utf8))?
            .trimmingCharacters(in: .whitespacesAndNewlines)
        var copy: URL?
        if let last, last != version, exists { copy = try backup(label: "before-\(version)") }
        try writeAtomic(Data(version.utf8), to: paths.versionFile)
        return copy
    }

    /// Restore a backup from anywhere (1.1, "Backup from another place"): a .orkestro file in
    /// another folder or from another computer — a backup or a connections file. As restoreBackup,
    /// with one more place for the password: the password files lying beside the chosen file
    /// (a backup folder copied from another computer). The chosen file and everything beside it
    /// are only read: nothing there changes, nothing of it is copied into the backup folder, and
    /// the password it opened with is kept nowhere (the next time it is asked for again, if the
    /// password file is no longer beside it). Only into an open file.
    @discardableResult
    public func restoreFile(_ url: URL, password: String? = nil) throws -> VaultStatus {
        guard let current = file, let now = key else { throw VaultError.notOpen }
        let data = try Data(contentsOf: url)
        let parsed: VaultFile
        do { parsed = try VaultFile.parse(data) } catch { throw VaultError.invalidBackup }
        let dir = url.deletingLastPathComponent()
        // A file of this backup folder is not pruned away by the backup made first.
        let ownName = dir.standardizedFileURL.path == backupDir.standardizedFileURL.path ? url.lastPathComponent : nil
        return try restoreIntoOpen(parsed, current: current, now: now, password: password, beside: dir, sparing: ownName)
    }

    /// The password files in `dir` (only read), each password once.
    private func passwordsBeside(_ dir: URL) -> [String] {
        let names = ((try? FileManager.default.contentsOfDirectory(atPath: dir.path)) ?? []).filter(DefaultPassword.isFileName).sorted()
        var out: [String] = []
        for name in names {
            if let p = DefaultPassword.read(dir.appendingPathComponent(name)), !out.contains(p) { out.append(p) }
        }
        return Array(out.prefix(32))
    }

    /// The open file gets the contents of `parsed`, read with whatever opens it (the open key,
    /// a password the app knows, the password files `beside` it, a key file, or `password`), its
    /// saved passwords re-encrypted with the file's key; the file is backed up first. The file's
    /// password and what belongs to this Mac stay as they are.
    private func restoreIntoOpen(_ parsed: VaultFile, current: VaultFile, now: Data, password: String?,
                                 beside: URL?, sparing: String?) throws -> VaultStatus {
        let from: Data
        if let kdf = parsed.kdf {
            if VaultCrypto.checkKey(parsed.sentinel, key: now) {
                from = now
            } else if let k = knownKey(parsed.sentinel, kdf)?.key {
                from = k
            } else if let beside, let k = passwordsBeside(beside).lazy
                        // Not through the cache of derived keys: nothing of another computer's password stays.
                        .compactMap({ try? VaultCrypto.deriveKey(password: $0, params: kdf) })
                        .first(where: { VaultCrypto.checkKey(parsed.sentinel, key: $0) }) {
                from = k
            } else if let password {
                let k = try VaultCrypto.deriveKey(password: password, params: kdf)
                guard VaultCrypto.checkKey(parsed.sentinel, key: k) else { throw VaultError.wrongPassword }
                from = k
            } else {
                throw VaultError.backupNeedsPassword
            }
        } else if let k = readKeyFile(), VaultCrypto.checkKey(parsed.sentinel, key: k) {
            from = k
        } else if let k = keptKey(for: parsed.sentinel) {
            from = k
        } else {
            throw VaultError.backupOtherKey
        }
        try backup(label: "restore", sparing: sparing)
        var next = try Self.rekeyed(parsed, from: from, to: now, keepDead: true)
        Rdm.scrubForeign(&next.nodes)
        next.kdf = current.kdf
        // What belongs to this Mac and this file's password stays as it is now.
        next.settings.masterPassword = current.settings.masterPassword
        next.settings.rememberMaster = current.settings.rememberMaster
        next.settings.set("backupFolder", current.settings.string("backupFolder"))
        next.settings.keepPlaces(of: current.settings) { FileManager.default.fileExists(atPath: $0) }
        try writeAtomic(next.serialized(), to: paths.vault)
        file = next
        return status
    }

    /// Restore a backup: the current file is backed up first, then gets the backup's contents.
    /// The file's password stays what it is: the backup is read with whatever opens it — the
    /// open password, a password the app knows by itself, a key file, or `password` (asked for
    /// after .backupNeedsPassword) — and its saved passwords are re-encrypted with the file's
    /// key. (Up to 0.68 the file took the backup's password, and the other backups in the folder
    /// were left with a password nothing remembered.) A backup that can't be opened here —
    /// damaged, or made with a key that is not here — is refused before anything is changed.
    @discardableResult
    public func restoreBackup(_ name: String, password: String? = nil) throws -> VaultStatus {
        let range = NSRange(name.startIndex..., in: name)
        guard Self.backupPattern.firstMatch(in: name, range: range) != nil, !name.contains("/") else {
            throw VaultError.invalidBackup
        }
        let src = backupDir.appendingPathComponent(name)
        let data = try Data(contentsOf: src)
        let parsed = try VaultFile.parse(data)
        if let current = file, let now = key {
            return try restoreIntoOpen(parsed, current: current, now: now, password: password, beside: nil, sparing: name)
        }
        // No open file (it is missing, damaged or locked): the backup comes back as it is.
        // The backup folder is where it is now, not where it was when the backup was made.
        let folder = backupFolderSetting
        defer {
            if file != nil, file!.settings.string("backupFolder") != folder {
                file!.settings.set("backupFolder", folder)
                try? write()
            }
        }
        // The key the backup was made with: the one in the key file, or an earlier one kept
        // beside it — that one becomes the key again (and today's key is kept in its turn).
        var switchTo: Data?
        if parsed.kdf == nil {
            if let k = readKeyFile(), VaultCrypto.checkKey(parsed.sentinel, key: k) {
                switchTo = nil
            } else if let k = keptKey(for: parsed.sentinel) {
                switchTo = k
            } else {
                throw VaultError.backupOtherKey
            }
        }
        if exists { try backup(label: "restore", sparing: name) }
        guard let k = switchTo else {
            try writeAtomic(data, to: paths.vault)
            return try open()
        }
        // Key first, then the file; should the file not get written, the key goes back, so
        // that the file that is there still opens.
        let before = readKeyFile()
        try writeKey(k)
        do {
            try writeAtomic(data, to: paths.vault)
        } catch {
            if let b = before { try? writeKey(b) }
            throw error
        }
        return try open()
    }

    /// How many backups made before an update stay, whatever "Keep" in Settings says.
    public static let keepBeforeUpdate = 3

    /// The newest `keep` backups stay, and apart from them the newest `keepBeforeUpdate` of those
    /// made before an update. (0.67 – 1.2-beta2 counted every kind together: seven betas in a day
    /// left no backup of the days before.)
    private func prune(keep: Int, sparing: String? = nil) {
        let all = listBackups()
        let drop = all.filter { $0.kind != .update }.dropFirst(max(keep, 1))
            + all.filter { $0.kind == .update }.dropFirst(Self.keepBeforeUpdate)
        for b in drop where b.name != sparing {
            try? FileManager.default.removeItem(at: backupDir.appendingPathComponent(b.name))
        }
    }
}

extension Tree {
    /// Every node, parents before their children (for copying a tree).
    public static func flattenAll(_ nodes: [Node]) -> [Node] {
        var byParent: [String?: [Node]] = [:]
        let ids = Set(nodes.map(\.id))
        for n in nodes { byParent[(n.parentId.flatMap { ids.contains($0) ? $0 : nil }), default: []].append(n) }
        var out: [Node] = []
        var seen = Set<String>()
        func walk(_ p: String?) {
            for n in sort(byParent[p] ?? [], manual: true) where !seen.contains(n.id) {
                seen.insert(n.id)
                out.append(n)
                walk(n.id)
            }
        }
        walk(nil)
        return out
    }
}
