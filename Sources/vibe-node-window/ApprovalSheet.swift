import AppKit
import VibeNode

/// The native sheet for one description the node holds (docs/superpowers/specs/2026-12-08-v2-mac-window.md, Rule 1). Every word
/// in it is the node's, from `approval.pending` over the app's own socket: the page's text never reaches it. What an agent wrote
/// is under "The lead says", apart; what loosens a rule is amber; the one fingerprint signs exactly what is shown (Rule 2).
@MainActor
final class ApprovalSheet {
    let panel: NSPanel
    private(set) var description: ApprovalDescription
    var onApprove: (() -> Void)?
    var onDecline: (() -> Void)?
    private let approve: NSButton
    private let status = NSTextField(labelWithString: "")

    init(_ description: ApprovalDescription, signerLabel: String, enclave: Bool) {
        self.description = description
        approve = NSButton(title: enclave ? "Approve with fingerprint" : "Approve", target: nil, action: nil)
        panel = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 540, height: 400), styleMask: [.titled], backing: .buffered, defer: true)
        panel.title = "Approval"
        let root = NSView(frame: panel.contentRect(forFrameRect: panel.frame))

        let title = NSTextField(wrappingLabelWithString: description.headline)
        title.font = .systemFont(ofSize: 17, weight: .semibold)
        title.maximumNumberOfLines = 3
        let digest = String(ApprovalSignature.digest(description).prefix(16))
        let where_ = [description.project.map { "Project \($0)" }, "Node \(description.node) on \(description.machine)"].compactMap { $0 }.joined(separator: " · ")
        let sub = NSTextField(wrappingLabelWithString: "\(where_)\nWhat you sign: \(digest.prefix(8))-\(digest.suffix(8))")
        sub.font = .systemFont(ofSize: 12)
        sub.textColor = .secondaryLabelColor

        var rows: [NSView] = [title, sub]
        if !description.items.isEmpty {
            let itemsStack = NSStackView(views: description.items.map { Self.card(for: $0) })
            itemsStack.orientation = .vertical
            itemsStack.alignment = .leading
            itemsStack.spacing = 12
            itemsStack.translatesAutoresizingMaskIntoConstraints = false
            for view in itemsStack.arrangedSubviews {
                view.widthAnchor.constraint(equalTo: itemsStack.widthAnchor).isActive = true
            }
            let scroll = NSScrollView()
            scroll.hasVerticalScroller = true
            scroll.drawsBackground = false
            scroll.borderType = .noBorder
            scroll.documentView = itemsStack
            scroll.translatesAutoresizingMaskIntoConstraints = false
            itemsStack.widthAnchor.constraint(equalTo: scroll.contentView.widthAnchor).isActive = true
            itemsStack.layoutSubtreeIfNeeded()
            let preferredHeight = min(360, max(60, itemsStack.fittingSize.height))
            scroll.heightAnchor.constraint(equalToConstant: preferredHeight).isActive = true
            rows.append(scroll)
        }
        if description.summarised {
            let note = NSTextField(wrappingLabelWithString: "Shortened by the node: only the context beside the act. What the act does is shown whole.")
            note.font = .systemFont(ofSize: 12)
            note.textColor = .secondaryLabelColor
            rows.append(note)
        }
        let presence = NSTextField(wrappingLabelWithString: "Presence: \(signerLabel)")
        presence.font = .systemFont(ofSize: 11)
        presence.textColor = .tertiaryLabelColor
        rows.append(presence)

        let decline = NSButton(title: "Not now", target: nil, action: nil)
        decline.keyEquivalent = "\u{1b}"
        // Return is no one's default: an Approve is clicked (a stray Return, typed to something else, must never open a fingerprint prompt).
        status.font = .systemFont(ofSize: 12)
        status.textColor = .secondaryLabelColor
        let buttons = NSStackView(views: [status, NSView(), decline, approve])
        buttons.orientation = .horizontal
        buttons.spacing = 10
        rows.append(buttons)

        let stack = NSStackView(views: rows)
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 12
        stack.translatesAutoresizingMaskIntoConstraints = false
        root.addSubview(stack)
        NSLayoutConstraint.activate([stack.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 22), stack.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -22),
                                     stack.topAnchor.constraint(equalTo: root.topAnchor, constant: 20), stack.bottomAnchor.constraint(equalTo: root.bottomAnchor, constant: -18),
                                     root.widthAnchor.constraint(equalToConstant: 540)])
        for row in rows { row.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true }
        decline.target = self
        decline.action = #selector(declined)
        approve.target = self
        approve.action = #selector(approved)
        panel.contentView = root
        root.layoutSubtreeIfNeeded()
        panel.setContentSize(root.fittingSize)
    }

    /// One act: its words, amber for each rule it loosens, the lead's text apart.
    private static func card(for item: ApprovalItem) -> NSView {
        let box = NSStackView()
        box.orientation = .vertical
        box.alignment = .leading
        box.spacing = 8
        let phrase = NSTextField(wrappingLabelWithString: item.phrase.prefix(1).uppercased() + item.phrase.dropFirst())
        phrase.font = .systemFont(ofSize: 14, weight: .semibold)
        box.addArrangedSubview(phrase)
        let card = NSTextField(wrappingLabelWithString: item.card)
        card.font = .systemFont(ofSize: 13)
        card.isSelectable = true
        box.addArrangedSubview(card)
        if !item.context.isEmpty {
            let context = NSTextField(wrappingLabelWithString: item.context)
            context.font = .systemFont(ofSize: 12)
            context.textColor = .secondaryLabelColor
            box.addArrangedSubview(context)
        }
        if let content = item.content {
            // The SHA-256 of the exact content the acting node computed, shortened; the commit beside it. What the fingerprint signs includes it.
            let line = NSTextField(wrappingLabelWithString: "Content sha256 \(content.short)" + (content.commit.map { "  ·  commit \($0.prefix(12))" } ?? ""))
            line.font = .monospacedSystemFont(ofSize: 11, weight: .regular)
            line.textColor = .secondaryLabelColor
            line.isSelectable = true
            box.addArrangedSubview(line)
        }
        for rule in item.loosens { box.addArrangedSubview(tinted("⚠︎  " + rule, color: .systemOrange, weight: .medium)) }
        if !item.agentText.isEmpty {
            let header = NSTextField(labelWithString: "The lead says (written by an agent, not by this node):")
            header.font = .systemFont(ofSize: 11, weight: .medium)
            header.textColor = .secondaryLabelColor
            box.addArrangedSubview(header)
            for text in item.agentText {
                let quote = NSTextField(wrappingLabelWithString: "“\(text)”")
                quote.font = NSFontManager.shared.convert(.systemFont(ofSize: 12), toHaveTrait: .italicFontMask)
                quote.isSelectable = true
                box.addArrangedSubview(tintedBox(quote, color: .tertiaryLabelColor, alpha: 0.12))
            }
        }
        for view in box.arrangedSubviews { view.widthAnchor.constraint(equalTo: box.widthAnchor).isActive = true }
        return box
    }

    private static func tinted(_ text: String, color: NSColor, weight: NSFont.Weight) -> NSView {
        let label = NSTextField(wrappingLabelWithString: text)
        label.font = .systemFont(ofSize: 12, weight: weight)
        return tintedBox(label, color: color, alpha: 0.18)
    }

    private static func tintedBox(_ inner: NSView, color: NSColor, alpha: CGFloat) -> NSView {
        let box = TintedBox(color: color, alpha: alpha)
        inner.translatesAutoresizingMaskIntoConstraints = false
        box.addSubview(inner)
        NSLayoutConstraint.activate([inner.leadingAnchor.constraint(equalTo: box.leadingAnchor, constant: 10), inner.trailingAnchor.constraint(equalTo: box.trailingAnchor, constant: -10),
                                     inner.topAnchor.constraint(equalTo: box.topAnchor, constant: 7), inner.bottomAnchor.constraint(equalTo: box.bottomAnchor, constant: -7)])
        return box
    }

    func working(_ text: String) {
        status.stringValue = text
        approve.isEnabled = false
    }

    func failed(_ text: String) {
        status.stringValue = text
        status.textColor = .systemRed
        approve.isEnabled = true
    }

    @objc private func approved() { onApprove?() }
    @objc private func declined() { onDecline?() }
}

/// A rounded fill that follows light and dark: the colour is resolved when it draws, not when it was made.
private final class TintedBox: NSView {
    private let color: NSColor
    private let alpha: CGFloat
    init(color: NSColor, alpha: CGFloat) {
        self.color = color
        self.alpha = alpha
        super.init(frame: .zero)
        wantsLayer = true
        layer?.cornerRadius = 7
    }
    required init?(coder: NSCoder) { fatalError("no coder") }
    override func updateLayer() {
        effectiveAppearance.performAsCurrentDrawingAppearance { layer?.backgroundColor = color.withAlphaComponent(alpha).cgColor }
    }
    override var wantsUpdateLayer: Bool { true }
}
