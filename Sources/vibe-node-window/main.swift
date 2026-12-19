import AppKit
import CryptoKit
import VibeCore
import VibeNode

// Vibe Node.app (docs/superpowers/specs/2026-12-08-v2-mac-window.md): the node's page in its own window, as the paired device.
// A separate bundle from the old VibeSwitcher.app: its own id, name, Dock icon and defaults; it touches none of that app's files.
//
//   vibe-node-window                       the window
//   vibe-node-window --shots DIR URL       the screenshots (light and dark of each state) into DIR, URL a mock page's address

@MainActor
final class Delegate: NSObject, NSApplicationDelegate {
    var controller: WindowController!
    var loginItem: NSMenuItem!
    let shots: (folder: String, page: String)?

    nonisolated init(shots: (String, String)?) {
        self.shots = shots.map { (folder: $0.0, page: $0.1) }
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        // A scratch home only in a debug build (the screenshots, a developer's scratch node): the shipped app reads the user's node alone, whatever a
        // launcher put in its environment (`open --env`, `launchctl setenv`) to turn the port check off.
        #if DEBUG
        let scratch = ProcessInfo.processInfo.environment["VIBESWITCHER_HOME"].flatMap { $0.isEmpty ? nil : URL(fileURLWithPath: $0, isDirectory: true) }
        #else
        let scratch: URL? = nil
        #endif
        // The user's node (the Mac's root, beside the old app's folder) serves its one web port; a scratch node's any.
        let root = scratch ?? URL(fileURLWithPath: NodeFolders.nodeRoot(accountHome: VibePaths.accountHome), isDirectory: true)
        let store: any WindowKeyStore = shots != nil ? MemoryWindowKeyStore(existing: true) : AppWindowKeyStore()
        // The Enclave signs the approvals; a Mac without one falls back to the window's own key and the node's own Touch ID.
        let signer: any ApprovalSigner
        if shots != nil { signer = MemoryEnclaveSigner() } else if SecureEnclave.isAvailable { signer = EnclaveApprovalSigner() } else { signer = SoftwareApprovalSigner(store: store) }
        controller = WindowController(root: root, store: store, signer: signer, expectedPort: scratch == nil ? Int(NodeWeb.port) : nil,
                                      fixedPage: shots.flatMap { URL(string: $0.page) })
        NSApp.mainMenu = menu()
        if let shots {
            Task { @MainActor in await Shots.run(controller: controller, folder: shots.folder); NSApp.terminate(nil) }
        } else {
            controller.start()
            NSApp.activate(ignoringOtherApps: true)
        }
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }

    private func menu() -> NSMenu {
        let main = NSMenu()
        let appItem = NSMenuItem()
        main.addItem(appItem)
        let app = NSMenu()
        app.addItem(withTitle: "About Vibe Node", action: #selector(about), keyEquivalent: "").target = self
        loginItem = NSMenuItem(title: "Open at Login", action: #selector(toggleLogin), keyEquivalent: "")
        loginItem.target = self
        app.addItem(.separator())
        app.addItem(loginItem)
        app.addItem(.separator())
        app.addItem(withTitle: "Hide Vibe Node", action: #selector(NSApplication.hide(_:)), keyEquivalent: "h")
        app.addItem(withTitle: "Quit Vibe Node", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        app.delegate = nil
        appItem.submenu = app
        let editItem = NSMenuItem()
        main.addItem(editItem)
        let edit = NSMenu(title: "Edit")
        for (title, action, key) in [("Cut", #selector(NSText.cut(_:)), "x"), ("Copy", #selector(NSText.copy(_:)), "c"), ("Paste", #selector(NSText.paste(_:)), "v"),
                                     ("Select All", #selector(NSText.selectAll(_:)), "a")] {
            edit.addItem(withTitle: title, action: action, keyEquivalent: key)
        }
        editItem.submenu = edit
        let viewItem = NSMenuItem()
        main.addItem(viewItem)
        let view = NSMenu(title: "View")
        view.addItem(withTitle: "Reload", action: #selector(reload), keyEquivalent: "r").target = self
        viewItem.submenu = view
        return main
    }

    func menuNeedsUpdate() { loginItem.state = controller.opensAtLogin ? .on : .off }

    @objc func toggleLogin() {
        controller.setOpensAtLogin(!controller.opensAtLogin)
        loginItem.state = controller.opensAtLogin ? .on : .off
    }

    @objc func reload() { controller.web.reload(); controller.look() }

    @objc func about() {
        let alert = NSAlert()
        alert.messageText = "Vibe Node"
        alert.informativeText = "The node's page in its own window.\nThis window's \(controller.keyLine).\nIt leaves the old VibeSwitcher app alone."
        alert.runModal()
    }
}

let arguments = CommandLine.arguments
let shots: (String, String)? = arguments.count == 4 && arguments[1] == "--shots" ? (arguments[2], arguments[3]) : nil
let application = NSApplication.shared
let delegate = Delegate(shots: shots)
application.delegate = delegate
application.setActivationPolicy(shots == nil ? .regular : .accessory)
application.run()
