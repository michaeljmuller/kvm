import Darwin
import Foundation
import Security

/// One KVM in the library. Its passwords live in the login Keychain under the device id.
struct Device: Codable, Identifiable, Hashable {
    enum SSHAuth: String, Codable, Hashable {
        case key, password
    }

    var id = UUID()
    var name = ""
    var host = ""
    var user = "admin"
    /// SHA-256 of the certificate accepted on first connect.
    var fingerprint: String?

    var useSSH = false
    var sshHost = ""
    var sshPort = 22
    /// Empty means the Mac user name.
    var sshUser = ""
    var sshAuth = SSHAuth.key
    var sshKeyPath = "~/.ssh/id_ed25519"
    /// Keep the SSH password or key passphrase in the Keychain; otherwise ask at connect.
    var sshSaveSecret = true
    /// The SSH host key accepted on first connect, in OpenSSH format.
    var sshHostKey: String?

    /// Play the sound of the remote machine. The microphone has no saved setting: it is
    /// off at the start of each connection.
    var speaker = false

    /// The id of the EDID preset (EDID.Preset.id) that the KVM presents to the remote machine.
    /// The app sends it when a connection finds another EDID. Nil keeps the EDID of the KVM.
    var remoteDisplay: String?

    init() {}

    var displayName: String {
        if !name.isEmpty { return name }
        return host.isEmpty ? "New KVM" : host
    }

    var sshLogin: String { sshUser.isEmpty ? NSUserName() : sshUser }

    /// Whether connecting goes through SSH.
    var tunnels: Bool { useSSH && !sshHost.isEmpty }

    // Every field is optional in stored JSON, so older versions of the list still load.
    enum CodingKeys: String, CodingKey {
        case id, name, host, user, fingerprint, useSSH, sshHost, sshPort, sshUser, sshAuth, sshKeyPath,
             sshSaveSecret, sshHostKey, sshDestination, speaker, remoteDisplay
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let d = Device()
        id = try c.decodeIfPresent(UUID.self, forKey: .id) ?? d.id
        name = try c.decodeIfPresent(String.self, forKey: .name) ?? d.name
        host = try c.decodeIfPresent(String.self, forKey: .host) ?? d.host
        user = try c.decodeIfPresent(String.self, forKey: .user) ?? d.user
        fingerprint = try c.decodeIfPresent(String.self, forKey: .fingerprint)
        useSSH = try c.decodeIfPresent(Bool.self, forKey: .useSSH) ?? d.useSSH
        sshHost = try c.decodeIfPresent(String.self, forKey: .sshHost) ?? d.sshHost
        sshPort = try c.decodeIfPresent(Int.self, forKey: .sshPort) ?? d.sshPort
        sshUser = try c.decodeIfPresent(String.self, forKey: .sshUser) ?? d.sshUser
        sshAuth = try c.decodeIfPresent(SSHAuth.self, forKey: .sshAuth) ?? d.sshAuth
        sshKeyPath = try c.decodeIfPresent(String.self, forKey: .sshKeyPath) ?? d.sshKeyPath
        sshSaveSecret = try c.decodeIfPresent(Bool.self, forKey: .sshSaveSecret) ?? d.sshSaveSecret
        sshHostKey = try c.decodeIfPresent(String.self, forKey: .sshHostKey)
        speaker = try c.decodeIfPresent(Bool.self, forKey: .speaker) ?? d.speaker
        remoteDisplay = try c.decodeIfPresent(String.self, forKey: .remoteDisplay)
        // Before October 16, 2026 the app ran /usr/bin/ssh with this destination.
        if let destination = try c.decodeIfPresent(String.self, forKey: .sshDestination), sshHost.isEmpty {
            importSSH(destination)
        }
    }

    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(id, forKey: .id)
        try c.encode(name, forKey: .name)
        try c.encode(host, forKey: .host)
        try c.encode(user, forKey: .user)
        try c.encodeIfPresent(fingerprint, forKey: .fingerprint)
        try c.encode(useSSH, forKey: .useSSH)
        try c.encode(sshHost, forKey: .sshHost)
        try c.encode(sshPort, forKey: .sshPort)
        try c.encode(sshUser, forKey: .sshUser)
        try c.encode(sshAuth, forKey: .sshAuth)
        try c.encode(sshKeyPath, forKey: .sshKeyPath)
        try c.encode(sshSaveSecret, forKey: .sshSaveSecret)
        try c.encodeIfPresent(sshHostKey, forKey: .sshHostKey)
        try c.encode(speaker, forKey: .speaker)
        try c.encodeIfPresent(remoteDisplay, forKey: .remoteDisplay)
    }

    /// Takes the server, port, user and key from an ssh command line destination such as
    /// "myserver" or "-i ~/.ssh/id_ed25519 user@host", looking up an alias in ~/.ssh/config.
    mutating func importSSH(_ destination: String) {
        var words = destination.split(separator: " ").map(String.init)
        guard let target = words.popLast() else { return }
        var options: [String: String] = [:]
        while !words.isEmpty {
            let flag = words.removeFirst()
            guard !words.isEmpty else { break }
            let value = words.removeFirst()
            switch flag {
            case "-i": options["identityfile"] = value
            case "-p": options["port"] = value
            case "-l": options["user"] = value
            case "-o":
                let kv = value.split(separator: "=", maxSplits: 1).map(String.init)
                if kv.count == 2 { options[kv[0].lowercased()] = kv[1] }
            default: break
            }
        }
        var alias = target
        if let at = target.lastIndex(of: "@") {
            options["user"] = String(target[..<at])
            alias = String(target[target.index(after: at)...])
        }
        let config = (try? String(contentsOfFile: NSHomeDirectory() + "/.ssh/config", encoding: .utf8)) ?? ""
        for (key, value) in SSHConfig.lookup(alias, in: config) where options[key] == nil { options[key] = value }
        sshHost = options["hostname"] ?? alias
        sshPort = options["port"].flatMap(Int.init) ?? 22
        sshUser = options["user"] ?? ""
        sshAuth = .key
        if let key = options["identityfile"] {
            sshKeyPath = key.hasPrefix("~\(NSUserName())/") ? "~/" + key.dropFirst(NSUserName().count + 2) : key
        }
    }
}

/// Reads the plain parts of an OpenSSH client configuration: "Host" blocks and
/// "Match Host" blocks without other conditions. Like ssh, the first value found wins.
enum SSHConfig {
    static func lookup(_ alias: String, in text: String) -> [String: String] {
        var result: [String: String] = [:]
        var applies = true
        for raw in text.split(separator: "\n") {
            let line = raw.trimmingCharacters(in: .whitespaces)
            guard !line.isEmpty, !line.hasPrefix("#") else { continue }
            let parts = line.split(maxSplits: 1, whereSeparator: { $0 == " " || $0 == "\t" || $0 == "=" })
                .map { $0.trimmingCharacters(in: .whitespaces) }
            guard parts.count == 2 else { continue }
            let key = parts[0].lowercased()
            let args = parts[1].split(separator: " ").map(String.init)
            switch key {
            case "host":
                applies = matches(alias, args)
            case "match":
                applies = args.count == 2 && args[0].lowercased() == "host" && matches(alias, args[1].split(separator: ",").map(String.init))
            default:
                if applies, result[key] == nil { result[key] = parts[1] }
            }
        }
        return result
    }

    private static func matches(_ alias: String, _ patterns: [String]) -> Bool {
        var matched = false
        for p in patterns {
            let negated = p.hasPrefix("!")
            let pattern = negated ? String(p.dropFirst()) : p
            if fnmatch(pattern, alias, 0) == 0 {
                if negated { return false }
                matched = true
            }
        }
        return matched
    }
}

/// The device library, stored as JSON in UserDefaults.
@MainActor
final class DeviceStore: ObservableObject {
    static let shared = DeviceStore()

    @Published private(set) var devices: [Device] = []
    private let defaults = UserDefaults.standard

    private init() {
        if let data = defaults.data(forKey: "devices"),
           let list = try? JSONDecoder().decode([Device].self, from: data) {
            devices = list
            write() // in the current format
        } else {
            migrateSingleDevice()
        }
    }

    func device(_ id: UUID) -> Device? {
        devices.first { $0.id == id }
    }

    /// Adds the device, or replaces the one with the same id.
    func save(_ device: Device) {
        if let i = devices.firstIndex(where: { $0.id == device.id }) {
            devices[i] = device
        } else {
            devices.append(device)
        }
        write()
    }

    func remove(_ id: UUID) {
        devices.removeAll { $0.id == id }
        Keychain.deletePassword(id)
        openIDs.removeAll { $0 == id }
        write()
    }

    func setFingerprint(_ fingerprint: String, for id: UUID) {
        guard var d = device(id) else { return }
        d.fingerprint = fingerprint
        save(d)
    }

    /// Devices whose windows were open, reopened at launch.
    var openIDs: [UUID] {
        get { (defaults.stringArray(forKey: "openDevices") ?? []).compactMap(UUID.init) }
        set { defaults.set(newValue.map(\.uuidString), forKey: "openDevices") }
    }

    /// The device used last, opened by a click on the Dock icon.
    var lastID: UUID? {
        get { defaults.string(forKey: "lastDevice").flatMap(UUID.init) }
        set { defaults.set(newValue?.uuidString, forKey: "lastDevice") }
    }

    private func write() {
        if let data = try? JSONEncoder().encode(devices) { defaults.set(data, forKey: "devices") }
    }

    /// Version 0.1 kept one device in separate keys.
    private func migrateSingleDevice() {
        guard let host = defaults.string(forKey: "host"), !host.isEmpty else { return }
        var d = Device()
        d.host = host
        d.user = defaults.string(forKey: "user") ?? "admin"
        if let destination = defaults.string(forKey: "sshDestination"), !destination.isEmpty { d.importSSH(destination) }
        d.useSSH = defaults.bool(forKey: "useSSH")
        d.fingerprint = defaults.string(forKey: "fingerprint.\(host)")
        if let password = Keychain.legacyPassword(user: d.user, host: host) {
            Keychain.setPassword(password, for: d.id)
            if Keychain.password(for: d.id) == password { Keychain.deleteLegacyPassword(user: d.user, host: host) }
        }
        devices = [d]
        write()
        openIDs = [d.id]
        lastID = d.id
        for key in ["host", "user", "sshDestination", "useSSH", "alwaysSSH", "homeGateways",
                    "fingerprint.\(host)", "NSWindow Frame RemoteScreen"] {
            defaults.removeObject(forKey: key)
        }
    }
}

enum Keychain {
    static let service = "KVM device password"

    private static func query(_ account: String) -> [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
        ]
    }

    private static func read(_ account: String) -> String? {
        var q = query(account)
        q[kSecReturnData as String] = true
        var item: CFTypeRef?
        let status = SecItemCopyMatching(q as CFDictionary, &item)
        guard status == errSecSuccess, let data = item as? Data else {
            NSLog("Keychain read for %@ failed: %d", account, status)
            return nil
        }
        return String(data: data, encoding: .utf8)
    }

    static func password(for id: UUID) -> String? {
        read(id.uuidString)
    }

    static func setPassword(_ password: String, for id: UUID) {
        let q = query(id.uuidString)
        SecItemDelete(q as CFDictionary)
        var add = q
        add[kSecValueData as String] = Data(password.utf8)
        SecItemAdd(add as CFDictionary, nil)
    }

    static func deletePassword(_ id: UUID) {
        SecItemDelete(query(id.uuidString) as CFDictionary)
        SecItemDelete(query(id.uuidString + ".ssh") as CFDictionary)
    }

    /// The SSH password or key passphrase.
    static func sshSecret(for id: UUID) -> String? {
        read(id.uuidString + ".ssh")
    }

    static func setSSHSecret(_ secret: String?, for id: UUID) {
        let q = query(id.uuidString + ".ssh")
        SecItemDelete(q as CFDictionary)
        guard let secret, !secret.isEmpty else { return }
        var add = q
        add[kSecValueData as String] = Data(secret.utf8)
        SecItemAdd(add as CFDictionary, nil)
    }

    /// Version 0.1 stored the password under "user@host".
    static func legacyPassword(user: String, host: String) -> String? {
        read("\(user)@\(host)")
    }

    static func deleteLegacyPassword(user: String, host: String) {
        SecItemDelete(query("\(user)@\(host)") as CFDictionary)
    }
}
