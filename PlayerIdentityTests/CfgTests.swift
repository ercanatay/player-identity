import XCTest
@testable import PlayerIdentity

/// §91 config files: the parser and its byte-exact round trip, forbidden content, the three-file write allowlist, the
/// game-running lock, targets and merging, snapshots and their pruning, diff, restore, sets and sharing. Temporary
/// folders only; no game, no network.
final class CfgTests: XCTestCase {
    private let t0 = Date(timeIntervalSince1970: 1_793_000_000)
    private var utc: TimeZone { TimeZone(identifier: "UTC")! }

    private func failure<T, E: Error>(_ result: Result<T, E>) -> E? {
        if case .failure(let error) = result { return error }
        return nil
    }

    private func bytes(_ text: String) -> [UInt8] { Array(text.utf8) }

    private func gamedir(_ temp: TempDirectory, _ files: [String: [UInt8]] = [:]) throws -> URL {
        let url = temp.url.appendingPathComponent("valve", isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        for (name, data) in files { try Data(data).write(to: url.appendingPathComponent(name)) }
        return url
    }

    private func store(_ temp: TempDirectory, clock: TestClock? = nil) -> CfgSnapshotStore {
        let clock = clock ?? TestClock(t0)
        return CfgSnapshotStore(root: temp.url.appendingPathComponent("cfg-snapshots"), profile: "P1", gamedir: "valve",
                                now: { clock.now }, timeZone: utc)
    }

    // MARK: parser and byte-exact round trip (§91.9-1)

    private let samples: [(String, [UInt8])] = [
        ("lf", Array("// a comment\nsensitivity \"3.5\"\nrate 25000\nbind \"w\" \"+forward\"\n".utf8)),
        ("crlf", Array("name \"Player\"\r\nbind MOUSE1 \"+attack\"\r\n// x\r\n".utf8)),
        ("mixed endings", Array("a 1\r\nb 2\nc 3\r\n".utf8)),
        ("no final newline", Array("rate 25000\nfps_max 100".utf8)),
        ("bom", [0xEF, 0xBB, 0xBF] + Array("fps_max \"100\"\r\nunbind \"x\"\r\n".utf8)),
        ("unknown lines", Array("clear\nsomething weird here; and more\n\n   \n\techo \"hi\"\nweird\n".utf8)),
        ("latin1", Array("name \"Caf".utf8) + [0xE9] + Array("\"\nrate 1\n".utf8)),
        ("tabs and quotes", Array("\tsensitivity\t\"2\"\nbind\t\"[\"\t\"say a; say b\"\nalias \"x\" \"+attack; wait; -attack\"\n".utf8)),
        ("empty", []),
        ("only newline", Array("\n".utf8)),
    ]

    func testSplitJoinKeepsEveryByte() {
        for (name, data) in samples {
            XCTAssertEqual(ConfigEditor.join(ConfigEditor.split(data)), data, name)
            // a no-op through the editors leaves the bytes alone, too
            let entries = CfgParser.entries(of: data)
            var out = data
            for entry in entries where entry.kind == .cvar {
                out = CfgEditor.merge(kind: .cvar, key: entry.key, value: entry.value, into: out)       // same value: untouched
            }
            XCTAssertEqual(out, data, name)
            XCTAssertEqual(CfgRestorePlanner.all(snapshot: [.config: data], current: [.config: data]).changedFiles, [], name)
            XCTAssertEqual(CfgRestorePlanner.keys(Set(entries.map { "config|\($0.id)" }), snapshot: [.config: data], current: [.config: data]).files[.config], data, name)
        }
    }

    func testLineClassification() {
        func kind(_ text: String) -> CfgLineClass { CfgParser.classify(bytes(text)) }
        XCTAssertEqual(kind("bind \"w\" \"+forward\""), .entry(.bind, key: "w", value: "+forward"))
        XCTAssertEqual(kind("bind w +forward"), .entry(.bind, key: "w", value: "+forward"))
        XCTAssertEqual(kind("BIND \"MOUSE1\" \"+attack; +jump\""), .entry(.bind, key: "MOUSE1", value: "+attack; +jump"))   // `;` inside quotes
        XCTAssertEqual(kind("unbind \"q\""), .entry(.unbind, key: "q", value: ""))
        XCTAssertEqual(kind("sensitivity \"3.5\""), .entry(.cvar, key: "sensitivity", value: "3.5"))
        XCTAssertEqual(kind("rate 25000"), .entry(.cvar, key: "rate", value: "25000"))
        XCTAssertEqual(kind("  name   \"Two Words\"  // tail"), .entry(.cvar, key: "name", value: "Two Words"))
        XCTAssertEqual(kind("alias \"fast\" \"+speed\""), .entry(.alias, key: "fast", value: "+speed"))
        XCTAssertEqual(kind("exec userconfig.cfg"), .entry(.exec, key: "userconfig.cfg", value: "userconfig.cfg"))
        XCTAssertEqual(kind("// a = b"), .comment)
        XCTAssertEqual(kind(""), .blank)
        XCTAssertEqual(kind("   \t"), .blank)
        XCTAssertEqual(kind("echo \"hello\""), .other)                               // a command, not a cvar
        XCTAssertEqual(kind("rate 1; fps_max 2"), .other)                            // two commands on a line: untouched
        XCTAssertEqual(kind("clear"), .other)
        XCTAssertEqual(kind("bind \"w\""), .other)
        XCTAssertEqual(CfgParser.classify([0xEF, 0xBB, 0xBF] + bytes("rate 1")), .entry(.cvar, key: "rate", value: "1"))   // BOM
        let effective = CfgParser.effective(bytes("rate 1\nRATE 2\nbind W a\nbind w b\n"))
        XCTAssertEqual(effective["cvar rate"]?.value, "2")                             // the last line wins, case-insensitive
        XCTAssertEqual(effective["bind w"]?.value, "b")
    }

    // MARK: forbidden content (§91.9-2)

    func testForbiddenContent() {
        for word in ["rcon_password", "connect", "retry", "reconnect", "quit", "exit", "kill", "disconnect", "writecfg", "motd_write", "cl_filterstuffcmd"] {
            XCTAssertEqual(CfgForbidden.check(kind: .cvar, key: word, value: "x"), .command(word), word)                // as a key
            XCTAssertEqual(CfgForbidden.check(kind: .bind, key: "F1", value: word), .command(word), word)               // as a bind command
            XCTAssertEqual(CfgForbidden.check(kind: .bind, key: "F1", value: "\(word) 1.2.3.4"), .command(word), word)
            XCTAssertEqual(CfgForbidden.check(kind: .bind, key: "F1", value: "say hi; \(word)"), .chained(word), word)   // chained with ;
            XCTAssertEqual(CfgForbidden.check(kind: .bind, key: "F1", value: "+attack;\(word.uppercased())"), .chained(word), word)
        }
        XCTAssertEqual(CfgForbidden.check(kind: .cvar, key: "RCON_PASSWORD", value: "x"), .command("rcon_password"))
        XCTAssertEqual(CfgForbidden.check(kind: .bind, key: "F2", value: "exec ../x.cfg"), .execOutside)
        XCTAssertEqual(CfgForbidden.check(kind: .bind, key: "F2", value: "exec /etc/x.cfg"), .execOutside)
        XCTAssertEqual(CfgForbidden.check(kind: .bind, key: "F2", value: "exec ~/x.cfg"), .execOutside)
        XCTAssertEqual(CfgForbidden.check(kind: .bind, key: "F2", value: "say a; exec ..\\x.cfg"), .execOutside)
        XCTAssertEqual(CfgForbidden.check(kind: .bind, key: "F2", value: "exec"), .execOutside)
        XCTAssertNil(CfgForbidden.check(kind: .bind, key: "F2", value: "exec my/binds.cfg"))                           // inside the gamedir
        XCTAssertNil(CfgForbidden.check(kind: .bind, key: "MOUSE1", value: "+attack; +jump; wait; -attack"))           // a safe chain
        XCTAssertNil(CfgForbidden.check(kind: .cvar, key: "sensitivity", value: "3.5"))
        XCTAssertNil(CfgForbidden.check(kind: .cvar, key: "name", value: "quitter"))                                   // a word inside a value is fine
        XCTAssertEqual(CfgForbidden.check(kind: .cvar, key: "name", value: "a\"b"), .invalid)
        XCTAssertEqual(CfgForbidden.check(kind: .cvar, key: "", value: "x"), .invalid)
        XCTAssertEqual(CfgForbidden.check(kind: .cvar, key: "a b", value: "x"), .invalid)
        XCTAssertEqual(CfgForbidden.check(kind: .bind, key: ";", value: "x"), .invalid)
        XCTAssertEqual(CfgForbidden.check(kind: .cvar, key: "x", value: "a\nb"), .invalid)
        XCTAssertEqual(CfgForbidden.check(kind: .alias, key: "x", value: "y"), .invalid)                               // only bind / cvar enter a set
        // the set builder leaves forbidden lines out and says so
        let built = CfgSetBuilder.entries(from: [.config: bytes("rcon_password \"secret\"\nsensitivity 3\nbind F1 \"quit\"\nbind F2 \"say hi; kill\"\n")])
        XCTAssertEqual(built.entries.map(\.key), ["sensitivity"])
        XCTAssertEqual(built.rejected.map(\.entry.key), ["rcon_password", "F1", "F2"])
        XCTAssertEqual(CfgSetBuilder.make(name: "x", entries: [CfgSetEntry(kind: .bind, key: "F1", value: "quit")]),
                       .failure(.forbidden(CfgSetEntry(kind: .bind, key: "F1", value: "quit"), .command("quit"))))
    }

    // MARK: only three files (§91.9-3)

    func testWritesAreLimitedToTheThreeFilesInTheGamedir() throws {
        let temp = try TempDirectory()
        let dir = try gamedir(temp, ["config.cfg": bytes("rate 1\n")])
        for bad in ["liblist.gam", "valve.rc", ".xash_id", "config.cfg.appbak", "Config.cfg", "autoexec.cfg.tmp", "maps/config.cfg", "../config.cfg", "sub/userconfig.cfg"] {
            let url = dir.appendingPathComponent(bad)
            XCTAssertFalse(CfgWriter.isAllowed(url, gamedir: dir), bad)
            XCTAssertThrowsError(try CfgWriter.write(bytes("x"), to: url, gamedir: dir, original: nil), bad) { error in
                XCTAssertEqual(error as? CfgWriteError, .notAllowed)
            }
        }
        // a file of the same name in another folder
        let other = temp.url.appendingPathComponent("other", isDirectory: true)
        try FileManager.default.createDirectory(at: other, withIntermediateDirectories: true)
        XCTAssertThrowsError(try CfgWriter.write(bytes("x"), to: other.appendingPathComponent("config.cfg"), gamedir: dir, original: nil))
        XCTAssertFalse(FileManager.default.fileExists(atPath: other.appendingPathComponent("config.cfg").path))
        for file in CfgFile.allCases { XCTAssertTrue(CfgWriter.isAllowed(dir.appendingPathComponent(file.fileName), gamedir: dir)) }
        XCTAssertEqual(CfgFile.allCases.map(\.fileName), ["config.cfg", "userconfig.cfg", "autoexec.cfg"])
        // a whole commit touches only the allowed files (and their .appbak / snapshots outside the gamedir)
        let writer = CfgWriter(detector: FakeGameDetector(running: false), snapshots: store(temp))
        let current = CfgSnapshotStore.readCurrent(gamedir: dir)
        let plan = CfgWritePlan(originals: current, files: [.config: bytes("rate 2\n"), .autoexec: bytes("echo hi\n")])
        _ = try writer.commit(plan, gamedir: dir)
        let names = Set(try FileManager.default.contentsOfDirectory(atPath: dir.path))
        XCTAssertEqual(names, ["config.cfg", "config.cfg.appbak", "autoexec.cfg"])
    }

    // MARK: the game lock (§91.9-4)

    func testEveryWritePathIsRefusedWhileTheGameRuns() throws {
        let temp = try TempDirectory()
        let original = bytes("sensitivity 3\nbind w +forward\n")
        let dir = try gamedir(temp, ["config.cfg": original])
        let snapshots = store(temp)
        let writer = CfgWriter(detector: FakeGameDetector(running: true), snapshots: snapshots)
        let current = CfgSnapshotStore.readCurrent(gamedir: dir)
        // a plain plan, a restore plan (whole and selected) and a set apply all end in `commit`
        let set = CfgSet(name: "S", entries: [CfgSetEntry(kind: .cvar, key: "sensitivity", value: "9")])
        let plans: [CfgWritePlan] = [
            CfgWritePlan(originals: current, files: [.config: bytes("x 1\n")]),
            CfgRestorePlanner.all(snapshot: [.config: bytes("sensitivity 1\n")], current: current),
            CfgRestorePlanner.keys(["config|cvar sensitivity"], snapshot: [.config: bytes("sensitivity 1\n")], current: current),
            try CfgSetPlanner.plan(set, current: current).get(),
        ]
        for plan in plans {
            XCTAssertFalse(plan.changedFiles.isEmpty)
            for reason in [CfgSnapshotReason.preWrite, .preRestore] {
                XCTAssertThrowsError(try writer.commit(plan, gamedir: dir, reason: reason)) { XCTAssertEqual($0 as? CfgWriteError, .gameRunning) }
            }
        }
        XCTAssertEqual(try Data(contentsOf: dir.appendingPathComponent("config.cfg")), Data(original))          // untouched
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: dir.path), ["config.cfg"])            // no .appbak, no temp file
        XCTAssertTrue(snapshots.list().isEmpty)                                                                   // not even a snapshot
        // and the same plan goes through once the game is gone
        let free = CfgWriter(detector: FakeGameDetector(running: false), snapshots: snapshots)
        let outcome = try free.commit(plans[3], gamedir: dir)
        XCTAssertEqual(outcome.changedFiles, [.config])
    }

    func testTheLockIsCheckedAgainBeforeTheWriteAfterTheSnapshot() throws {
        final class FlipDetector: GameProcessDetecting, @unchecked Sendable {
            private let lock = NSLock(); private var calls = 0
            func isGameRunning() -> Bool { lock.withLock { calls += 1; return calls >= 2 } }      // free at first, running when writing
        }
        let temp = try TempDirectory()
        let dir = try gamedir(temp, ["config.cfg": bytes("rate 1\n")])
        let writer = CfgWriter(detector: FlipDetector(), snapshots: store(temp))
        let plan = CfgWritePlan(originals: CfgSnapshotStore.readCurrent(gamedir: dir), files: [.config: bytes("rate 2\n")])
        XCTAssertThrowsError(try writer.commit(plan, gamedir: dir)) { XCTAssertEqual($0 as? CfgWriteError, .gameRunning) }
        XCTAssertEqual(try Data(contentsOf: dir.appendingPathComponent("config.cfg")), Data(bytes("rate 1\n")))
    }

    func testAFileThatChangedSincePreviewIsNotOverwritten() throws {
        let temp = try TempDirectory()
        let dir = try gamedir(temp, ["config.cfg": bytes("rate 1\n")])
        let writer = CfgWriter(detector: FakeGameDetector(), snapshots: store(temp))
        let plan = CfgWritePlan(originals: CfgSnapshotStore.readCurrent(gamedir: dir), files: [.config: bytes("rate 2\n")])
        try Data(bytes("rate 99\n")).write(to: dir.appendingPathComponent("config.cfg"))                          // the game wrote meanwhile
        XCTAssertThrowsError(try writer.commit(plan, gamedir: dir)) { XCTAssertEqual($0 as? CfgWriteError, .changedSincePreview) }
        XCTAssertEqual(try Data(contentsOf: dir.appendingPathComponent("config.cfg")), Data(bytes("rate 99\n")))
    }

    func testAWriteTakesASnapshotAndAnAppbakAndKeepsLineEndings() throws {
        let temp = try TempDirectory()
        let original = bytes("// mine\r\nsensitivity 3\r\nweird thing; here\r\nbind w +forward\r\n")
        let dir = try gamedir(temp, ["config.cfg": original])
        let snapshots = store(temp)
        let writer = CfgWriter(detector: FakeGameDetector(), snapshots: snapshots)
        let set = CfgSet(name: "S", entries: [CfgSetEntry(kind: .cvar, key: "sensitivity", value: "4"), CfgSetEntry(kind: .cvar, key: "fps_max", value: "99")])
        let plan = try CfgSetPlanner.plan(set, current: CfgSnapshotStore.readCurrent(gamedir: dir)).get()
        let outcome = try writer.commit(plan, gamedir: dir)
        XCTAssertEqual(outcome.snapshot?.reason, .preWrite)
        XCTAssertEqual(try snapshots.read(try XCTUnwrap(outcome.snapshot).id)[.config], original)                 // the snapshot holds the old file
        XCTAssertEqual(try Data(contentsOf: dir.appendingPathComponent("config.cfg.appbak")), Data(original))     // and so does the .appbak
        // sensitivity was in config.cfg (archived): changed in place; fps_max (archived) appended with the file's CRLF
        XCTAssertEqual(String(decoding: try Data(contentsOf: dir.appendingPathComponent("config.cfg")), as: UTF8.self),
                       "// mine\r\nsensitivity \"4\"\r\nweird thing; here\r\nbind w +forward\r\nfps_max \"99\"\r\n")
        XCTAssertEqual(snapshots.list().count, 1)
    }

    // MARK: targets and merging (§91.9-5)

    func testTargetFileTable() {
        XCTAssertEqual(CfgTargetTable.target(kind: .bind, key: "w"), .config)
        XCTAssertEqual(CfgTargetTable.target(kind: .bind, key: "F5"), .config)
        for archived in ["sensitivity", "m_pitch", "M_YAW", "name", "volume", "fps_max", "cl_updaterate", "rate", "gl_vsync", "joy_sensitivity", "touch_enable", "cl_crosshair_size"] {
            XCTAssertEqual(CfgTargetTable.target(kind: .cvar, key: archived), .config, archived)
        }
        for other in ["developer", "cl_showfps", "fps_override", "sv_cheats", "mp_decals", "cl_weather"] {
            XCTAssertEqual(CfgTargetTable.target(kind: .cvar, key: other), .userconfig, other)
        }
        XCTAssertEqual(CfgSetEntry(kind: .cvar, key: "developer", value: "1").target, .userconfig)
        XCTAssertEqual(CfgSetEntry(kind: .bind, key: "w", value: "+forward").target, .config)
    }

    func testMergeChangesOnlyTheNamedKeysAndTouchesNothingElse() throws {
        let config = "// config\r\nsensitivity \"3\"\r\nrate 25000\r\nbind \"W\" \"+forward\"\r\nbind \"s\" \"+back\"\r\nclear\r\nm_pitch 0.022\r\n"
        let user = "// user\ndeveloper 0\nfps_max 60\n"
        let current: [CfgFile: [UInt8]] = [.config: bytes(config), .userconfig: bytes(user)]
        let set = CfgSet(name: "Tournament", entries: [
            CfgSetEntry(kind: .cvar, key: "SENSITIVITY", value: "2"),          // exists (any case): changed in place
            CfgSetEntry(kind: .bind, key: "w", value: "+moveup"),              // exists: its command changes
            CfgSetEntry(kind: .bind, key: "e", value: "+use"),                 // new: appended to config.cfg
            CfgSetEntry(kind: .cvar, key: "developer", value: "1"),            // not archived: userconfig.cfg, changed
            CfgSetEntry(kind: .cvar, key: "cl_showfps", value: "1"),           // not archived: userconfig.cfg, appended
            CfgSetEntry(kind: .cvar, key: "m_pitch", value: "0.022"),          // already so: untouched
        ])
        let plan = try CfgSetPlanner.plan(set, current: current).get()
        XCTAssertEqual(plan.changedFiles, [.config, .userconfig])
        XCTAssertEqual(String(decoding: plan.files[.config] ?? [], as: UTF8.self),
                       "// config\r\nsensitivity \"2\"\r\nrate 25000\r\nbind \"W\" \"+moveup\"\r\nbind \"s\" \"+back\"\r\nclear\r\nm_pitch 0.022\r\nbind \"e\" \"+use\"\r\n")
        XCTAssertEqual(String(decoding: plan.files[.userconfig] ?? [], as: UTF8.self), "// user\ndeveloper \"1\"\nfps_max 60\ncl_showfps \"1\"\n")
        // exactly the named lines differ: every other line is byte-identical
        let before = ConfigEditor.split(bytes(config)), after = ConfigEditor.split(plan.files[.config] ?? [])
        let differing = zip(before, after).enumerated().filter { $0.element.0 != $0.element.1 }.map(\.offset)
        XCTAssertEqual(differing, [1, 3])
        // applying it again changes nothing
        let again = try CfgSetPlanner.plan(set, current: plan.files.merging([:]) { $1 }).get()
        XCTAssertEqual(again.changedFiles, [])
        // a missing file is created for its entries
        let fresh = try CfgSetPlanner.plan(CfgSet(name: "x", entries: [CfgSetEntry(kind: .cvar, key: "developer", value: "1")]), current: [.config: bytes("a 1\n")]).get()
        XCTAssertEqual(fresh.files[.userconfig].map { String(decoding: $0, as: UTF8.self) }, "developer \"1\"\n")
        // a forbidden entry stops everything
        let bad = CfgSet(name: "bad", entries: [CfgSetEntry(kind: .cvar, key: "sensitivity", value: "2"), CfgSetEntry(kind: .bind, key: "F1", value: "say a; quit")])
        XCTAssertEqual(failure(CfgSetPlanner.plan(bad, current: current)),
                       .forbidden(bad.entries[1], .chained("quit")))
    }

    // MARK: snapshots and pruning (§91.9-6)

    func testSnapshotLayoutManifestAndChecksums() throws {
        let temp = try TempDirectory()
        let clock = TestClock(t0)
        let snapshots = store(temp, clock: clock)
        let files: [CfgFile: [UInt8]] = [.config: bytes("rcon_password \"hunter2\"\nrate 1\n"), .autoexec: bytes("echo hi\n")]
        let info = try snapshots.create(reason: .manual, files: files)
        XCTAssertEqual(info.id, "20261026-073320")                                                                // UTC, YYYYMMDD-HHMMSS
        let folder = temp.url.appendingPathComponent("cfg-snapshots/P1/valve/\(info.id)")
        XCTAssertEqual(Set(try FileManager.default.contentsOfDirectory(atPath: folder.path)), ["config.cfg", "autoexec.cfg", "manifest.json"])
        let manifest = try HistoryCoding.makeDecoder().decode(CfgSnapshotManifest.self, from: Data(contentsOf: folder.appendingPathComponent("manifest.json")))
        XCTAssertEqual(manifest.reason, .manual)
        XCTAssertEqual(manifest.createdAt, t0)
        XCTAssertEqual(manifest.files.map(\.name), ["config.cfg", "autoexec.cfg"])
        XCTAssertEqual(manifest.files[0].size, files[.config]?.count)
        XCTAssertEqual(manifest.files[0].sha256, CfgSnapshotStore.sha256(files[.config]!))
        XCTAssertEqual(try Data(contentsOf: folder.appendingPathComponent("config.cfg")), Data(files[.config]!))      // the secret is stored …
        XCTAssertTrue(String(decoding: try Data(contentsOf: folder.appendingPathComponent("config.cfg")), as: UTF8.self).contains("hunter2"))
        let again = try snapshots.create(reason: .preWrite, files: files)                                          // same second
        XCTAssertEqual(again.id, "20261026-073320-2")
        XCTAssertEqual(snapshots.list().map(\.id), ["20261026-073320-2", "20261026-073320"])
        XCTAssertThrowsError(try snapshots.create(reason: .manual, files: [:])) { XCTAssertEqual($0 as? CfgStoreError, .noFiles) }
        // a damaged file is an error, never half used
        try Data(bytes("tampered")).write(to: folder.appendingPathComponent("config.cfg"))
        XCTAssertThrowsError(try snapshots.read(info.id)) { XCTAssertEqual($0 as? CfgStoreError, .corrupt("config.cfg")) }
    }

    func testSecretsAreMaskedEverywhereTheUserLooks() {
        XCTAssertEqual(CfgMask.display(key: "rcon_password", value: "hunter2"), "••••")
        XCTAssertEqual(CfgMask.display(key: "RCON_PASSWORD", value: "x"), "••••")
        XCTAssertEqual(CfgMask.display(key: "rate", value: "25000"), "25000")
        XCTAssertEqual(CfgMask.displayLine("rcon_password \"hunter2\""), "rcon_password \"••••\"")
        XCTAssertEqual(CfgMask.displayLine("rate 1"), "rate 1")
        let old: [CfgFile: [UInt8]] = [.config: bytes("rcon_password \"old\"\nrate 1\n")]
        let new: [CfgFile: [UInt8]] = [.config: bytes("rcon_password \"new\"\nrate 2\n")]
        let semantic = CfgDiff.semantic(old: old, new: new)
        let secret = semantic.first { $0.key == "rcon_password" }
        XCTAssertEqual(secret?.kind, .changed)
        XCTAssertEqual(secret?.shownOld, "••••")
        XCTAssertEqual(secret?.shownNew, "••••")
        let raw = CfgDiff.raw(old: old[.config]!, new: new[.config]!)
        XCTAssertFalse(raw.contains { $0.text.contains("old") || $0.text.contains("new") })
        XCTAssertTrue(raw.contains { $0.text == "rcon_password \"••••\"" })
    }

    func testPruningDeletesChangeDetectedFirstAndManualLast() throws {
        let temp = try TempDirectory()
        let clock = TestClock(t0)
        let snapshots = store(temp, clock: clock)
        var made: [(String, CfgSnapshotReason)] = []
        // 4 manual (the oldest), 14 preWrite, 14 changeDetected, a second apart
        let plan: [CfgSnapshotReason] = Array(repeating: .manual, count: 4) + Array(repeating: .preWrite, count: 14) + Array(repeating: .changeDetected, count: 14)
        for reason in plan {
            let info = try snapshots.create(reason: reason, files: [.config: bytes("a \(made.count)\n")])
            made.append((info.id, reason))
            clock.advance(1)
        }
        XCTAssertEqual(made.count, 32)
        // 30 are kept: the two oldest changeDetected went first
        let kept = Set(snapshots.list().map(\.id))
        XCTAssertEqual(kept.count, 30)
        let changeDetected = made.filter { $0.1 == .changeDetected }.map(\.0)
        XCTAssertFalse(kept.contains(changeDetected[0]))
        XCTAssertFalse(kept.contains(changeDetected[1]))
        XCTAssertTrue(kept.contains(changeDetected[2]))
        XCTAssertTrue(made.filter { $0.1 != .changeDetected }.allSatisfy { kept.contains($0.0) })
        // five more changeDetected: still the changeDetected ones go, in age order; then, with none left, preWrite, then manual
        for _ in 0..<5 { _ = try snapshots.create(reason: .changeDetected, files: [.config: bytes("b\n")]); clock.advance(1) }
        XCTAssertEqual(snapshots.list().filter { $0.reason == .manual }.count, 4)
        XCTAssertEqual(snapshots.list().filter { $0.reason == .preWrite }.count, 14)
        let tight = CfgSnapshotStore(root: temp.url.appendingPathComponent("cfg-snapshots"), profile: "P1", gamedir: "valve", now: { clock.now }, timeZone: utc)
        try tight.prune(keeping: 16)                                                                                // 12 changeDetected go first, then the 2 oldest preWrite
        XCTAssertEqual(tight.list().filter { $0.reason == .changeDetected }.count, 0)
        XCTAssertEqual(tight.list().filter { $0.reason == .preWrite }.count, 12)
        XCTAssertEqual(tight.list().filter { $0.reason == .manual }.count, 4)
        try tight.prune(keeping: 4)                                                                                 // every preWrite goes before a manual one
        XCTAssertEqual(tight.list().filter { $0.reason == .preWrite }.count, 0)
        XCTAssertEqual(tight.list().filter { $0.reason == .manual }.count, 4)
        try tight.prune(keeping: 3)                                                                                 // only now the oldest manual
        let manualIDs = made.filter { $0.1 == .manual }.map(\.0)
        XCTAssertEqual(Set(tight.list().map(\.id)), Set(manualIDs.suffix(3)))
        XCTAssertEqual(CfgSnapshotStore.maxPerGamedir, 30)
        // snapshots of another gamedir / profile do not count
        let other = CfgSnapshotStore(root: temp.url.appendingPathComponent("cfg-snapshots"), profile: "P2", gamedir: "valve", now: { clock.now }, timeZone: utc)
        XCTAssertEqual(other.list().count, 0)
    }

    func testChangeDetectedIsAtMostOncePerDayAndOurOwnWritesDoNotCountAsChanges() throws {
        let temp = try TempDirectory()
        let dir = try gamedir(temp, ["config.cfg": bytes("rate 1\n")])
        let clock = TestClock(t0)
        let snapshots = store(temp, clock: clock)
        XCTAssertEqual(snapshots.snapshotIfChanged(gamedir: dir)?.reason, .changeDetected)                         // first look
        XCTAssertNil(snapshots.snapshotIfChanged(gamedir: dir))                                                    // unchanged
        try Data(bytes("rate 2\n")).write(to: dir.appendingPathComponent("config.cfg"))                           // the game changed it
        XCTAssertNil(snapshots.snapshotIfChanged(gamedir: dir), "one per day")
        clock.advance(24 * 3600 + 60)
        XCTAssertNotNil(snapshots.snapshotIfChanged(gamedir: dir))                                                 // a new day
        XCTAssertNil(snapshots.snapshotIfChanged(gamedir: dir))
        // the app's own write is known, so it is not a "change" the next day
        let writer = CfgWriter(detector: FakeGameDetector(), snapshots: snapshots)
        clock.advance(24 * 3600 + 60)
        _ = try writer.commit(CfgWritePlan(originals: CfgSnapshotStore.readCurrent(gamedir: dir), files: [.config: bytes("rate 3\n")]), gamedir: dir)
        clock.advance(24 * 3600 + 60)
        XCTAssertNil(snapshots.snapshotIfChanged(gamedir: dir))
        XCTAssertNil(store(temp).snapshotIfChanged(gamedir: try gamedir(try TempDirectory(), [:])), "no files, nothing to snapshot")
    }

    // MARK: groups and diff (§91.4)

    func testGroupsAndSemanticDiff() {
        XCTAssertEqual(CfgGroup.group(for: .bind, key: "w"), .bindings)
        XCTAssertEqual(CfgGroup.group(for: .unbind, key: "w"), .bindings)
        XCTAssertEqual(CfgGroup.group(for: .cvar, key: "cl_updaterate"), .network)
        XCTAssertEqual(CfgGroup.group(for: .cvar, key: "NET_GRAPH"), .network)
        XCTAssertEqual(CfgGroup.group(for: .cvar, key: "gl_vsync"), .display)
        XCTAssertEqual(CfgGroup.group(for: .cvar, key: "fps_max"), .display)
        XCTAssertEqual(CfgGroup.group(for: .cvar, key: "volume"), .sound)
        XCTAssertEqual(CfgGroup.group(for: .cvar, key: "s_buffer"), .sound)
        XCTAssertEqual(CfgGroup.group(for: .cvar, key: "sensitivity"), .input)
        XCTAssertEqual(CfgGroup.group(for: .cvar, key: "m_pitch"), .input)
        XCTAssertEqual(CfgGroup.group(for: .cvar, key: "my_own_cvar"), .other)                                    // not in the table
        XCTAssertEqual(CfgGroup.group(for: .alias, key: "x"), .other)
        let old: [CfgFile: [UInt8]] = [.config: bytes("sensitivity 3\nrate 1\nbind w +forward\nunknown_a 1\n"), .userconfig: bytes("developer 1\n")]
        let new: [CfgFile: [UInt8]] = [.config: bytes("sensitivity \"4\"\nbind w +back\nbind e +use\nunknown_a 1\nvolume 0.5\n"), .userconfig: bytes("developer 1\n")]
        let changes = CfgDiff.semantic(old: old, new: new)
        func find(_ key: String) -> CfgEntryChange? { changes.first { $0.key == key } }
        XCTAssertEqual(find("sensitivity")?.kind, .changed)
        XCTAssertEqual(find("sensitivity")?.old, "3")
        XCTAssertEqual(find("sensitivity")?.new, "4")
        XCTAssertEqual(find("rate")?.kind, .removed)
        XCTAssertEqual(find("w")?.kind, .changed)
        XCTAssertEqual(find("e")?.kind, .added)
        XCTAssertEqual(find("volume")?.kind, .added)
        XCTAssertNil(find("unknown_a"))                                                                           // same
        XCTAssertNil(find("developer"))
        // sorted by group in the table order: bindings first, then network, display, sound, input, other
        XCTAssertEqual(changes.map(\.group), changes.map(\.group).sorted { $0.rawValue < $1.rawValue })
        XCTAssertEqual(changes.first?.group, .bindings)
        XCTAssertEqual(CfgGroup.allCases.map(\.rawValue), [0, 1, 2, 3, 4, 5])
        // an absent file counts as empty
        XCTAssertEqual(CfgDiff.semantic(old: [:], new: [.autoexec: bytes("rate 1\n")]).map(\.kind), [.added])
        XCTAssertEqual(CfgDiff.semantic(old: old, new: old), [])
        L10n.$bundle.withValue(L10n.languageBundle("tr")) { XCTAssertEqual(CfgGroup.bindings.title, "Tuş atamaları"); XCTAssertEqual(CfgGroup.input.title, "Fare/giriş") }
    }

    func testRawDiffShowsChangedLinesWithContext() {
        let old = bytes((1...10).map { "line\($0) a" }.joined(separator: "\n") + "\n")
        var lines = (1...10).map { "line\($0) a" }
        lines[4] = "line5 CHANGED"
        lines.insert("inserted", at: 7)
        let new = bytes(lines.joined(separator: "\n") + "\n")
        let raw = CfgDiff.raw(old: old, new: new, context: 1)
        XCTAssertEqual(raw.filter { $0.kind == .removed }.map(\.text), ["line5 a"])
        XCTAssertEqual(raw.filter { $0.kind == .added }.map(\.text), ["line5 CHANGED", "inserted"])
        XCTAssertEqual(raw.filter { $0.kind == .removed }.first?.oldNumber, 5)
        XCTAssertEqual(raw.filter { $0.kind == .added }.last?.newNumber, 8)
        XCTAssertFalse(raw.contains { $0.text == "line1 a" })                                                       // outside the context
        XCTAssertEqual(CfgDiff.raw(old: old, new: old), [])
        XCTAssertEqual(CfgDiff.raw(old: [], new: bytes("a\n")).map(\.kind), [.added])
    }

    // MARK: restore (§91.5)

    func testRestoreAllAndSelectedKeys() throws {
        let temp = try TempDirectory()
        let snapshotConfig = "// old\nsensitivity 2\nrate 25000\nbind w +forward\nbind q +old\n"
        let currentConfig = "// old\nsensitivity 5\nrate 25000\nbind w +forward\nbind z +new\nm_pitch 0.1\n"
        let dir = try gamedir(temp, ["config.cfg": bytes(currentConfig), "userconfig.cfg": bytes("developer 1\n")])
        let snapshots = store(temp)
        let snap = try snapshots.create(reason: .manual, files: [.config: bytes(snapshotConfig)])
        let snapshotFiles = try snapshots.read(snap.id)
        let current = CfgSnapshotStore.readCurrent(gamedir: dir)
        let writer = CfgWriter(detector: FakeGameDetector(), snapshots: snapshots)
        // selected keys: sensitivity (changed), q (removed since), z (added since); m_pitch is left as it is
        let diff = CfgDiff.semantic(old: current, new: snapshotFiles)
        let chosen = Set(diff.filter { ["sensitivity", "q", "z"].contains($0.key) }.map(\.id))
        XCTAssertEqual(chosen.count, 3)
        let plan = CfgRestorePlanner.keys(chosen, snapshot: snapshotFiles, current: current)
        XCTAssertEqual(String(decoding: plan.files[.config] ?? [], as: UTF8.self),
                       "// old\nsensitivity 2\nrate 25000\nbind w +forward\n// bind z +new\nm_pitch 0.1\nbind q +old\n")
        XCTAssertEqual(plan.files[.userconfig], current[.userconfig])                                              // untouched
        XCTAssertEqual(plan.changes.count, 3)
        let outcome = try writer.commit(plan, gamedir: dir, reason: .preRestore)
        XCTAssertEqual(outcome.snapshot?.reason, .preRestore)
        XCTAssertEqual(try snapshots.read(try XCTUnwrap(outcome.snapshot).id)[.config], current[.config])         // the state before is kept
        // restoring everything brings the snapshot's file back byte for byte; files the snapshot lacks stay
        let now = CfgSnapshotStore.readCurrent(gamedir: dir)
        let all = CfgRestorePlanner.all(snapshot: snapshotFiles, current: now)
        XCTAssertEqual(all.changedFiles, [.config])
        _ = try writer.commit(all, gamedir: dir, reason: .preRestore)
        XCTAssertEqual(try Data(contentsOf: dir.appendingPathComponent("config.cfg")), Data(bytes(snapshotConfig)))
        XCTAssertEqual(try Data(contentsOf: dir.appendingPathComponent("userconfig.cfg")), Data(bytes("developer 1\n")))
    }

    // MARK: sets and sharing (§91.6)

    func testSetStoreAndProfileLinks() throws {
        let temp = try TempDirectory()
        let store = CfgSetStore(fileURL: temp.url.appendingPathComponent("cfg-sets.json"))
        XCTAssertEqual(store.load(), [])
        let a = CfgSet(name: "Tournament", entries: [CfgSetEntry(kind: .cvar, key: "rate", value: "25000")])
        let b = CfgSet(name: "Low ping", entries: [CfgSetEntry(kind: .bind, key: "w", value: "+forward")])
        try store.save([a, b])
        XCTAssertEqual(store.load(), [a, b])
        // a hand-edited file with a forbidden entry or an empty set does not load that set
        var bad = a
        bad.id = UUID()
        bad.entries.append(CfgSetEntry(kind: .cvar, key: "rcon_password", value: "x"))
        try store.save([a, bad, CfgSet(name: "Empty", entries: [])])
        XCTAssertEqual(store.load(), [a])
        // a profile belongs to at most one set
        let profile = UUID()
        var sets = CfgSetLinks.link(profile, to: a.id, in: [a, b])
        XCTAssertEqual(CfgSetLinks.set(for: profile, in: sets)?.id, a.id)
        sets = CfgSetLinks.link(profile, to: b.id, in: sets)
        XCTAssertEqual(CfgSetLinks.set(for: profile, in: sets)?.id, b.id)
        XCTAssertEqual(sets.filter { $0.linkedProfileIDs.contains(profile) }.count, 1)
        XCTAssertNil(CfgSetLinks.set(for: profile, in: CfgSetLinks.link(profile, to: nil, in: sets)))
        XCTAssertEqual(CfgSetBuilder.make(name: "  ", entries: a.entries), .failure(.invalidName))
        XCTAssertEqual(CfgSetBuilder.make(name: "x", entries: []), .failure(.empty))
        XCTAssertEqual(CfgSetBuilder.make(name: String(repeating: "a", count: 61), entries: a.entries), .failure(.invalidName))
    }

    func testPicfgsetExportAndImportPreview() throws {
        let set = CfgSet(name: "Düşük ping", entries: [CfgSetEntry(kind: .cvar, key: "cl_updaterate", value: "101"), CfgSetEntry(kind: .bind, key: "F5", value: "+showscores")])
        let data = try CfgSetShare.export(set)
        let object = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        XCTAssertEqual(object["schemaVersion"] as? Int, 1)
        XCTAssertEqual(object["name"] as? String, "Düşük ping")
        let entries = try XCTUnwrap(object["entries"] as? [[String: Any]])
        XCTAssertEqual(Set(entries.first?.keys.map { $0 } ?? []), ["kind", "key", "value"])
        XCTAssertEqual(CfgSetShare.fileExtension, "picfgset")
        XCTAssertEqual(try CfgSetShare.preview(data).get().accepted, set.entries)
        // a file from someone else: the forbidden entries are listed and left out
        let shared = #"""
        {"schemaVersion":1,"name":"Shared","entries":[
          {"kind":"cvar","key":"rate","value":"20000"},
          {"kind":"cvar","key":"rcon_password","value":"x"},
          {"kind":"bind","key":"F1","value":"say hi; quit"},
          {"kind":"bind","key":"F2","value":"exec ../../evil.cfg"},
          {"kind":"bind","key":"F3","value":"+attack; wait; -attack"},
          {"kind":"cvar","key":"rate","value":"15000"}]}
        """#
        let preview = try CfgSetShare.preview(Data(shared.utf8)).get()
        XCTAssertEqual(preview.accepted.map(\.key), ["rate", "F3"])                                                // the repeat of `rate` is dropped
        XCTAssertEqual(preview.rejected.map(\.entry.key), ["rcon_password", "F1", "F2"])
        XCTAssertEqual(preview.rejected.map(\.reason), [.command("rcon_password"), .chained("quit"), .execOutside])
        // refused files
        XCTAssertEqual(failure(CfgSetShare.preview(Data(#"{"schemaVersion":2,"name":"x","entries":[]}"#.utf8))), .unsupportedSchema(2))
        XCTAssertEqual(failure(CfgSetShare.preview(Data("nope".utf8))), .notASet)
        XCTAssertEqual(failure(CfgSetShare.preview(Data(#"{"schemaVersion":1,"name":"x","entries":[{"kind":"cvar","key":"rcon_password","value":"x"}]}"#.utf8))), .nothingAllowed)
        XCTAssertEqual(failure(CfgSetShare.preview(Data(count: CfgSetShare.maxBytes + 1))), .tooLarge)
    }

    // MARK: bundle for the full backup (§91.8)

    func testSnapshotBundleRoundTripAndPathChecks() throws {
        let temp = try TempDirectory()
        let source = store(temp)
        let info = try source.create(reason: .manual, files: [.config: bytes("rate 1\n"), .userconfig: bytes("a 2\n")])
        let root = temp.url.appendingPathComponent("cfg-snapshots")
        let data = try XCTUnwrap(CfgSnapshotStore.bundle(root: root))
        XCTAssertTrue(CfgSnapshotStore.isValidBundle(data))
        let target = try TempDirectory()
        let restoredRoot = target.url.appendingPathComponent("cfg-snapshots")
        try CfgSnapshotStore.unpack(data, into: restoredRoot)
        let copy = CfgSnapshotStore(root: restoredRoot, profile: "P1", gamedir: "valve", timeZone: utc)
        XCTAssertEqual(copy.list().map(\.id), [info.id])
        XCTAssertEqual(try copy.read(info.id)[.config], bytes("rate 1\n"))
        XCTAssertEqual(copy.knownDigests(), source.knownDigests())
        // a forged bundle cannot write outside the folder or other names
        for path in ["../x/manifest.json", "P1/valve/id/liblist.gam", "/abs/valve/id/config.cfg", "P1/valve/../../id/config.cfg", "P1/valve/id/sub/config.cfg"] {
            let forged = try HistoryCoding.makeEncoder().encode(["schemaVersion": 1] as [String: Int]).isEmpty ? Data() : Data(#"{"schemaVersion":1,"files":[{"path":"\#(path)","data":"AA=="}]}"#.utf8)
            XCTAssertFalse(CfgSnapshotStore.isValidBundle(forged), path)
            XCTAssertThrowsError(try CfgSnapshotStore.unpack(forged, into: target.url.appendingPathComponent("x")), path)
        }
        XCTAssertNil(CfgSnapshotStore.bundle(root: temp.url.appendingPathComponent("nothing")))
    }
}
