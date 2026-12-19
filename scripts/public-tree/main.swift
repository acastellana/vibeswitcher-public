// The scrub's command line, compiled by scripts/public-tree.sh with Sources/VibeCore/PublicTree.swift (one engine for
// the tool and PublicTreeLintTests).
//   public-tree scrub DIR TABLE   rewrites the tree at DIR in place into the public one; lists what it couldn't fix
//                                 (refused for a folder holding .git or .build: only a fresh tree)
//   public-tree lint DIR TABLE    lists every listed fact in the tree at DIR, "path:line (kind)"; no change
//   (lint in a repository reads the files git tracks or would add, as the other lints do; elsewhere every file)
// Each exits 1 when it lists anything, 2 on a bad call or table.
// SHA256 for PublicTree.swift too: in the package PlatformExport.swift exports it, and swiftc alone has CryptoKit (the Mac).
@_exported import CryptoKit
import Foundation

let arguments = CommandLine.arguments
guard arguments.count == 4, ["scrub", "lint"].contains(arguments[1]) else {
    FileHandle.standardError.write(Data("usage: public-tree scrub|lint DIR TABLE\n".utf8))
    exit(2)
}
let root = URL(fileURLWithPath: arguments[2])
let table: PublicTree.Table
do { table = try PublicTree.Table(contentsOf: URL(fileURLWithPath: arguments[3])) } catch {
    FileHandle.standardError.write(Data("public-tree: the table: \(error)\n".utf8))
    exit(2)
}
var found: [PublicTree.Finding] = []
if arguments[1] == "scrub" {
    // Only a fresh tree (the script's archive): a checkout's .git or a build's .build would be rewritten with it.
    for inside in [".git", ".build"] where FileManager.default.fileExists(atPath: root.appendingPathComponent(inside).path) {
        FileHandle.standardError.write(Data("public-tree: \(root.path) holds \(inside): scrub a fresh tree (scripts/public-tree.sh makes one)\n".utf8))
        exit(2)
    }
    do { found = try PublicTree.scrub(tree: root, table: table) } catch {
        FileHandle.standardError.write(Data("public-tree: \(error)\n".utf8))
        exit(2)
    }
} else {
    // In a repository, the files a commit could carry (tracked, or new and not ignored: no .build); else every file.
    let git = Process()
    git.executableURL = URL(fileURLWithPath: "/usr/bin/git")
    git.arguments = ["ls-files", "-z", "--cached", "--others", "--exclude-standard"]
    git.currentDirectoryURL = root
    let pipe = Pipe()
    git.standardOutput = pipe
    git.standardError = FileHandle.nullDevice
    var paths: [String]?
    if FileManager.default.fileExists(atPath: root.appendingPathComponent(".git").path), (try? git.run()) != nil {
        let listed = pipe.fileHandleForReading.readDataToEndOfFile()
        git.waitUntilExit()
        if git.terminationStatus == 0 {
            paths = Set(String(decoding: listed, as: UTF8.self).split(separator: "\0").map(String.init)).sorted()
        }
    }
    for path in paths ?? PublicTree.files(under: root) where path != PublicTree.marker {
        if table.drops(path) || table.keeps(path) {
            found += table.findings(in: "", path: path)
            continue
        }
        let data = FileManager.default.contents(atPath: root.appendingPathComponent(path).path) ?? Data()
        found += table.findings(in: PublicTree.text(of: data).text, path: path)
    }
}
for finding in found { print(finding) }
exit(found.isEmpty ? 0 : 1)
