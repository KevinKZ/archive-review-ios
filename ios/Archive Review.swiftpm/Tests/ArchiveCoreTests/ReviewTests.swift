import Foundation
import XCTest
@testable import ArchiveCore

final class ReviewTests: XCTestCase {
    private let digest = "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad"
    private let first = "/DCIM/100APPLE/IMG_0001.MOV"
    private let second = "/DCIM/101APPLE/IMG_0001.MOV"
    private var fingerprint: Fingerprint { Fingerprint(3, digest) }

    private func record(_ path: String, selected: Bool = true, status: String = "verified") -> [String: Any] {
        ["file": String(path.dropFirst()), "source": path,
         "role": selected ? "selected video" : "filename-matched companion",
         "status": status, "source_bytes": 3, "source_modified_unix": 1_600_000_000,
         "sha256": digest.uppercased()]
    }

    private func read(_ selection: [String], _ records: [[String: Any]], deviceKey: Bool = false) throws -> [ExportedVideo] {
        var manifest: [String: Any] = ["selection": selection, "files": records,
                                       "started_utc": "2026-01-01T00:00:00+00:00", "status": "verified", "scan_issues": []]
        if deviceKey { manifest["usb_device_key"] = digest }
        return try ExportReader.read(JSONSerialization.data(withJSONObject: manifest)).videos
    }

    private func phone(_ id: String = "A", editable: Bool = true, modified: Date? = nil) -> PhoneVideo {
        PhoneVideo(id: id, captured: nil, modified: modified, duration: 10, editable: editable)
    }

    private func match(_ candidates: [Candidate]) throws -> ReviewRow {
        let files = try read([first], [record(first)])
        return Matcher.resolve(files, candidates: ["img_0001.mov": candidates])[0]
    }

    func testFlattenedReviewRequiresBothVersionsAndAssetIdentity() throws {
        var row = record(first, status: "flattened_verified")
        XCTAssertThrowsError(try read([first], [row]))
        let id = UUID().uuidString
        let render = Fingerprint(2, String(repeating: "d", count: 64))
        row["flattened_backup"] = ["asset": id, "filename": "Camera.mov", "digest": render.sha256,
                                   "seconds": 10, "bytes": 2] as [String: Any]
        let files = try read([first], [row])
        func result(_ asset: String, _ current: Fingerprint?, _ original: Fingerprint?) -> ReviewRow {
            Matcher.resolve(files, candidates: ["camera.mov": [Candidate(phone(asset + "/L0/001"), original, current: current)]])[0]
        }
        XCTAssertEqual(result(id, render, fingerprint).status, .verified)
        XCTAssertEqual(files[0].fingerprint, fingerprint)
        XCTAssertNil(result(id, nil, fingerprint).video)
        XCTAssertNil(result(id, fingerprint, fingerprint).video)
        XCTAssertNil(result(id, render, render).video)
        XCTAssertNil(result(UUID().uuidString, render, fingerprint).video)
        row["status"] = "verified"
        XCTAssertThrowsError(try read([first], [row]))
    }

    func testManifestWrittenByWindowsExporter() throws {
        let url = try XCTUnwrap(Bundle.module.url(forResource: "windows-manifest", withExtension: "json", subdirectory: "Fixtures"))
        let batch = try ExportReader.read(Data(contentsOf: url))
        XCTAssertNotNil(batch.started)
        let rows = Matcher.resolve(batch.videos, candidates: ["img_0001.mov": [Candidate(phone(), fingerprint)]])
        XCTAssertEqual(rows.map(\.id), [first])
        XCTAssertEqual(rows[0].video, phone())
    }

    func testHistoricalRemovalRequiresIndependentCheckAndYieldsToCurrentEvidence() throws {
        var row = record(first)
        row["historical_review"] = ["state":"inferred_removed", "checked_utc":"2026-12-01T12:00:00Z", "reason":"Checked USB and catalog."]
        let exports = try read([first], [row])
        let reused = Candidate(phone("reused"), Fingerprint(3, String(repeating: "f", count: 64)))
        let collision = Matcher.resolve(exports, candidates: ["img_0001.mov": [reused]])[0]
        XCTAssertTrue(collision.historicallyAbsent)
        XCTAssertNil(collision.video)
        let uncertain = Matcher.resolve(exports, candidates: ["img_0001.mov": [reused, Candidate(phone(), nil)]])[0]
        XCTAssertFalse(uncertain.historicallyAbsent)
        XCTAssertTrue(Matcher.resolve(exports, candidates: [:])[0].historicallyAbsent)
        XCTAssertFalse(Matcher.resolve(exports, candidates: [:], observations: ["img_0001":["Live Photo"]])[0].historicallyAbsent)
        for fp in [Optional(fingerprint), nil] {
            let result = Matcher.resolve(exports, candidates: ["img_0001.mov":[Candidate(phone(), fp)]])[0]
            XCTAssertFalse(result.historicallyAbsent)
            XCTAssertEqual(result.video != nil, fp != nil)
        }
        row["historical_review"] = ["state":"pc_unverified","checked_utc":"2026-12-01T12:00:00Z","reason":"Hash mismatch"]
        XCTAssertNil(Matcher.resolve(try read([first], [row]), candidates: ["img_0001.mov":[Candidate(phone(), fingerprint)]])[0].video)
    }

    func testRemovalReceiptSyncSurvivesRestartAndStaleManifest() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let session = String(repeating: "a", count: 64)
        let store = try RemovalJournal(root: root, session: session)
        let manifest: [String: Any] = ["selection": [first, second], "files": [record(first), record(second)]]
        let data = try JSONSerialization.data(withJSONObject: manifest)
        let snapshot = root.appendingPathComponent("ArchiveReview-test.json")
        let batch = try ExportReader.read(data)
        let staged = try store.stage([batch.videos[0]])
        let before = try store.reconcile(data, usbSnapshot: nil)
        XCTAssertTrue(before.completed.isEmpty)
        XCTAssertEqual(before.pending, 1)
        try store.confirm(staged, at: Date(timeIntervalSince1970: 1700000000))
        let reopened = try RemovalJournal(root: root, session: session)
        let after = try reopened.reconcile(data, usbSnapshot: snapshot)
        XCTAssertEqual(after.completed, [first])
        XCTAssertEqual(after.pending, 0)
        let object = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: snapshot)) as? [String: Any])
        let rows = try XCTUnwrap(object["files"] as? [[String: Any]])
        XCTAssertEqual(rows[0]["photos_removed_utc"] as? String, "2023-11-14T22:13:20Z")
        XCTAssertNil(rows[1]["photos_removed_utc"])
        XCTAssertEqual(rows[0]["status"] as? String, "verified")
        let clean = try RemovalJournal(root: root.appendingPathComponent("reinstalled"), session: session)
        let restored = try clean.reconcile(Data(contentsOf: snapshot), usbSnapshot: nil)
        XCTAssertEqual(restored.completed, [first])
        var replacement = record(first)
        replacement["source_bytes"] = 40
        let different = try JSONSerialization.data(withJSONObject: ["selection": [first], "files": [replacement]] as [String: Any])
        XCTAssertThrowsError(try reopened.reconcile(different, usbSnapshot: nil))
    }

    func testBothWindowsManifestVersionsAndCompanionFiltering() throws {
        let companion = record("/DCIM/100APPLE/IMG_0001.AAE", selected: false)
        for hasDeviceKey in [false, true] {
            let files = try read([first], [companion, record(first)], deviceKey: hasDeviceKey)
            XCTAssertEqual(files.map(\.id), [first])
            XCTAssertEqual(files[0].filename, "IMG_0001.MOV")
            XCTAssertEqual(files[0].fingerprint, fingerprint)
            XCTAssertNil(files[0].issue)
        }
    }

    func testFailedEditedCompanionBlocksOnlyItsGroup() throws {
        let failed = record("/DCIM/100APPLE/IMG_E0001.MOV", selected: false, status: "failed")
        let files = try read([first, second], [record(first), record(second), failed])
        let rows = Matcher.resolve(files, candidates: ["img_0001.mov": [Candidate(phone(), fingerprint)]])
        XCTAssertNotNil(rows[0].issue)
        XCTAssertNil(rows[0].video)
        XCTAssertEqual(rows[1].video, phone())
    }

    func testExportWithPairedStillCannotSelectAStandaloneCopy() throws {
        let still = record("/DCIM/100APPLE/IMG_0001.HEIC", selected: false)
        let files = try read([first], [record(first), still])
        let rows = Matcher.resolve(files, candidates: ["img_0001.mov": [Candidate(phone(), fingerprint)]])
        XCTAssertNotNil(rows[0].issue)
        XCTAssertNil(rows[0].video)
    }

    func testIncompleteOrMalformedFingerprintCannotMatch() throws {
        let changes: [(String, Any)] = [("status", "pending"), ("sha256", "invalid"), ("source_bytes", 0)]
        for (key, value) in changes {
            var row = record(first)
            row[key] = value
            XCTAssertNotNil(try read([first], [row])[0].issue)
        }
    }

    func testInconsistentManifestsAreRejected() throws {
        XCTAssertThrowsError(try read([], []))
        XCTAssertThrowsError(try read([first, first], [record(first)]))
        XCTAssertThrowsError(try read([first], [record(first), record(first)]))
        XCTAssertThrowsError(try read([first], []))
        XCTAssertThrowsError(try read([first], [record(first, selected: false)]))
        let traversal = "/DCIM/../IMG_0001.MOV"
        XCTAssertThrowsError(try read([traversal], [record(traversal)]))
        var inconsistent = record(first)
        inconsistent["file"] = "DCIM/101APPLE/IMG_0001.MOV"
        XCTAssertThrowsError(try read([first], [inconsistent]))
    }

    func testExactMatchCanBeDistinguishedFromDifferentSameNameOriginal() throws {
        let row = try match([Candidate(phone("B"), Fingerprint(3, String(repeating: "a", count: 64))),
                             Candidate(phone(), fingerprint)])
        XCTAssertEqual(row.video, phone())
        XCTAssertNil(row.issue)
    }

    func testSizeAndHashMustBothAgree() throws {
        for unexpected in [Fingerprint(4, digest), Fingerprint(3, String(repeating: "0", count: 64))] {
            let row = try match([Candidate(phone(), unexpected)])
            XCTAssertNil(row.video)
            XCTAssertNotNil(row.issue)
        }
    }

    func testDifferentResourceRolesAndNamesAreDiagnosticOnly() throws {
        let files = try read([first], [record(first)])
        let family = Matcher.nameFamily(files[0].filename)
        XCTAssertEqual(family, Matcher.nameFamily("IMG_E0001.mov"))
        XCTAssertEqual(family, Matcher.nameFamily("IMG_0001.mp4"))
        XCTAssertNotEqual(family, Matcher.nameFamily("IMG_0010.MOV"))
        let note = "Photos lists IMG_0001.MOV as Live Photo motion component."
        let row = Matcher.resolve(files, candidates: [:], observations: [family: [note]])[0]
        XCTAssertNil(row.video)
        XCTAssertNotNil(row.issue)
        XCTAssertEqual(row.status, .related)
        XCTAssertEqual(row.detail, note)
    }

    func testUnreadableDuplicatePreservesSpecificFailureAndBlocksApproval() throws {
        let blocked = try match([Candidate(phone(), fingerprint), Candidate(phone("B"), nil, detail: "Read error 123")])
        XCTAssertNil(blocked.video)
        XCTAssertEqual(blocked.detail, "Read error 123")
        XCTAssertTrue(blocked.issue?.contains("1 of 2") == true)
        let matched = try match([Candidate(phone(), fingerprint, detail: "Original read locally.")])
        XCTAssertEqual(matched.video, phone())
        XCTAssertEqual(matched.detail, "Original read locally.")
    }

    func testReadsLocalFirstAndRetriesOnlyWithConsent() async throws {
        struct ReadError: Error {}
        for allowDownloads in [false, true] {
            for needsNetwork in [false, true] {
                var attempts: [Bool] = []
                let result = try await Candidate.verify(phone(), allowDownloads: allowDownloads, describe: { _ in
                    (needsNetwork, "Test read error")
                }) { network in
                    attempts.append(network)
                    guard network else { throw ReadError() }
                    return self.fingerprint
                }
                XCTAssertEqual(attempts, allowDownloads ? [false, true] : [false])
                XCTAssertEqual(result.fingerprint, allowDownloads ? fingerprint : nil)
                if !needsNetwork { XCTAssertTrue(result.readDetail?.contains("Test read error") == true) }
                if needsNetwork && allowDownloads { XCTAssertTrue(result.readDetail?.contains("required a download") == true) }
            }
        }
        var attempts: [Bool] = []
        let local = try await Candidate.verify(phone(), allowDownloads: true, describe: { _ in (false, "") }) { network in
            attempts.append(network)
            return self.fingerprint
        }
        XCTAssertEqual(attempts, [false])
        XCTAssertEqual(local.fingerprint, fingerprint)
    }

    func testBothReadErrorsSurviveFailedRetry() async throws {
        let result = try await Candidate.verify(phone(), allowDownloads: true, describe: { error in
            let code = (error as NSError).code
            return (code == 1, "Error \(code)")
        }) { network in
            throw NSError(domain: "Test", code: network ? 2 : 1)
        }
        XCTAssertNil(result.fingerprint)
        XCTAssertTrue(result.readDetail?.contains("Error 1") == true)
        XCTAssertTrue(result.readDetail?.contains("Error 2") == true)
    }

    func testDifferentFilenameCannotAuthorizeRemovalEvenWithMatchingBytes() throws {
        let files = try read([first], [record(first)])
        let row = Matcher.resolve(files, candidates: ["other.mov": [Candidate(phone(), fingerprint)]])[0]
        XCTAssertNil(row.video)
        XCTAssertNotNil(row.issue)
        XCTAssertEqual(row.status, .missing)
        XCTAssertNil(row.detail)
    }

    func testStatusGroupsCoverAllRowsInStableOrder() throws {
        let paths = (0..<9).map { "/DCIM/100APPLE/clip\($0).mov" }
        var records = paths.map { record($0) }
        records[1]["status"] = "failed"
        let files = try read(paths, records)
        let candidates = [
            "clip0.mov": [Candidate(phone("a"), fingerprint)],
            "clip2.mov": [Candidate(phone("b"), Fingerprint(4, digest))],
            "clip5.mov": [Candidate(phone("c"), nil)],
            "clip6.mov": [Candidate(phone("d"), fingerprint), Candidate(phone("e"), fingerprint)],
            "clip7.mov": [Candidate(phone("f", editable: false), fingerprint)],
            "clip8.mov": [Candidate(phone("g"), fingerprint)]
        ]
        let rows = Matcher.resolve(files, candidates: candidates, observations: ["clip4": ["Live Photo motion component"]])
        let groups = ReviewGroup.sections(for: rows)
        XCTAssertEqual(groups.map(\.id), [.verified, .archive, .different, .missing, .related, .unreadable, .ambiguous, .readOnly])
        XCTAssertEqual(groups.map { $0.rows.count }, [2, 1, 1, 1, 1, 1, 1, 1])
        XCTAssertEqual(groups[0].rows.map(\.id), [paths[0], paths[8]])
        XCTAssertEqual(Set(groups.flatMap { $0.rows.map(\.id) }), Set(paths))
        XCTAssertTrue(groups.dropFirst().flatMap(\.rows).allSatisfy { $0.video == nil })
        XCTAssertTrue(ReviewGroup.sections(for: []).isEmpty)
    }

    func testAmbiguousUnavailableAndReadOnlyAssetsCannotBeSelected() throws {
        let exact = Candidate(phone(), fingerprint)
        let cases: [[Candidate]] = [[], [exact, Candidate(phone("B"), fingerprint)],
                                    [exact, Candidate(phone("B"), nil)], [Candidate(phone(editable: false), fingerprint)]]
        for candidates in cases {
            let row = try match(candidates)
            XCTAssertNil(row.video)
            XCTAssertNotNil(row.issue)
        }
    }

    func testOneAssetCannotSatisfyTwoExportedPaths() throws {
        let files = try read([first, second], [record(first), record(second)])
        let rows = Matcher.resolve(files, candidates: ["img_0001.mov": [Candidate(phone(), fingerprint)]])
        XCTAssertTrue(rows.allSatisfy { $0.video == nil && $0.issue != nil })
    }

    func testExactIdentityAndUnchangedSnapshotRequiredAtConfirmation() throws {
        let row = try match([Candidate(phone(), fingerprint)])
        XCTAssertTrue(row.stillMatches(phone(), originalNames: ["img_0001.mov"]))
        XCTAssertFalse(row.stillMatches(phone("other"), originalNames: ["img_0001.mov"]))
        XCTAssertFalse(row.stillMatches(phone(modified: Date()), originalNames: ["img_0001.mov"]))
        XCTAssertFalse(row.stillMatches(phone(editable: false), originalNames: ["img_0001.mov"]))
        XCTAssertFalse(row.stillMatches(phone(), originalNames: ["img_0002.mov"]))
    }
}
