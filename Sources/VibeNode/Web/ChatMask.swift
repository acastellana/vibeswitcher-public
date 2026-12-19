import Foundation

/// One chat subscription's items as a masked client was sent them: a reader on another device (`ServeReader`) and the
/// tailnet page (`TailnetMask`). A chat's appended text (`text` ops) is masked on the item's whole text, so a secret
/// split across two appends is masked as one: the items sent (the newest `ChatStream.mostItems`) are kept unmasked with
/// the text the client was sent, and an append is sent as the masked difference, or the whole item (`set`) when masking
/// changed what the client was sent before. Not thread-safe: its owner's lock.
struct ChatMask {
    /// What a value is masked with (the owner's: what it drops, what it keeps).
    typealias Mask = (NodeWire.Value) -> NodeWire.Value

    /// A chat's items by id, unmasked, each with its text as the client was sent it (masked): what its `text` ops
    /// append to.
    private var items: [String: (item: [String: NodeWire.Value], shown: String)] = [:]
    /// `items`' ids, the oldest first: past `ChatStream.mostItems` the oldest is let go (the hub's window drops old
    /// items with no `remove`), and an append to it is then refused whole.
    private var order: [String] = []

    /// How many items are held.
    var count: Int { items.count }

    /// A chat item as the client is sent it, masked; kept with the text it was sent.
    mutating func item(_ item: [String: NodeWire.Value], mask: Mask) -> NodeWire.Value {
        let shown = mask(.object(item))
        guard let id = item["id"]?.string else { return shown }
        if items.updateValue((item, shown["text"]?.string ?? ""), forKey: id) == nil { order.append(id) }
        while order.count > ChatStream.mostItems { items.removeValue(forKey: order.removeFirst()) }
        return shown
    }

    /// A chat's op as the client may get it, masked (`text`: one string's mask), its item kept; nil when it can't be
    /// told safely (an op it doesn't know, text appended to an item it wasn't sent or at another place than that item's
    /// end).
    mutating func op(_ op: NodeWire.Value, mask: Mask, text masked: (String) -> String) -> NodeWire.Value? {
        guard let fields = op.object else { return nil }
        switch fields["op"]?.string {
        case "add", "set":
            guard let item = fields["item"]?.object, item["id"]?.string != nil, let kind = fields["op"] else { return nil }
            return .object(["op": kind, "item": self.item(item, mask: mask)])
        case "remove":
            guard let id = fields["id"]?.string else { return nil }
            if items.removeValue(forKey: id) != nil { order.removeAll { $0 == id } }
            return .object(["op": .string("remove"), "id": .string(masked(id))])
        case "text":
            guard let id = fields["id"]?.string, let at = fields["at"]?.int, let append = fields["append"]?.string,
                  let held = items[id], let old = held.item["text"]?.string, at == old.utf16.count else { return nil }
            var (item, shown) = held
            item["text"] = .string(old + append)
            let now = masked(old + append)
            let (was, grown) = (shown.utf16, now.utf16)
            // The masked whole text goes on from what the client holds: the rest, appended. Otherwise (masking now hides
            // some of what it was sent, or hides less) the item whole.
            if grown.count > was.count, grown.starts(with: was), let rest = String(grown[grown.index(grown.startIndex, offsetBy: was.count)...]) {
                shown = now
                items[id] = (item, shown)
                return .object(["op": .string("text"), "id": .string(masked(id)), "at": .int(was.count), "append": .string(rest)])
            }
            return .object(["op": .string("set"), "item": self.item(item, mask: mask)])
        default: return nil
        }
    }
}
