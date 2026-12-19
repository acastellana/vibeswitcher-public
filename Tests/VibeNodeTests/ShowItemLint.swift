import Foundation
import Testing
@testable import VibeNode

/// A show leaves the tray one way only (the errands design's slice 1a): `ShowItem.trayValue`, read where the user's
/// clients get it (the `shows` stream, `show.list`, the wire's samples); `ShowItem` is no `Codable`; no file outside the
/// shows' own and the files that wire them names it; and nothing in the shows' folder writes a file (a show is held in
/// memory only: the only file is the filer's pair, which the node reads and removes). Comments don't count.
struct ShowItemLint {
    @Test func onlyTheViewEncodesIt() throws {
        let sources = try ErrandCardLint.sources()
        #expect(sources.count > 100, "read the sources")
        let shows = "Sources/VibeNode/Shows/"
        let wiring: Set<String> = ["Sources/VibeNode/Server/ShowRequests.swift", "Sources/VibeNode/Server/NodeLive.swift",
                                   "Sources/VibeNode/Live/Wire/WireSchema.swift", "Sources/VibeNode/Live/Wire/WireVectors.swift",
                                   "Sources/vibeswitcher-cli/Shows.swift"]
        for (path, code) in sources {
            #expect(!ErrandCardLint.matches(#"(struct|extension)\s+ShowItem\b[^{]*\b(Codable|Encodable|Decodable)\b"#, code), "\(path) makes a show Codable")
            if ErrandCardLint.matches(#"\bShowItem\b"#, code) {
                #expect(path.hasPrefix(shows) || wiring.contains(path), "\(path) names ShowItem")
            }
            if ErrandCardLint.matches(#"\.trayValue\b"#, code) {
                #expect(["Sources/VibeNode/Server/ShowRequests.swift", "Sources/VibeNode/Server/NodeLive.swift",
                         "Sources/VibeNode/Live/Wire/WireVectors.swift", "Sources/VibeNode/Live/Wire/WireSchema.swift"].contains(path), "\(path) reads a show's trayValue")
            }
            if path.hasPrefix(shows) {
                for writer in [#"JSONEncoder\(\)"#, #"writePrivate"#, #"\.write\(to:"#, #"createFile"#, #"FileHandle\(forWriting"#, #"\bopen\([^)]*O_(WRONLY|RDWR|CREAT)"#] {
                    #expect(!ErrandCardLint.matches(writer, code), "\(path) writes (\(writer)): a show is held in memory only")
                }
            }
        }
    }
}
