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

    func testManifestWrittenByWindowsExporter() throws {
        let url = try XCTUnwrap(Bundle.module.url(forResource: "windows-manifest", withExtension: "json", subdirectory: "Fixtures"))
        let batch = try ExportReader.read(Data(contentsOf: url))
        XCTAssertNotNil(batch.started)
        let rows = Matcher.resolve(batch.videos, candidates: ["img_0001.mov": [Candidate(phone(), fingerprint)]])
        XCTAssertEqual(rows.map(\.id), [first])
        XCTAssertEqual(rows[0].video, phone())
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
