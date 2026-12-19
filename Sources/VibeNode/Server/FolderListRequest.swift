import Foundation
import VibeCore

/// `folder.list` (the v2 design's "Browsing the node's folders"): the sub-folders of one folder of the node's home, for
/// the page's folder picker. A read of the user's own (`KindSpec`: a terminal's, or a page's that acts; never a page
/// that only reads, nor a session's process: each is refused before this runs). What it lists and what it refuses is
/// `FolderLister`'s; here is what bounds it as a request:
///
/// - **Off the requests' queue.** The listing runs on a worker of its own (`folderWork`), so a slow disk holds no
///   other request.
/// - **A deadline.** A listing that hasn't answered in `folderListWait` seconds is answered without it (a dead network
///   mount, a consent dialog nobody is there for); the call it left behind keeps its place until it returns.
/// - **Two at once** (`folderListsAtOnce`), the ones left behind counted: one more is refused, nothing read.
/// - **Four answers,** none with a path in it (`FolderListWords`). The node's log notes a refusal by its class and
///   whether a page asked, never the folder (a page that only reads sees the masked log); a listing that answered
///   isn't logged. Nothing is recorded in the vault: it changes nothing.
extension Requests {
    /// The most `folder.list` listings under way at once.
    static let folderListsAtOnce = 2

    /// Where listings run: never the requests' queue, nor the shared pool another read waits on.
    private static let folderWork = DispatchQueue(label: "vibeswitcher.folder-list", qos: .userInitiated, attributes: .concurrent)

    /// On `queue`. `page`: an acting page asked (for the log's note).
    func folderList(_ request: NodeWire.Request, page: Bool, reply: @escaping (NodeWire.Reply) -> Void) {
        let args: WireKinds.FolderList.Args
        switch request.typedArgs(WireKinds.FolderList.Args.self) {
        case .failure(let failure): return reply(.init(re: request.id, error: failure))
        case .success(let typed): args = typed
        }
        let refuse = { [note] (words: String, what: String) in
            note("folder.list from \(page ? "a page" : "a terminal"): \(what)")
            reply(.init(re: request.id, error: .init(.refused, words)))
        }
        guard folderLists < Self.folderListsAtOnce else { return refuse(FolderListWords.busy, "refused, \(Self.folderListsAtOnce) listings under way") }
        folderLists += 1
        let ask = FolderLister.Ask(folder: args.folder, root: home, sealed: FolderLister.sealed(home: home, nodeRoot: root.path))
        // A lead's root on this node: its sub-folder is a project already (no disk read).
        let projects = Set(engine?.leads.leads.values.map(\.root) ?? [])
        let (lister, queue) = (folderLister, self.queue)
        var answered = false
        Self.folderWork.async {
            let listed = lister(ask)
            queue.async {
                self.folderLists -= 1
                guard !answered else { return }
                answered = true
                switch listed {
                case .failure(.notListed): refuse(FolderListWords.notListed, "refused, not a folder the page lists")
                case .failure(.unreadable): refuse(FolderListWords.unreadable, "refused, the folder can't be read")
                case .success(let listing):
                    let folders = listing.folders.map { folder in
                        WireKinds.FolderList.Folder(name: folder.name, repository: folder.repository,
                                                    project: folder.closed == nil && projects.contains(listing.folder + "/" + folder.name),
                                                    closed: folder.closed?.rawValue)
                    }
                    reply(.init(re: request.id, typed: WireKinds.FolderList.Result(root: listing.root, folder: listing.folder, folders: folders, more: listing.more)))
                }
            }
        }
        queue.asyncAfter(deadline: .now() + folderListWait) {
            guard !answered else { return }
            answered = true
            refuse(FolderListWords.slow, "not answered in time: its call is left to return")
        }
    }
}

/// `folder.list`'s refusals, as the page shows them: one sentence each, no path in any, and the same sentence for
/// everything `FolderLister` refuses as not listed, whether or not the thing asked for is there.
public enum FolderListWords {
    public static let notListed = "The page lists only folders inside your home that aren't hidden, links or other disks. A folder elsewhere: type its path."
    public static let unreadable = "This folder can't be read by the node. You can still type its path."
    public static let slow = "The node's disk didn't answer in time. You can still type the path."
    public static let busy = "Two folder listings are under way: ask again in a moment."
}
