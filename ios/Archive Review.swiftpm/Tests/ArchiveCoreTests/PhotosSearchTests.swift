import Foundation
import XCTest
@testable import ArchiveCore

final class PhotosSearchTests: XCTestCase {
    private func search(_ instant: String, _ zone: String, _ language: String = "en_US") throws -> PhotosSearch {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try XCTUnwrap(TimeZone(identifier: zone))
        let date = try XCTUnwrap(ISO8601DateFormatter().date(from: instant))
        return try XCTUnwrap(PhotosSearch(date: date, hidden: false, calendar: calendar,
                                          locale: Locale(identifier: language)))
    }

    func testLocalDayAndOnlyVideoAreSent() throws {
        let result = try search("2024-01-01T01:25:43Z", "America/Los_Angeles")
        XCTAssertEqual(result.url.absoluteString, "photos-navigation://search?searchTerm=December%2031%202023%20Video")
        XCTAssertFalse(result.capture.isEmpty)
        let other = try search("2024-01-01T01:25:43Z", "Asia/Tokyo")
        XCTAssertEqual(other.url.absoluteString, "photos-navigation://search?searchTerm=January%201%202024%20Video")
    }

    func testOffsetAtCaptureAcrossDaylightSaving() throws {
        let winter = try search("2024-02-12T07:30:00Z", "America/Los_Angeles")
        let summer = try search("2024-08-12T07:30:00Z", "America/Los_Angeles")
        XCTAssertTrue(winter.url.absoluteString.hasSuffix("February%2011%202024%20Video"))
        XCTAssertTrue(summer.url.absoluteString.hasSuffix("August%2012%202024%20Video"))
    }

    func testLocalizedSearchHasOneEncodedTerm() throws {
        let result = try search("2024-02-12T07:30:00Z", "Europe/Paris", "fr_FR")
        let query = try XCTUnwrap(URLComponents(url: result.url, resolvingAgainstBaseURL: false)?.queryItems)
        XCTAssertEqual(query.count, 1)
        XCTAssertEqual(query.first?.name, "searchTerm")
        XCTAssertEqual(query.first?.value, "12 février 2024 Vidéo")
    }

    func testNoOutboundLinkForHiddenOrUndatedAssets() {
        XCTAssertNil(PhotosSearch(date: Date(), hidden: true))
        XCTAssertNil(PhotosSearch(date: nil, hidden: false))
    }
}
