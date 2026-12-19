import AppKit
import UserNotifications

/// The menu-bar item: the count of what needs the owner (the node's open cards and the approvals it holds for the owner's sheet),
/// the titles of the approvals, and a macOS notification for each new one. Clicking a title or a notification opens its sheet.
@MainActor
final class MenuBar: NSObject, UNUserNotificationCenterDelegate {
    private let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
    private var titles: [(nonce: String, headline: String)] = []
    var openSheet: ((String?) -> Void)?
    var openWindow: (() -> Void)?
    private var notified: Set<String> = []
    private var lastNeeds = 0
    private var asked = false

    override init() {
        super.init()
        item.button?.image = NSImage(systemSymbolName: "checkmark.shield", accessibilityDescription: "Vibe Node")
        item.button?.imagePosition = .imageLeading
        update(needs: 0, approvals: [])
        // Notifications need a bundle: a bare executable (a test, a script) has none, and its center asserts.
        if Bundle.main.bundleURL.pathExtension == "app" { UNUserNotificationCenter.current().delegate = self }
    }

    /// The count and the menu. A notification for each approval not seen before, and for a rise in the node's open cards.
    func update(needs: Int, approvals: [(nonce: String, headline: String)]) {
        titles = approvals
        let total = needs + approvals.count
        item.button?.title = total > 0 ? " \(total)" : ""
        let menu = NSMenu()
        menu.addItem(withTitle: total == 0 ? "Nothing needs you" : "\(total) need\(total == 1 ? "s" : "") you", action: nil, keyEquivalent: "").isEnabled = false
        for entry in approvals {
            let row = NSMenuItem(title: entry.headline, action: #selector(choose(_:)), keyEquivalent: "")
            row.target = self
            row.representedObject = entry.nonce
            menu.addItem(row)
        }
        if needs > 0 {
            let cards = NSMenuItem(title: "\(needs) open card\(needs == 1 ? "" : "s") in the node's page", action: #selector(chooseWindow), keyEquivalent: "")
            cards.target = self
            menu.addItem(cards)
        }
        menu.addItem(.separator())
        let open = NSMenuItem(title: "Open Vibe Node", action: #selector(chooseWindow), keyEquivalent: "")
        open.target = self
        menu.addItem(open)
        item.menu = menu
        for entry in approvals where !notified.contains(entry.nonce) {
            notified.insert(entry.nonce)
            notify(title: "Needs your approval", body: entry.headline, id: entry.nonce)
        }
        if needs > lastNeeds { notify(title: "Needs you", body: "\(needs) open card\(needs == 1 ? "" : "s") in the node's page", id: "cards-\(needs)") }
        lastNeeds = needs
    }

    private func notify(title: String, body: String, id: String) {
        guard Bundle.main.bundleURL.pathExtension == "app" else { return }
        let center = UNUserNotificationCenter.current()
        if !asked {
            asked = true
            center.requestAuthorization(options: [.alert, .sound]) { _, _ in }
        }
        let content = UNMutableNotificationContent()
        content.title = title
        content.body = body
        content.userInfo = ["nonce": id]
        center.add(UNNotificationRequest(identifier: id, content: content, trigger: nil))
    }

    @objc private func choose(_ sender: NSMenuItem) { openSheet?(sender.representedObject as? String) }
    @objc private func chooseWindow() { openWindow?() }

    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse) async {
        let nonce = response.notification.request.content.userInfo["nonce"] as? String
        await MainActor.run { openSheet?(nonce) }
    }

    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification) async -> UNNotificationPresentationOptions {
        [.banner, .sound]
    }
}
