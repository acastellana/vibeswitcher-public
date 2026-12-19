import AppKit
import VibeNode

/// What the window shows when it isn't the page (docs/superpowers/specs/2026-12-08-v2-mac-window.md): plain words, one
/// command to copy when the node isn't running, one button to pair. Colours are the system's, so light and dark follow it.
final class StatusView: NSView {
    private let title = NSTextField(labelWithString: "")
    private let detail = NSTextField(wrappingLabelWithString: "")
    private let command = NSTextField(labelWithString: "")
    private let commandBox = NSView()
    private let copy = NSButton(title: "Copy", target: nil, action: nil)
    private let primary = NSButton(title: "", target: nil, action: nil)
    private let spinner = NSProgressIndicator()
    var onPair: (() -> Void)?
    private var commandText = ""

    override init(frame: NSRect) {
        super.init(frame: frame)
        title.font = .systemFont(ofSize: 22, weight: .semibold)
        title.alignment = .center
        detail.font = .systemFont(ofSize: 14)
        detail.textColor = .secondaryLabelColor
        detail.alignment = .center
        detail.maximumNumberOfLines = 0
        command.font = .monospacedSystemFont(ofSize: 14, weight: .regular)
        command.isSelectable = true
        commandBox.wantsLayer = true
        commandBox.layer?.cornerRadius = 8
        commandBox.layer?.backgroundColor = NSColor.quaternaryLabelColor.cgColor
        copy.target = self
        copy.action = #selector(copyCommand)
        copy.bezelStyle = .rounded
        primary.target = self
        primary.action = #selector(pair)
        primary.bezelStyle = .rounded
        primary.keyEquivalent = "\r"
        spinner.style = .spinning
        spinner.controlSize = .small
        let row = NSStackView(views: [command, copy])
        row.orientation = .horizontal
        row.spacing = 12
        row.edgeInsets = NSEdgeInsets(top: 10, left: 14, bottom: 10, right: 10)
        row.translatesAutoresizingMaskIntoConstraints = false
        commandBox.addSubview(row)
        NSLayoutConstraint.activate([row.leadingAnchor.constraint(equalTo: commandBox.leadingAnchor), row.trailingAnchor.constraint(equalTo: commandBox.trailingAnchor),
                                     row.topAnchor.constraint(equalTo: commandBox.topAnchor), row.bottomAnchor.constraint(equalTo: commandBox.bottomAnchor)])
        let stack = NSStackView(views: [spinner, title, detail, commandBox, primary])
        stack.orientation = .vertical
        stack.alignment = .centerX
        stack.spacing = 14
        stack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(stack)
        NSLayoutConstraint.activate([stack.centerXAnchor.constraint(equalTo: centerXAnchor), stack.centerYAnchor.constraint(equalTo: centerYAnchor, constant: -20),
                                     stack.widthAnchor.constraint(lessThanOrEqualToConstant: 460), detail.widthAnchor.constraint(lessThanOrEqualToConstant: 440)])
    }

    required init?(coder: NSCoder) { fatalError("no coder") }

    override func viewDidChangeEffectiveAppearance() {
        commandBox.layer?.backgroundColor = NSColor.quaternaryLabelColor.cgColor
    }

    @objc private func copyCommand() {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(commandText, forType: .string)
    }

    @objc private func pair() { onPair?() }

    /// Shows `screen` (anything but the page).
    func show(_ screen: WindowScreen) {
        spinner.stopAnimation(nil)
        spinner.isHidden = true
        commandBox.isHidden = true
        primary.isHidden = true
        primary.isEnabled = true
        switch screen {
        case .notRunning(let why):
            title.stringValue = "The node isn't running."
            detail.stringValue = "Start it in a terminal, and this window opens its page by itself.\n\(why)"
            commandText = WindowModel.startCommand
            command.stringValue = commandText
            commandBox.isHidden = false
        case .opening:
            title.stringValue = "The node is up."
            detail.stringValue = "Opening its page…"
            spinner.isHidden = false
            spinner.startAnimation(nil)
        case .pair(let why):
            title.stringValue = "Pair this window with the node"
            detail.stringValue = (why.map { $0 + "\n\n" } ?? "") + "One fingerprint, once. From then on this window is yours: each approval you click here asks for your fingerprint on the Mac."
            primary.title = "Pair this window"
            primary.isHidden = false
        case .pairing:
            title.stringValue = "Waiting for your fingerprint…"
            detail.stringValue = "The Mac is asking: pair this window with the node."
            spinner.isHidden = false
            spinner.startAnimation(nil)
            primary.title = "Pair this window"
            primary.isHidden = false
            primary.isEnabled = false
        case .page:
            break
        }
    }

    /// While the Mac's dialog is up: the id of this window's key, to compare with the one the dialog names.
    func pairing(keyID: String) {
        detail.stringValue = "The Mac is asking: pair this window with the node. Its dialog must name key \(keyID); if it names another, decline."
    }
}
