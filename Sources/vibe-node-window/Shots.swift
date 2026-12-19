import AppKit
import VibeNode
import WebKit

/// `vibe-node-window --shots DIR URL`: each state of the window in light and dark, as PNG files in DIR, the page's own
/// mock (`WebApp/serve.sh`, `?mock`) standing behind `URL` where the page is shown: no node is asked, the owner's windows
/// and sessions are never touched, and the window is never brought forward (the app is an accessory, nothing activates).
@MainActor
enum Shots {
    static func run(controller: WindowController, folder: String) async {
        try? FileManager.default.createDirectory(atPath: folder, withIntermediateDirectories: true)
        let window = controller.window
        // Off screen, transparent and never key: nothing of the owner's is covered, moved or focused (the sandbox's rule).
        window.setFrame(NSRect(x: -20_000, y: -20_000, width: 1180, height: 780), display: true)
        window.alphaValue = 0
        window.ignoresMouseEvents = true
        window.collectionBehavior = [.stationary, .ignoresCycle, .transient]
        window.orderBack(nil)
        for (name, appearance) in [("light", NSAppearance.Name.aqua), ("dark", .darkAqua)] {
            NSApp.appearance = NSAppearance(named: appearance)
            window.appearance = NSAppearance(named: appearance)
            for (state, screen) in [("not-running", WindowScreen.notRunning(why: "no server answers at the node's socket")), ("pair", .pair(why: nil)),
                                    ("pairing", .pairing), ("opening", .opening)] {
                controller.show(screen)
                try? await Task.sleep(nanoseconds: 300_000_000)
                save(controller.status, to: "\(folder)/window-\(state)-\(name).png")
            }
            let sheet = ApprovalSheet(sample, signerLabel: "your fingerprint signs this with the key this app made in the Secure Enclave; the Mac then asks once more, for the node (this node can't check where a key lives)", enclave: true)
            sheet.panel.appearance = NSAppearance(named: appearance)
            sheet.panel.contentView?.appearance = NSAppearance(named: appearance)
            sheet.panel.contentView?.layoutSubtreeIfNeeded()
            try? await Task.sleep(nanoseconds: 300_000_000)
            if let content = sheet.panel.contentView { save(content, to: "\(folder)/window-approval-sheet-\(name).png") }
            guard case .page(let url, _) = WindowScreen.page(url: controller.fixedPageURL, generation: 1) else { continue }
            controller.show(.page(url: url, generation: 1))
            await settle(controller.web)
            await snapshot(controller.web, to: "\(folder)/window-page-\(name).png")
            _ = try? await controller.web.evaluateJavaScript("location.hash = '#/network'")
            try? await Task.sleep(nanoseconds: 1_500_000_000)
            await settle(controller.web)
            await snapshot(controller.web, to: "\(folder)/window-network-\(name).png")
            _ = try? await controller.web.evaluateJavaScript("location.hash = ''")
        }
    }

    /// A made-up description with every part the sheet can show: a rule loosened (amber), a lead's words (apart), a cut text.
    static var sample: ApprovalDescription { ApprovalDescription(
        node: "local", machine: "Mac mini", project: "~/dev/wallet-manager",
        items: [ApprovalItem(kind: "config.accept", params: String(repeating: "ab", count: 32), phrase: "accept a change to a watched file",
                             card: "Accept the new .claude/settings.json in ~/dev/wallet-manager: 2 hooks added, 1 command allowed (pnpm test).",
                             context: "Held since 14:02 by the project's lead; nothing runs from it until you accept.",
                             loosens: ["Accepts a changed watched file: its new content is what runs from now on."],
                             agentText: ["I added a PostToolUse hook so tests run after each edit; it needs pnpm test allowed. It runs only in this project."],
                             content: ApprovalContent(kind: "files", sha256: "f3a9c1e27b0d44a1" + String(repeating: "5e", count: 16) + "9d1c02b7", commit: String(repeating: "4f2a", count: 10)))],
        summarised: true, nonce: "sample", expires: 0) }

    /// Until the page has drawn something (its text is longer than a splash), at most 30 s.
    static func settle(_ web: WKWebView) async {
        for _ in 0..<150 {
            let ready = (try? await web.evaluateJavaScript("document.readyState === 'complete' && document.body && document.body.innerText.length > 80")) as? Bool
            if ready == true { try? await Task.sleep(nanoseconds: 800_000_000); return }
            try? await Task.sleep(nanoseconds: 200_000_000)
        }
    }

    static func save(_ view: NSView, to path: String) {
        guard let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { return }
        // The window's own background under the view (a window supplies it in the app; a bare view has none), in the view's appearance.
        if let context = NSGraphicsContext(bitmapImageRep: rep) {
            NSGraphicsContext.saveGraphicsState()
            NSGraphicsContext.current = context
            view.effectiveAppearance.performAsCurrentDrawingAppearance {
                NSColor.windowBackgroundColor.setFill()
                NSRect(x: 0, y: 0, width: rep.pixelsWide, height: rep.pixelsHigh).fill()
            }
            NSGraphicsContext.restoreGraphicsState()
        }
        view.cacheDisplay(in: view.bounds, to: rep)
        write(rep, path)
    }

    static func snapshot(_ web: WKWebView, to path: String) async {
        let configuration = WKSnapshotConfiguration()
        if let image = try? await web.takeSnapshot(configuration: configuration), let tiff = image.tiffRepresentation, let rep = NSBitmapImageRep(data: tiff) {
            write(rep, path)
        }
    }

    private static func write(_ rep: NSBitmapImageRep, _ path: String) {
        if let png = rep.representation(using: .png, properties: [:]) { try? png.write(to: URL(fileURLWithPath: path)) }
    }
}
