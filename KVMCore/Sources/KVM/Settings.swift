import AppKit
import KVMCore
import SwiftUI

/// View options shared by all device windows. The device library is in Devices.swift.
enum Prefs {
    static var hidePointer: Bool {
        get { UserDefaults.standard.object(forKey: "hidePointer") as? Bool ?? true }
        set { UserDefaults.standard.set(newValue, forKey: "hidePointer") }
    }

    /// The name of the chosen Mac microphone, or nil for the system default.
    static var microphone: String? {
        get { UserDefaults.standard.string(forKey: "microphone") }
        set { UserDefaults.standard.set(newValue, forKey: "microphone") }
    }

    /// The chosen sound output, or nil for the system default. The name is for the menu
    /// while the output is not connected.
    static var speakers: (uid: String, name: String)? {
        get {
            UserDefaults.standard.string(forKey: "speakersUID").map {
                ($0, UserDefaults.standard.string(forKey: "speakersName") ?? $0)
            }
        }
        set {
            UserDefaults.standard.set(newValue?.uid, forKey: "speakersUID")
            UserDefaults.standard.set(newValue?.name, forKey: "speakersName")
        }
    }

    static var pixelForPixel: Bool {
        get { UserDefaults.standard.bool(forKey: "pixelForPixel") }
        set { UserDefaults.standard.set(newValue, forKey: "pixelForPixel") }
    }
}

@MainActor
final class LibraryModel: ObservableObject {
    @Published var selection: UUID?
}

/// Settings: the list of devices on the left, the selected device on the right.
struct DevicesView: View {
    @ObservedObject var store: DeviceStore
    @ObservedObject var model: LibraryModel
    var connect: (UUID) -> Void
    var saved: (UUID) -> Void
    var removed: (UUID) -> Void
    @State private var confirmRemove = false

    var body: some View {
        HStack(spacing: 0) {
            VStack(spacing: 0) {
                List(selection: $model.selection) {
                    ForEach(store.devices) { d in
                        Text(d.displayName).tag(d.id)
                    }
                }
                .contextMenu(forSelectionType: UUID.self) { _ in } primaryAction: { ids in
                    ids.first.map(connect)
                }
                Divider()
                HStack(spacing: 0) {
                    Button {
                        let d = Device()
                        store.save(d)
                        model.selection = d.id
                    } label: { Image(systemName: "plus").frame(width: 24, height: 20) }
                    .help("Add a KVM")
                    Button {
                        confirmRemove = true
                    } label: { Image(systemName: "minus").frame(width: 24, height: 20) }
                    .help("Remove the selected KVM")
                    .disabled(model.selection == nil)
                    Spacer()
                }
                .buttonStyle(.borderless)
                .padding(4)
            }
            .frame(width: 180)
            Divider()
            if let id = model.selection, let d = store.device(id) {
                DeviceForm(device: d, store: store, connect: connect, saved: saved)
                    .id(id)
            } else {
                Text(store.devices.isEmpty ? "Click + to add a KVM." : "No KVM selected.")
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .frame(width: 700, height: 560)
        .confirmationDialog("Remove \(model.selection.flatMap(store.device)?.displayName ?? "the KVM")?",
                            isPresented: $confirmRemove) {
            Button("Remove", role: .destructive) {
                guard let id = model.selection else { return }
                removed(id)
                store.remove(id)
                model.selection = store.devices.first?.id
            }
        } message: {
            Text("This closes its window and deletes its password from the Keychain.")
        }
    }
}

struct DeviceForm: View {
    @State private var draft: Device
    @State private var password: String
    @State private var sshSecret: String
    @State private var sshPort: String
    @State private var forgetHostKey = false
    let store: DeviceStore
    var connect: (UUID) -> Void
    var saved: (UUID) -> Void

    init(device: Device, store: DeviceStore, connect: @escaping (UUID) -> Void, saved: @escaping (UUID) -> Void) {
        _draft = State(initialValue: device)
        _password = State(initialValue: Keychain.password(for: device.id) ?? "")
        _sshSecret = State(initialValue: device.sshSaveSecret ? Keychain.sshSecret(for: device.id) ?? "" : "")
        _sshPort = State(initialValue: String(device.sshPort))
        self.store = store
        self.connect = connect
        self.saved = saved
    }

    private func trimmed(_ s: String) -> String { s.trimmingCharacters(in: .whitespaces) }

    private var canConnect: Bool {
        KVMAddress.normalize(draft.host) != nil && !password.isEmpty && !(draft.useSSH && trimmed(draft.sshHost).isEmpty)
    }

    /// What is wrong with the form, or nil. An empty address can be saved for later.
    private var problem: String? {
        if !trimmed(draft.host).isEmpty, KVMAddress.normalize(draft.host) == nil {
            return "The address must be an IP address or a name. The KVM answers on port 443 only."
        }
        if port == nil { return "The SSH port must be a number from 1 to 65535." }
        return nil
    }

    private var port: Int? {
        let text = trimmed(sshPort)
        if text.isEmpty { return 22 }
        return Int(text).flatMap { (1...65535).contains($0) ? $0 : nil }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Grid(alignment: .leadingFirstTextBaseline, horizontalSpacing: 8, verticalSpacing: 10) {
                row("Name:") {
                    TextField("", text: $draft.name, prompt: Text(draft.host.isEmpty ? "Office PC" : draft.host))
                }
                row("Address:") { TextField("", text: $draft.host, prompt: Text("192.168.4.42")) }
                row("User:") { TextField("", text: $draft.user) }
                row("Password:") { SecureField("", text: $password) }
                row("Remote display:") {
                    Picker("", selection: $draft.remoteDisplay) {
                        Text("Keep the setting of the KVM").tag(String?.none)
                        Divider()
                        ForEach(EDID.presets, id: \.id) { Text($0.title).tag(Optional($0.id)) }
                    }
                    .labelsHidden()
                    .fixedSize()
                }
                row("") {
                    Text("The monitor that the KVM shows to the remote machine, which picks its resolution from it. When the KVM shows another monitor, the app changes it at the next connection. This affects everyone who uses this KVM.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Divider().gridCellUnsizedAxes(.horizontal).padding(.vertical, 4)
                row("") { Toggle("Connect through an SSH tunnel", isOn: $draft.useSSH) }
                Group {
                    row("SSH server:") {
                        HStack(alignment: .firstTextBaseline) {
                            TextField("", text: $draft.sshHost, prompt: Text("ssh.example.org"))
                            Text("Port:")
                            TextField("", text: $sshPort).frame(width: 50)
                        }
                    }
                    row("SSH user:") { TextField("", text: $draft.sshUser, prompt: Text(NSUserName())) }
                    row("Log in with:") {
                        Picker("", selection: $draft.sshAuth) {
                            Text("Key").tag(Device.SSHAuth.key)
                            Text("Password").tag(Device.SSHAuth.password)
                        }
                        .pickerStyle(.segmented)
                        .labelsHidden()
                        .fixedSize()
                    }
                    if draft.sshAuth == .key {
                        row("Key file:") {
                            HStack(alignment: .firstTextBaseline) {
                                TextField("", text: $draft.sshKeyPath)
                                Button("Choose…", action: chooseKey)
                            }
                        }
                    }
                    row("") {
                        Toggle(draft.sshAuth == .key ? "Save the key passphrase in the Keychain"
                                                     : "Save the password in the Keychain",
                               isOn: $draft.sshSaveSecret)
                    }
                    if draft.sshSaveSecret {
                        row(draft.sshAuth == .key ? "Passphrase:" : "Password:") { SecureField("", text: $sshSecret) }
                    }
                    if !forgetHostKey, let key = draft.sshHostKey, let fp = SSHTunnel.fingerprint(openSSH: key) {
                        row("Host key:") {
                            HStack(alignment: .firstTextBaseline) {
                                Text(fp)
                                    .font(.system(.caption, design: .monospaced))
                                    .lineLimit(1)
                                    .truncationMode(.middle)
                                    .textSelection(.enabled)
                                Button("Forget") { forgetHostKey = true }
                                    .controlSize(.small)
                            }
                        }
                    }
                    row("") {
                        Text(sshHint)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                .disabled(!draft.useSSH)
            }
            Spacer(minLength: 12)
            HStack {
                if let problem {
                    Text(problem).font(.caption).foregroundStyle(.red)
                }
                Spacer()
                Button("Save") { save(); saved(draft.id) }
                    .disabled(problem != nil)
                Button("Save and Connect") { save(); saved(draft.id); connect(draft.id) }
                    .keyboardShortcut(.defaultAction)
                    .disabled(!canConnect || problem != nil)
            }
        }
        .padding(20)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    /// A grid row with a right-aligned label and a control that takes the remaining width.
    private func row(_ label: String, @ViewBuilder _ content: () -> some View) -> some View {
        GridRow {
            Text(label).gridColumnAlignment(.trailing)
            content().frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private var sshHint: String {
        var parts: [String] = []
        if draft.sshAuth == .key {
            parts.append("OpenSSH ed25519 and RSA keys work. A key without a passphrase needs no passphrase here.")
        }
        if !draft.sshSaveSecret {
            parts.append("The app asks for the \(draft.sshAuth == .key ? "passphrase, if the key has one," : "password") when a window connects and keeps it until the window closes.")
        }
        parts.append("Connection > Use SSH Tunnel (Command-Control-T) switches the route of the window in front.")
        return parts.joined(separator: " ")
    }

    private func chooseKey() {
        let panel = NSOpenPanel()
        panel.showsHiddenFiles = true
        panel.directoryURL = URL(fileURLWithPath: NSHomeDirectory() + "/.ssh")
        panel.message = "Choose an OpenSSH private key (not the .pub file)."
        guard panel.runModal() == .OK, let url = panel.url else { return }
        let home = NSHomeDirectory()
        draft.sshKeyPath = url.path.hasPrefix(home + "/") ? "~" + url.path.dropFirst(home.count) : url.path
    }

    private func save() {
        draft.name = trimmed(draft.name)
        draft.host = KVMAddress.normalize(draft.host) ?? trimmed(draft.host)
        draft.sshHost = trimmed(draft.sshHost)
        draft.sshUser = trimmed(draft.sshUser)
        draft.sshKeyPath = trimmed(draft.sshKeyPath)
        draft.sshPort = port ?? 22
        sshPort = String(draft.sshPort)
        // Keep a certificate or host key accepted while the form was open. Another address
        // may be another device: ask again.
        let stored = store.device(draft.id)
        draft.fingerprint = draft.host == stored?.host ? stored?.fingerprint : nil
        let sameServer = draft.sshHost == stored?.sshHost && draft.sshPort == stored?.sshPort
        draft.sshHostKey = sameServer && !forgetHostKey ? stored?.sshHostKey : nil
        // The Audio menu sets this, possibly after the draft was made.
        draft.speaker = stored?.speaker ?? false
        store.save(draft)
        if password != Keychain.password(for: draft.id) ?? "" {
            Keychain.setPassword(password, for: draft.id)
        }
        let secret = draft.sshSaveSecret ? sshSecret : ""
        if secret != Keychain.sshSecret(for: draft.id) ?? "" {
            Keychain.setSSHSecret(secret, for: draft.id)
        }
    }
}
