import XCTest
@testable import ArchiveCore

final class ExportConfirmationTests: XCTestCase {
    func testRequiresSameJobAndValidDigest() {
        let job = UUID(), digest = String(repeating: "a", count: 64)
        let receipt = ["job": job.uuidString.lowercased(), "digest": digest]
        XCTAssertTrue(confirmsVideoExport(receipt, job: job, digest: digest))
        XCTAssertFalse(confirmsVideoExport(receipt, job: UUID(), digest: digest))
        XCTAssertFalse(confirmsVideoExport(receipt, job: job, digest: String(repeating: "b", count: 64)))
        XCTAssertFalse(confirmsVideoExport(nil, job: job, digest: digest))
        XCTAssertFalse(confirmsVideoExport(["job": job.uuidString, "digest": ""], job: job, digest: ""))
    }
}
