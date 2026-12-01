import XCTest
import PlayerIdentityShared

/// §95.7-2 the companion side of `status-snapshot.json`: a file as the Mac writes it decodes, survives a round trip
/// byte for byte, and carries no private field (raw identity, the user's IP, notes, paths).
final class SnapshotSchemaTests: XCTestCase {
    /// Exactly what the Mac 3.0.0 writes (pretty, sorted keys, ISO 8601 without fractions; optional fields absent).
    static let macFile = """
    {
      "appVersion" : "3.0.0",
      "ownerIncidents" : [
        {
          "durationSec" : 840,
          "end" : "2026-10-26T07:30:00Z",
          "id" : "44444444-4444-4444-8444-444444444444",
          "lastMap" : "crossfire",
          "serverID" : "22222222-2222-4222-8222-222222222222",
          "start" : "2026-10-26T07:16:00Z"
        }
      ],
      "quality" : {
        "11111111-1111-4111-8111-111111111111" : {
          "durationSec" : 30,
          "jitterMs" : 4,
          "lossPct" : 1.5,
          "ts" : "2026-10-26T07:40:00Z",
          "verdict" : "fair"
        }
      },
      "schemaVersion" : 1,
      "servers" : [
        {
          "cid" : "0123456789abcdef0123456789abcdef",
          "host" : "192.0.2.30",
          "id" : "11111111-1111-4111-8111-111111111111",
          "label" : "Night",
          "lastCheck" : "2026-10-26T07:38:00Z",
          "map" : "de_dust2",
          "maxPlayers" : 16,
          "owner" : false,
          "players" : 5,
          "port" : 27015,
          "verdict" : "cidOk",
          "watched" : true
        },
        {
          "host" : "192.0.2.31",
          "id" : "22222222-2222-4222-8222-222222222222",
          "label" : "Mine",
          "owner" : true,
          "port" : 27016,
          "watched" : false
        }
      ],
      "waits" : [
        {
          "host" : "192.0.2.30",
          "id" : "55555555-5555-4555-8555-555555555555",
          "label" : "Night",
          "maxPlayers" : 16,
          "needSlots" : 2,
          "players" : 16,
          "port" : 27015,
          "serverID" : "11111111-1111-4111-8111-111111111111",
          "startedAt" : "2026-10-26T07:45:00Z"
        }
      ],
      "writtenAt" : "2026-10-26T07:50:00Z"
    }
    """

    func testTheMacsFileDecodesAndRoundTripsByteForByte() throws {
        let data = Data(Self.macFile.utf8)
        guard case .loaded(let snapshot) = SnapshotReader.decode(data) else { return XCTFail("must decode") }
        XCTAssertEqual(snapshot.writtenAt, Fixtures.t0)
        XCTAssertEqual(snapshot.servers.count, 2)
        XCTAssertEqual(snapshot.servers[1].verdict, nil, "never checked")
        XCTAssertNil(snapshot.servers[1].playersText)
        XCTAssertEqual(snapshot.quality(for: Fixtures.serverA)?.verdict, "fair")
        XCTAssertEqual(snapshot.waits.first?.slotOpen, false, "16/16, needs 2")
        XCTAssertEqual(snapshot.ownerIncidents.first?.durationSec, 840)
        XCTAssertEqual(String(decoding: try snapshot.encoded(), as: UTF8.self), Self.macFile, "same bytes as the Mac")
        XCTAssertEqual(try StatusSnapshot.decode(snapshot.encoded()), snapshot)
    }

    func testTheSchemaHoldsOnlyTheseKeysAndNoPrivateData() throws {
        let object = try JSONSerialization.jsonObject(with: Data(Self.macFile.utf8))
        var keys = Set<String>()
        var values: [String] = []
        func walk(_ value: Any, isQualityMap: Bool = false) {
            if let dictionary = value as? [String: Any] {
                for (key, child) in dictionary {
                    if !isQualityMap { keys.insert(key) }
                    walk(child, isQualityMap: key == "quality")
                }
            } else if let array = value as? [Any] {
                array.forEach { walk($0) }
            } else {
                values.append("\(value)")
            }
        }
        walk(object)
        let allowed: Set<String> = ["schemaVersion", "writtenAt", "appVersion", "servers", "waits", "ownerIncidents", "quality",
                                    "id", "label", "host", "port", "lastCheck", "verdict", "cid", "players", "maxPlayers", "map",
                                    "watched", "owner", "serverID", "startedAt", "needSlots", "start", "end", "durationSec",
                                    "lastMap", "ts", "lossPct", "jitterMs"]
        XCTAssertTrue(keys.isSubset(of: allowed), "unexpected keys: \(keys.subtracting(allowed))")
        let lowered = Self.macFile.lowercased()
        for secret in ["rawid", "raw_id", "xash_id", "publicip", "public_ip", "lanip", "\"ip\"", "\"note", "notes", "appeal", "\"path",
                       "/users/", "/library/", "file://", "profile.json", "password", "token"] {
            XCTAssertFalse(lowered.contains(secret), secret)
        }
        // the decoded model has no place for them either
        let mirror = Mirror(reflecting: Fixtures.server(Fixtures.serverA, "x", verdict: nil))
        XCTAssertEqual(mirror.children.compactMap(\.label), ["id", "label", "host", "port", "lastCheck", "verdict", "cid", "players",
                                                              "maxPlayers", "map", "watched", "owner"])
        XCTAssertEqual(Mirror(reflecting: Fixtures.snapshot()).children.compactMap(\.label),
                       ["schemaVersion", "writtenAt", "appVersion", "servers", "waits", "ownerIncidents", "quality"])
    }

    func testDamagedNewerOrForeignFilesReadAsUnreadable() throws {
        XCTAssertEqual(SnapshotReader.decode(Data("{ broken".utf8)), .unreadable)
        XCTAssertEqual(SnapshotReader.decode(Data()), .unreadable)
        XCTAssertEqual(SnapshotReader.decode(Data(#"{"schemaVersion":1}"#.utf8)), .unreadable)
        let newer = Self.macFile.replacingOccurrences(of: "\"schemaVersion\" : 1", with: "\"schemaVersion\" : 2")
        XCTAssertEqual(SnapshotReader.decode(Data(newer.utf8)), .unreadable, "a newer schema is not guessed")
        // an unknown verdict of a newer Mac reads as "unknown", never as "no block"
        let future = Self.macFile.replacingOccurrences(of: "\"cidOk\"", with: "\"somethingNew\"")
        guard case .loaded(let snapshot) = SnapshotReader.decode(Data(future.utf8)) else { return XCTFail("must decode") }
        XCTAssertEqual(snapshot.servers[0].verdictGroup, .unknown)
    }
}
