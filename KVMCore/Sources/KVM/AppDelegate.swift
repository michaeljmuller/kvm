import AppKit
import KVMCore
import SwiftUI

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate, NSMenuItemValidation {
    let store = DeviceStore.shared
    let library = LibraryModel()
    /// Open device windows, in the order they were opened.
    var controllers: [DeviceWindowController] = []
    var settingsWindow: NSWindow?
    private var deviceItems: [NSMenuItem] = []
    private let microphoneMenu = NSMenu(title: "Microphone")
    private let speakersMenu = NSMenu(title: "Speakers")
    /// Windows closed while quitting stay in the list to reopen at launch.
    private var terminating = false

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.mainMenu = buildMenu()
        if let i = CommandLine.arguments.firstIndex(of: "--snapshot-settings"), i + 1 < CommandLine.arguments.count {
            snapshotSettings(to: CommandLine.arguments[i + 1])
            return
        }
        Speakers.watch { [weak self] in
            MainActor.assumeIsolated { self?.controllers.forEach { $0.updateOutput() } }
        }
        NSApp.activate()
        let ids = store.openIDs.filter { store.device($0) != nil }
        if ids.isEmpty {
            // Wait for launch to finish; a window ordered front earlier can stay hidden.
            DispatchQueue.main.async { self.connect() }
        } else {
            ids.forEach(open)
        }
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        if !flag { connect() }
        return true
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        terminating = true
        return .terminateNow
    }

    func applicationWillTerminate(_ notification: Notification) {
        controllers.forEach { $0.shutdown() }
    }

    // MARK: Devices

    /// Shows the device's window and connects, or brings an open window to the front.
    func open(_ id: UUID) {
        if let c = controllers.first(where: { $0.deviceID == id }) {
            c.showWindow(nil)
            if c.session.state == .idle { c.connect() }
            return
        }
        let c = DeviceWindowController(deviceID: id)
        c.onClose = { [weak self] c in self?.closed(c) }
        c.onNeedsSettings = { [weak self] id in
            DispatchQueue.main.async { self?.openSettings(selecting: id) }
        }
        controllers.append(c)
        store.openIDs = controllers.map(\.deviceID)
        c.connect()
    }

    private func closed(_ c: DeviceWindowController) {
        controllers.removeAll { $0 === c }
        if !terminating { store.openIDs = controllers.map(\.deviceID) }
    }

    /// Closes the device's window, if open.
    func close(_ id: UUID) {
        controllers.first { $0.deviceID == id }?.window?.close()
    }

    /// Reconnects the device after its settings changed.
    func reconnectIfOpen(_ id: UUID) {
        guard let c = controllers.first(where: { $0.deviceID == id }), c.session.state != .idle else { return }
        c.connect()
    }

    /// Reached when no device window is in front: open the device used last.
    @objc func connect() {
        if let id = store.lastID ?? store.devices.first?.id, store.device(id) != nil {
            open(id)
        } else if let id = store.devices.first?.id {
            open(id)
        } else {
            showSettings()
        }
    }

    @objc func openDevice(_ sender: NSMenuItem) {
        guard let id = sender.representedObject as? UUID else { return }
        open(id)
    }

    // MARK: View

    @objc func setActualSize() { Prefs.pixelForPixel = false; controllers.forEach { $0.fitWindow() } }
    @objc func setPixelForPixel() { Prefs.pixelForPixel = true; controllers.forEach { $0.fitWindow() } }

    @objc func toggleHidePointer() {
        Prefs.hidePointer.toggle()
        controllers.forEach { $0.videoView.hidePointer = Prefs.hidePointer }
    }

    // MARK: Microphone and speakers

    @objc func selectMicrophone(_ sender: NSMenuItem) {
        Prefs.microphone = sender.representedObject as? String
        controllers.forEach { $0.updateAudio() }
    }

    /// Lists the system default and the connected microphones. A chosen microphone that is
    /// not connected stays in the list, so that the choice is visible.
    private func updateMicrophoneMenu() {
        func add(_ title: String, _ name: String?) {
            let i = NSMenuItem(title: title, action: #selector(selectMicrophone), keyEquivalent: "")
            i.target = self
            i.representedObject = name
            i.state = Prefs.microphone == name ? .on : .off
            microphoneMenu.addItem(i)
        }
        microphoneMenu.removeAllItems()
        add("System Default", nil)
        microphoneMenu.addItem(.separator())
        let names = Microphones.names
        names.forEach { add($0, $0) }
        if let chosen = Prefs.microphone, !names.contains(chosen) { add("\(chosen) (not connected)", chosen) }
    }

    @objc func selectSpeakers(_ sender: NSMenuItem) {
        Prefs.speakers = (sender.representedObject as? String).map { uid in
            (uid, Speakers.find(uid)?.name ?? Prefs.speakers?.name ?? uid)
        }
        controllers.forEach { $0.updateOutput() }
    }

    /// Like the Microphone menu, for the sound outputs.
    private func updateSpeakersMenu() {
        let chosen = Prefs.speakers
        func add(_ title: String, _ uid: String?) {
            let i = NSMenuItem(title: title, action: #selector(selectSpeakers), keyEquivalent: "")
            i.target = self
            i.representedObject = uid
            i.state = chosen?.uid == uid ? .on : .off
            speakersMenu.addItem(i)
        }
        speakersMenu.removeAllItems()
        add("System Default", nil)
        speakersMenu.addItem(.separator())
        let outputs = Speakers.all
        outputs.forEach { add($0.name, $0.uid) }
        if let chosen, !outputs.contains(where: { $0.uid == chosen.uid }) {
            add("\(chosen.name) (not connected)", chosen.uid)
        }
    }

    // MARK: Settings

    @objc func showSettings() {
        openSettings(selecting: nil)
    }

    func openSettings(selecting id: UUID?) {
        if let id { library.selection = id }
        if library.selection == nil { library.selection = store.devices.first?.id }
        if settingsWindow == nil {
            let view = DevicesView(store: store, model: library,
                                   connect: { [weak self] id in self?.open(id) },
                                   saved: { [weak self] id in self?.reconnectIfOpen(id) },
                                   removed: { [weak self] id in self?.close(id) })
            let w = NSWindow(contentViewController: NSHostingController(rootView: view))
            w.title = "Settings"
            w.styleMask = [.titled, .closable]
            w.isReleasedWhenClosed = false
            w.center()
            settingsWindow = w
        }
        NSApp.activate()
        settingsWindow?.makeKeyAndOrderFront(nil)
        settingsWindow?.orderFrontRegardless()
    }

    /// Development aid: draws the Settings window into a PNG file and quits.
    private func snapshotSettings(to path: String) {
        openSettings(selecting: nil)
        DispatchQueue.main.asyncAfter(deadline: .now() + 1) {
            if let view = self.settingsWindow?.contentView,
               let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) {
                view.cacheDisplay(in: view.bounds, to: rep)
                try? rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: path))
            }
            exit(0)
        }
    }

    // MARK: Menus

    func validateMenuItem(_ item: NSMenuItem) -> Bool {
        switch item.action {
        case #selector(setActualSize): item.state = Prefs.pixelForPixel ? .off : .on
        case #selector(setPixelForPixel): item.state = Prefs.pixelForPixel ? .on : .off
        case #selector(toggleHidePointer): item.state = Prefs.hidePointer ? .on : .off
        default: break
        }
        return true
    }

    /// Fills the Microphone or Speakers menu, or lists the devices at the end of the Connection menu,
    /// with a check mark for connected ones.
    func menuNeedsUpdate(_ menu: NSMenu) {
        if menu === microphoneMenu { return updateMicrophoneMenu() }
        if menu === speakersMenu { return updateSpeakersMenu() }
        deviceItems.forEach(menu.removeItem)
        deviceItems = store.devices.map { d in
            let i = NSMenuItem(title: d.displayName, action: #selector(openDevice), keyEquivalent: "")
            i.target = self
            i.representedObject = d.id
            let c = controllers.first { $0.deviceID == d.id }
            i.state = (c.map { $0.session.state != .idle } ?? false) ? .on : .off
            return i
        }
        if deviceItems.isEmpty {
            let none = NSMenuItem(title: "No KVMs", action: nil, keyEquivalent: "")
            deviceItems = [none]
        }
        let at = menu.indexOfItem(withTitle: "Edit KVMs…")
        for (n, item) in deviceItems.enumerated() { menu.insertItem(item, at: at + n) }
    }

    func buildMenu() -> NSMenu {
        let main = NSMenu()
        @discardableResult
        func submenu(_ title: String, _ items: [NSMenuItem]) -> NSMenu {
            let item = NSMenuItem()
            let menu = NSMenu(title: title)
            item.submenu = menu
            items.forEach { menu.addItem($0) }
            main.addItem(item)
            return menu
        }
        /// With target nil the action goes to the device window in front, through the
        /// responder chain, and to this delegate when there is none.
        func item(_ title: String, _ action: Selector, _ key: String = "",
                  _ mods: NSEvent.ModifierFlags = [.command, .control], target: AnyObject? = nil) -> NSMenuItem {
            let i = NSMenuItem(title: title, action: action, keyEquivalent: key)
            i.keyEquivalentModifierMask = mods
            i.target = target
            return i
        }
        submenu("KVM", [
            item("About KVM", #selector(NSApplication.orderFrontStandardAboutPanel(_:)), target: NSApp),
            .separator(),
            item("Settings…", #selector(showSettings), ",", [.command], target: self),
            .separator(),
            item("Hide KVM", #selector(NSApplication.hide(_:)), "h", [.command], target: NSApp),
            item("Quit KVM", #selector(NSApplication.terminate(_:)), "q", [.command], target: NSApp),
        ])
        // For the text fields in Settings and in dialogs. While the video has the keyboard,
        // VideoView takes these keys before the menu does.
        submenu("Edit", [
            item("Undo", Selector(("undo:")), "z", [.command]),
            item("Redo", Selector(("redo:")), "z", [.command, .shift]),
            .separator(),
            item("Cut", #selector(NSText.cut(_:)), "x", [.command]),
            item("Copy", #selector(NSText.copy(_:)), "c", [.command]),
            item("Paste", #selector(NSText.paste(_:)), "v", [.command]),
            item("Select All", #selector(NSText.selectAll(_:)), "a", [.command]),
        ])
        let connection = submenu("Connection", [
            item("Connect", #selector(connect), "k"),
            item("Disconnect", #selector(DeviceWindowController.disconnect), "d"),
            .separator(),
            item("Use SSH Tunnel", #selector(DeviceWindowController.toggleSSH), "t"),
            .separator(),
            item("Edit KVMs…", #selector(showSettings), target: self),
        ])
        connection.delegate = self
        let fullScreen = NSMenuItem(title: "Enter Full Screen", action: #selector(NSWindow.toggleFullScreen(_:)), keyEquivalent: "f")
        fullScreen.keyEquivalentModifierMask = [.command, .control]
        submenu("View", [
            item("Actual Size", #selector(setActualSize), "1", target: self),
            item("Pixel for Pixel", #selector(setPixelForPixel), "2", target: self),
            .separator(),
            item("Hide Mac Pointer over Screen", #selector(toggleHidePointer), target: self),
            .separator(),
            fullScreen,
        ])
        submenu("Input", [
            item("Paste as Keystrokes", #selector(DeviceWindowController.pasteAsKeystrokes), "v"),
            item("Send Control-Alt-Delete", #selector(DeviceWindowController.sendControlAltDelete)),
            item("Release All Keys", #selector(DeviceWindowController.releaseAllKeys), "r"),
        ])
        let microphone = NSMenuItem(title: "Microphone", action: nil, keyEquivalent: "")
        microphone.submenu = microphoneMenu
        microphoneMenu.delegate = self
        let speakers = NSMenuItem(title: "Speakers", action: nil, keyEquivalent: "")
        speakers.submenu = speakersMenu
        speakersMenu.delegate = self
        submenu("Audio", [
            item("Play Remote Sound", #selector(DeviceWindowController.toggleSpeaker)),
            speakers,
            .separator(),
            item("Use Mac Microphone", #selector(DeviceWindowController.toggleMicrophone)),
            microphone,
            .separator(),
            item("Remove USB Microphone from Remote Machine…", #selector(DeviceWindowController.removeUSBMicrophone)),
        ])
        let windowMenu = NSMenu(title: "Window")
        windowMenu.addItem(withTitle: "Minimize", action: #selector(NSWindow.performMiniaturize(_:)), keyEquivalent: "m")
        windowMenu.addItem(withTitle: "Close", action: #selector(NSWindow.performClose(_:)), keyEquivalent: "w")
        let windowItem = NSMenuItem()
        windowItem.submenu = windowMenu
        main.addItem(windowItem)
        NSApp.windowsMenu = windowMenu
        return main
    }
}
