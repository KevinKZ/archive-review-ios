import Foundation
import XCTest
@testable import ArchiveCore

final class PhotosCommandTests: XCTestCase {
    func testCommandRequiresExactForegroundSessionFreshHeartbeatAndUniqueOrderedVideos() throws {
        let job = UUID(), session = UUID(), first = UUID(), second = UUID()
        func decode(_ ids: [UUID], _ action: String = "remove") throws -> PhotosCommand {
            let payload: [String: Any] = ["version": 1, "id": job.uuidString, "session": session.uuidString,
                "tick": 3, "action": action, "assets": ids.map(\.uuidString)]
            return try JSONDecoder().decode(PhotosCommand.self, from: JSONSerialization.data(withJSONObject: payload))
        }
        let request = try decode([second, first])
        XCTAssertEqual(request.assets, [second, first])
        XCTAssertTrue(request.accepts(job: job, foreground: session, currentTick: 4))
        XCTAssertFalse(request.accepts(job: UUID(), foreground: session, currentTick: 4))
        XCTAssertFalse(request.accepts(job: job, foreground: UUID(), currentTick: 4))
        XCTAssertFalse(request.accepts(job: job, foreground: session, currentTick: 12))
        XCTAssertFalse(request.accepts(job: job, foreground: session, currentTick: 2))
        XCTAssertFalse(try decode([first, first]).accepts(job: job, foreground: session, currentTick: 4))
        XCTAssertFalse(try decode([]).accepts(job: job, foreground: session, currentTick: 4))
        XCTAssertThrowsError(try decode([first], "openURL"))
    }
}
