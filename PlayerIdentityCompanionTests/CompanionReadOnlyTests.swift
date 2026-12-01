import XCTest
import PlayerIdentityShared

/// §95.7-1: the iPhone never writes into the sync folder — not when choosing it, reading it, refreshing in the
/// background, notifying, querying a server, nor on a damaged / missing file or a stale bookmark.
@MainActor
final class CompanionReadOnlyTests: XCTestCase {
    func testNoFlowWritesIntoTheSyncFolder() async throws {
        let harness = CompanionHarness(responder: { _ in [ServerQueryTests.sourceReply(players: 3, max: 16)] })
        let files = harness.files
        let folder = Fixtures.syncFolder

        // choosing the folder (no file yet), then the Mac writes, then every flow of the app
        await harness.model.chooseFolder(folder)
        XCTAssertEqual(harness.model.load, .noSnapshot)
        try harness.macWrites(Fixtures.snapshot())
        await harness.model.reload()
        XCTAssertNotNil(harness.model.snapshot)
        _ = await harness.model.backgroundRefresh()
        try harness.macWrites(Fixtures.snapshot(writtenAt: Fixtures.t0.addingTimeInterval(60),
                                                servers: [Fixtures.server(Fixtures.serverA, "Night", verdict: "cidBanned")]))
        let notes = await harness.model.backgroundRefresh()
        XCTAssertEqual(notes.count, 1, "a change was noticed")
        await harness.model.liveQuery(Fixtures.serverA)
        harness.folders.isStale = true
        await harness.model.reload()
        harness.files.place(Data("{ not json".utf8), at: harness.snapshotURL)
        await harness.model.reload()
        XCTAssertEqual(harness.model.load, .unreadable)
        harness.files.failReads(at: harness.snapshotURL)
        await harness.model.reload()
        XCTAssertEqual(harness.model.load, .folderUnavailable)

        XCTAssertEqual(files.writes(under: folder).count, 0, "not a single write call into the sync folder")
        XCTAssertTrue(files.writes.allSatisfy { $0 == Fixtures.cacheURL }, "the only file the app writes is its own widget copy: \(files.writes)")
        XCTAssertFalse(files.reads.filter { $0 == harness.snapshotURL }.isEmpty)
        XCTAssertEqual(harness.folders.startCount, harness.folders.stopCount, "every security-scoped access is closed again")
    }

    func testWithoutAnAppGroupNothingIsWrittenAtAll() async throws {
        let harness = CompanionHarness(cacheURL: nil)
        await harness.model.chooseFolder(Fixtures.syncFolder)
        try harness.macWrites(Fixtures.snapshot())
        await harness.model.reload()
        _ = await harness.model.backgroundRefresh()
        XCTAssertNotNil(harness.model.snapshot)
        XCTAssertEqual(harness.files.writes.count, 0)
    }

    func testTheBookmarkAndTheBaselineGoToTheCompanionsOwnPreferences() async throws {
        let harness = CompanionHarness()
        try harness.macWrites(Fixtures.snapshot())
        await harness.model.chooseFolder(Fixtures.syncFolder)
        XCTAssertNotNil(harness.preferences.data(forKey: CompanionPreferenceKey.folderBookmark))
        XCTAssertNotNil(harness.preferences.data(forKey: CompanionPreferenceKey.watchState))
        // a stale bookmark is renewed in the preferences, the folder stays untouched
        harness.folders.isStale = true
        harness.preferences.set(Data("bookmark:\(Fixtures.syncFolder.path)".utf8), forKey: CompanionPreferenceKey.folderBookmark)
        await harness.model.reload()
        XCTAssertEqual(harness.preferences.data(forKey: CompanionPreferenceKey.folderBookmark),
                       try harness.folders.bookmark(for: Fixtures.syncFolder))
        XCTAssertEqual(harness.files.writes(under: Fixtures.syncFolder).count, 0)
    }

    /// The real file system: reading a folder leaves it byte for byte as it was (no temporary, lock or download file).
    func testTheRealReaderLeavesTheFolderUnchanged() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("companion-ro-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let file = SnapshotReader.snapshotURL(in: folder)
        try Fixtures.snapshot().encoded().write(to: file)
        try FileManager.default.setAttributes([.modificationDate: Fixtures.t0], ofItemAtPath: file.path)
        let before = try FileManager.default.contentsOfDirectory(atPath: folder.path).sorted()
        let bytes = try Data(contentsOf: file)

        let reader = SnapshotReader(files: LocalCompanionFileSystem(), folders: SecurityScopedFolderAccess())
        let bookmark = try SecurityScopedFolderAccess().bookmark(for: folder)
        for _ in 0..<3 {
            XCTAssertEqual(reader.read(bookmark: bookmark).load.snapshot, Fixtures.snapshot())
        }
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: folder.path).sorted(), before)
        XCTAssertEqual(try Data(contentsOf: file), bytes)
        let modified = try FileManager.default.attributesOfItem(atPath: file.path)[.modificationDate] as? Date
        XCTAssertEqual(modified, Fixtures.t0)
        // a missing file is "no snapshot", nothing is created
        try FileManager.default.removeItem(at: file)
        XCTAssertEqual(reader.read(bookmark: bookmark).load, .noSnapshot)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: folder.path), [])
    }

    /// Source scan: outside `LocalCompanionFileSystem.write` (used only by the widget cache) nothing in the companion
    /// writes, moves, copies or deletes a file.
    func testNoOtherWritingAPIInTheCompanionSources() throws {
        let sources = try CompanionSources.all()
        XCTAssertFalse(sources.isEmpty)
        let forbidden = ["removeItem", "moveItem", "copyItem", "createFile", "replaceItem", "trashItem", "setAttributes",
                         "FileHandle(forWriting", "FileHandle(forUpdating", "NSFileCoordinator().coordinate(writingItemAt",
                         "writingItemAt", "linkItem", "createSymbolicLink"]
        for (name, code) in sources {
            for token in forbidden {
                XCTAssertFalse(code.contains(token), "\(name): \(token)")
            }
        }
        let writes = sources.flatMap { name, code in code.components(separatedBy: "\n").filter { $0.contains(".write(") }.map { "\(name): \($0)" } }
        XCTAssertEqual(writes.count, 2, "LocalCompanionFileSystem.write and the widget cache only: \(writes)")
        XCTAssertTrue(writes.contains { $0.contains("CompanionStorage.swift") && $0.contains("data.write(to: url, options: .atomic)") })
        XCTAssertTrue(writes.contains { $0.contains("CompanionStorage.swift") && $0.contains("files.write(data, to: fileURL)") })
    }
}

/// The companion's shipped sources (app, widget, shared package), comments stripped, read from the test bundle copies.
enum CompanionSources {
    static func all() throws -> [(String, String)] {
        var result: [(String, String)] = []
        for folder in ["PlayerIdentityCompanion", "PlayerIdentityCompanionWidget", "Sources"] {
            let root = CompanionTestBundle.folder(folder)
            guard let enumerator = FileManager.default.enumerator(at: root, includingPropertiesForKeys: nil) else { continue }
            for case let url as URL in enumerator where url.pathExtension == "swift" {
                result.append(("\(folder)/\(url.lastPathComponent)", stripComments(try String(contentsOf: url, encoding: .utf8))))
            }
        }
        return result.sorted { $0.0 < $1.0 }
    }

    /// Drops `//` comments (outside string literals) and `/* */` blocks.
    static func stripComments(_ source: String) -> String {
        var text = source
        while let start = text.range(of: "/*"), let end = text.range(of: "*/", range: start.upperBound..<text.endIndex) {
            text.removeSubrange(start.lowerBound..<end.upperBound)
        }
        return text.components(separatedBy: "\n").map { line -> String in
            var inString = false
            var previous: Character = " "
            var index = line.startIndex
            while index < line.endIndex {
                let character = line[index]
                if character == "\"" && previous != "\\" { inString.toggle() }
                if !inString, character == "/", line.index(after: index) < line.endIndex, line[line.index(after: index)] == "/" {
                    return String(line[..<index])
                }
                previous = character
                index = line.index(after: index)
            }
            return line
        }.joined(separator: "\n")
    }
}
