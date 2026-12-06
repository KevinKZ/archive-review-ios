import XCTest
@testable import ArchiveCore

final class EditedMovieTests: XCTestCase {
    func testRequiresOneOriginalAndItsAdjustments() throws {
        func resource(_ type: Int) -> MovieResource {
            MovieResource(type: type, filename: "sample", uti: "public.data",
                          digest: String(repeating: "b", count: 64), bytes: 10)
        }
        let movie = EditedMovie(asset: UUID(), originalSeconds: 8, currentSeconds: 3,
                                resources: [resource(2), resource(7), resource(6)])
        XCTAssertTrue(try JSONDecoder().decode(EditedMovie.self, from: JSONEncoder().encode(movie)).valid())
        var extra = movie
        extra.resources.append(resource(13))
        XCTAssertTrue(extra.valid())
        for types in [[2], [7], [2, 7, 7], [2, 7, 999]] {
            var broken = movie
            broken.resources = types.map(resource)
            XCTAssertFalse(broken.valid())
        }
    }
}
