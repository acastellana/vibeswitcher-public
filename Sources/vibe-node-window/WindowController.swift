import AppKit
import ServiceManagement
import VibeCore
import VibeNode
import WebKit

/// The Mac window (docs/superpowers/specs/2026-12-08-v2-mac-window.md): one web view of the node's own page, or, while the
/// node isn't running or the window isn't paired, the plain state that says so. The node is located from its own answers
/// (`status` over its socket), never a guessed port; the node is never started or restarted from here.
@MainActor
final class WindowController: NSObject, WKNavigationDelegate, WKUIDelegate, WKScriptMessageHandlerWithReply, NSWindowDelegate {
    let window: NSWindow
    let web: WKWebView
    let status = StatusView(frame: .zero)
    private let socket: String
    /// Who may answer for the node (`NodePeerRule`): the screenshots' fixed page asks no node, so it asks nothing.
    private let rule: NodePeerRule
    let store: any WindowKeyStore
    let signer: any ApprovalSigner
    let menuBar = MenuBar()
    private var model: WindowModel
    /// The descriptions the node holds for the owner, as of the last read; the one the sheet shows; and those answered.
    private var held: [ApprovalDescription] = []
    private var sheet: ApprovalSheet?
    private var answered: Set<String> = []
    private var approvalTimer: Timer?
    private var needs = 0
    private(set) var screen: WindowScreen = .opening
    /// The node's page address now, nil whenever the window isn't showing it: the one origin the view may load.
    private(set) var allowed: URL?
    private var loadedGeneration: Int?
    private var timer: Timer?
    private var looking = false
    private let clock = Platform.Clock.awakeSeconds
    private let origin = OriginBox()
    private var bridge: WindowBridge!
    /// A fixed page address for the screenshots' mock (`--shots`): no node is asked.
    private let fixedPage: URL?
    var fixedPageURL: URL { fixedPage ?? URL(string: "about:blank")! }

    init(root: URL, store: any WindowKeyStore, signer: any ApprovalSigner, expectedPort: Int?, fixedPage: URL? = nil, rule: NodePeerRule = .installed) {
        socket = WindowNodeClient.socketPath(root: root)
        self.rule = fixedPage == nil ? rule : .unchecked
        self.store = store
        self.signer = signer
        self.fixedPage = fixedPage
        model = WindowModel(paired: store.publicKey() != nil || fixedPage != nil, expectedPort: expectedPort)
        let configuration = WKWebViewConfiguration()
        // Nothing the page stores outlives the process: the key is not in the web view.
        configuration.websiteDataStore = .nonPersistent()
        configuration.preferences.javaScriptCanOpenWindowsAutomatically = false
        web = WKWebView(frame: .zero, configuration: configuration)
        window = FreeWindow(contentRect: NSRect(x: 0, y: 0, width: 1180, height: 780), styleMask: [.titled, .closable, .miniaturizable, .resizable],
                          backing: .buffered, defer: false)
        super.init()
        let (socket, rule) = (socket, self.rule)
        bridge = WindowBridge(store: store, origin: { [origin] in origin.value },
                              ended: { [weak self] in DispatchQueue.main.async { self?.keyEnded() } },
                              serving: { [origin] in
                                  // Before each proof: the socket's peer is still the node and it still serves the page's port.
                                  guard let port = origin.value.flatMap({ $0.split(separator: ":").last }).flatMap({ Int($0) }) else { return nil }
                                  return WindowNodeClient.servingRefusal(socket: socket, port: port, rule: rule)
                              })
        configuration.userContentController.addUserScript(WKUserScript(source: WindowShim.source, injectionTime: .atDocumentStart, forMainFrameOnly: true))
        configuration.userContentController.addScriptMessageHandler(self, contentWorld: .page, name: WindowShim.name)
        web.navigationDelegate = self
        web.uiDelegate = self
        web.setValue(false, forKey: "drawsBackground")
        status.onPair = { [weak self] in self?.pair() }
        window.title = "Vibe Node"
        window.delegate = self
        window.isReleasedWhenClosed = false
        window.setFrameAutosaveName("VibeNodeWindow")
        let content = NSView(frame: window.contentLayoutRect)
        for view in [status, web] as [NSView] {
            view.frame = content.bounds
            view.autoresizingMask = [.width, .height]
            content.addSubview(view)
        }
        web.isHidden = true
        window.contentView = content
        window.center()
        menuBar.openWindow = { [weak self] in self?.bringForward() }
        menuBar.openSheet = { [weak self] nonce in self?.bringForward(); self?.presentSheet(nonce: nonce) }
    }

    func start() {
        window.makeKeyAndOrderFront(nil)
        look()
        schedule()
        scheduleApprovals()
    }

    func bringForward() {
        NSApp.activate(ignoringOtherApps: true)
        window.makeKeyAndOrderFront(nil)
    }

    private func schedule() {
        timer?.invalidate()
        let every: TimeInterval = { if case .page = screen { return 2 }; if case .notRunning = screen { return 5 }; return 2 }()
        timer = Timer.scheduledTimer(withTimeInterval: every, repeats: false) { [weak self] _ in
            Task { @MainActor in self?.look(); self?.schedule() }
        }
    }

    /// One look at the node, off the main thread, then the screen for it.
    func look() {
        if let fixedPage { return show(.page(url: fixedPage, generation: 1)) }
        guard !looking else { return }
        looking = true
        let (socket, rule) = (socket, rule)
        DispatchQueue.global(qos: .utility).async { [weak self] in
            let probe = WindowNodeClient.look(socket: socket, rule: rule)
            DispatchQueue.main.async {
                guard let self else { return }
                self.looking = false
                self.apply(probe)
            }
        }
    }

    func apply(_ probe: WindowProbe) {
        if case .up(let facts) = probe { needs = facts.needs } else { needs = 0 }
        show(model.screen(for: probe, now: clock()))
    }

    /// Puts `next` on the window: the page loads (again) when the node is another one or the view wasn't showing it.
    func show(_ next: WindowScreen) {
        screen = next
        switch next {
        case .page(let url, let generation):
            allowed = url
            origin.value = WindowAddress.origin(port: url.port ?? 0)
            if loadedGeneration != generation || web.isHidden {
                loadedGeneration = generation
                web.load(URLRequest(url: url))
            }
            web.isHidden = false
            status.isHidden = true
        default:
            // The page is dropped: its state is never kept across a restart or a switch.
            if loadedGeneration != nil { web.load(URLRequest(url: URL(string: "about:blank")!)) }
            loadedGeneration = nil
            allowed = nil
            origin.value = nil
            web.isHidden = true
            status.isHidden = false
            status.show(next)
        }
    }

    // MARK: Pairing

    func pair() {
        guard !model.pairingOpen else { return }
        model.pairing(started: true)
        show(.pairing)
        let (socket, store, signer, rule) = (socket, store, signer, rule)
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let outcome: Result<Void, WindowFailure>
            do {
                // The keys are kept across a declined try: a new key each time would be a new quiet-time clock at the node.
                let publicKey = try store.make()
                let approvalKey = signer.enclave ? try signer.publicKey() : nil
                // The key's short id on this screen and in the Mac's dialog: the owner compares the two, so a pairing that isn't this
                // window's (another process's key in the dialog) is a different id.
                if let id = store.keyID { DispatchQueue.main.async { self?.status.pairing(keyID: String(id.prefix(8))) } }
                switch WindowNodeClient.pair(socket: socket, publicKey: publicKey, holder: approvalKey == nil ? "keychain" : "secure-enclave", approvalKey: approvalKey, rule: rule) {
                case .success: outcome = .success(())
                case .failure(let failure): outcome = .failure(failure)
                }
            } catch {
                outcome = .failure(WindowFailure("\(error)"))
            }
            DispatchQueue.main.async {
                self?.model.pairingEnded(outcome)
                self?.look()
            }
        }
    }

    /// The node says the window's key isn't its (the page's `lasting-ended`): the key is forgotten, and the window pairs again.
    func keyEnded() {
        store.forget()
        (signer as? EnclaveApprovalSigner)?.forget()
        model.keyEnded()
        look()
    }

    // MARK: What the view may load

    func webView(_ webView: WKWebView, decidePolicyFor navigationAction: WKNavigationAction, decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
        switch WindowNavigation.decide(navigationAction.request.url, allowed: allowed) {
        case .load: decisionHandler(.allow)
        case .openInBrowser:
            if navigationAction.navigationType == .linkActivated, let url = navigationAction.request.url { NSWorkspace.shared.open(url) }
            decisionHandler(.cancel)
        case .cancel: decisionHandler(.cancel)
        }
    }

    /// `window.open` and `target=_blank` never make a second view.
    func webView(_ webView: WKWebView, createWebViewWith configuration: WKWebViewConfiguration, for navigationAction: WKNavigationAction,
                 windowFeatures: WKWindowFeatures) -> WKWebView? {
        let url = navigationAction.request.url
        switch WindowNavigation.decideNewWindow(url, allowed: allowed) {
        case .load: if let url { web.load(URLRequest(url: url)) }
        case .openInBrowser: if navigationAction.navigationType == .linkActivated, let url { NSWorkspace.shared.open(url) }
        case .cancel: break
        }
        return nil
    }

    // MARK: The bridge

    nonisolated func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage,
                                           replyHandler: @escaping @MainActor @Sendable (Any?, String?) -> Void) {
        let body = message.body as? [String: Any] ?? [:]
        let frame = message.frameInfo
        let main = frame.isMainFrame
        let frameURL = frame.request.url
        let originProto = frame.securityOrigin.protocol
        let originHost = frame.securityOrigin.host
        let originPort = frame.securityOrigin.port
        Task { @MainActor in
            let originMatches: Bool = {
                guard let allowed = self.allowed else { return false }
                return originProto == (allowed.scheme ?? "") && originHost == (allowed.host ?? "") && originPort == (allowed.port ?? 0)
            }()
            let trusted = main && originMatches && WindowNavigation.decide(frameURL, allowed: self.allowed) == .load && frameURL.map { self.allowed.map($0.isSameOrigin) } == true
            replyHandler(self.bridge.answer(body, frameTrusted: trusted), nil)
        }
    }

    // MARK: About, login

    var keyLine: String {
        guard let id = store.keyID else { return "no key yet (the window isn't paired)" }
        return "key \(id.prefix(8)), kept in \(store.holder == "secure-enclave" ? "the Secure Enclave" : "this Mac's login keychain"); approvals: \(signer.label)"
    }

    // MARK: Approvals (Rules 1 and 2)

    private func scheduleApprovals() {
        approvalTimer?.invalidate()
        approvalTimer = Timer.scheduledTimer(withTimeInterval: 1.5, repeats: false) { [weak self] _ in
            Task { @MainActor in self?.readApprovals(); self?.scheduleApprovals() }
        }
    }

    /// The node's descriptions, read over the app's own socket (never the page), then the sheet and the menu bar for them.
    private func readApprovals() {
        guard fixedPage == nil, case .page = screen else { held = []; menuBar.update(needs: needs, approvals: []); return }
        let (socket, ownKey, rule) = (socket, store.keyID, rule)
        DispatchQueue.global(qos: .utility).async { [weak self] in
            let list = WindowNodeClient.pending(socket: socket, key: ownKey, rule: rule)
            DispatchQueue.main.async {
                guard let self, let list else { return }
                self.held = list.filter { !self.answered.contains($0.nonce) }
                self.menuBar.update(needs: self.needs, approvals: self.held.map { ($0.nonce, $0.headline) })
                if self.sheet == nil, let next = self.held.first { self.presentSheet(nonce: next.nonce) }
                if let open = self.sheet, !list.contains(where: { $0.nonce == open.description.nonce }) { self.closeSheet() }
            }
        }
    }

    /// The sheet for `nonce` (the first held when nil or unknown).
    func presentSheet(nonce: String?) {
        guard sheet == nil, let description = held.first(where: { $0.nonce == nonce }) ?? held.first else { return }
        let made = ApprovalSheet(description, signerLabel: signer.label, enclave: signer.enclave)
        made.onDecline = { [weak self] in self?.answer(description, approve: false) }
        made.onApprove = { [weak self] in self?.answer(description, approve: true) }
        sheet = made
        window.beginSheet(made.panel)
    }

    private func closeSheet() {
        guard let sheet else { return }
        window.endSheet(sheet.panel)
        self.sheet = nil
    }

    /// The owner pressed a button: Approve signs the description exactly as shown (the Enclave asks the finger, its first line the
    /// sheet's first line); Not now tells the node no. The node's answer, or its refusal in its words, is shown in the sheet.
    private func answer(_ description: ApprovalDescription, approve: Bool) {
        let (socket, signer, rule) = (socket, signer, rule)
        guard approve else {
            answered.insert(description.nonce)
            if sheet?.description.nonce == description.nonce { closeSheet() }
            DispatchQueue.global(qos: .userInitiated).async { _ = WindowNodeClient.give(socket: socket, nonce: description.nonce, signature: nil, rule: rule) }
            return
        }
        if sheet?.description.nonce == description.nonce {
            sheet?.working(signer.enclave ? "Waiting for your fingerprint…" : "Asking the node…")
        }
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let message = ApprovalSignature.message(description)
            var failure: String?
            switch signer.sign(message, reasonLines: description.reasonLines) {
            case .failure(let declined):
                // The Enclave's dialog was cancelled (or failed): the node is told no, so it starts the key's quiet time and the next sheet
                // doesn't come at once; the sheet closes with the owner's answer.
                _ = WindowNodeClient.give(socket: socket, nonce: description.nonce, signature: nil, rule: rule)
                failure = nil
                _ = declined
            case .success(let signature):
                if case .failure(let refused) = WindowNodeClient.give(socket: socket, nonce: description.nonce, signature: signature, rule: rule) { failure = refused.text }
            }
            DispatchQueue.main.async {
                guard let self else { return }
                let sameSheet = self.sheet?.description.nonce == description.nonce
                if let failure {
                    if sameSheet { self.sheet?.failed(failure) }
                } else {
                    self.answered.insert(description.nonce)
                    if sameSheet { self.closeSheet() }
                }
            }
        }
    }

    var opensAtLogin: Bool { SMAppService.mainApp.status == .enabled }

    func setOpensAtLogin(_ on: Bool) {
        do { if on { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() } } catch {
            let alert = NSAlert()
            alert.messageText = "Couldn't change Open at Login"
            alert.informativeText = "\(error.localizedDescription)"
            alert.runModal()
        }
    }

    func windowShouldClose(_ sender: NSWindow) -> Bool {
        // Closing the window quits: one window, one app.
        NSApp.terminate(nil)
        return true
    }
}

private extension URL {
    func isSameOrigin(_ other: URL) -> Bool { WindowNavigation.sameOrigin(self, other) }
}

/// The node's origin as the app located it, read by the bridge from any thread.
final class OriginBox: @unchecked Sendable {
    private let lock = NSLock()
    private var held: String?
    var value: String? {
        get { lock.withLock { held } }
        set { lock.withLock { held = newValue } }
    }
}

/// A window that stays where it is put: the shots' render goes off screen, which AppKit would otherwise pull back on.
final class FreeWindow: NSWindow {
    override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect { frameRect }
}
