import Foundation

public struct Fingerprint: Hashable {
    public let bytes: Int64
    public let sha256: String
    public init(_ bytes: Int64, _ sha256: String) { self.bytes = bytes; self.sha256 = sha256 }
}

public enum ReviewStatus: String, CaseIterable {
    case verified = "Verified matches"
    case archive = "PC archive unverified"
    case different = "Original bytes differ"
    case missing = "Original not found"
    case related = "Related photo or video component"
    case unreadable = "Original could not be read"
    case ambiguous = "Ambiguous matches"
    case readOnly = "Deletion unavailable"
}

struct ReviewProblem {
    let status: ReviewStatus
    let message: String
    init(_ status: ReviewStatus, _ message: String) {
        self.status = status
        self.message = message
    }
}

public struct FlattenedBackup: Decodable {
    public let asset: UUID
    public let filename, digest: String
    public let bytes: Int64
    public let seconds: Double
    public var fingerprint: Fingerprint { Fingerprint(bytes, digest) }
}

public struct ExportedVideo: Identifiable {
    public let id: String      // Full DCIM path from the PC manifest
    public let filename: String
    public let fingerprint: Fingerprint?
    let problem: ReviewProblem?
    public var issue: String? { problem?.message }
    public var historicalReview: HistoricalReview?
    public var flattened: FlattenedBackup? = nil
}

public struct HistoricalReview: Decodable {
    public let state, checked_utc, reason: String
}

public struct InvalidBatch: LocalizedError {
    public let errorDescription: String?
    init(_ message: String) { errorDescription = message }
}

private struct Manifest: Decodable {
    struct File: Decodable {
        let source, file, role, status: String
        let source_bytes: Int64
        let sha256: String?
        let historical_review: HistoricalReview?
        let flattened_backup: FlattenedBackup?
        var fingerprint: Fingerprint? {
            guard status == "verified" || status == "flattened_verified",
                  source_bytes > 0, let hash = sha256?.lowercased(),
                  hash.utf8.count == 64, hash.utf8.allSatisfy({ (48...57).contains($0) || (97...102).contains($0) })
            else { return nil }
            return Fingerprint(source_bytes, hash)
        }
        // Mirrors group_key in archive.py, including IMG_E edited renditions.
        var group: String {
            let path = source as NSString
            let stem = ((path.lastPathComponent as NSString).deletingPathExtension).lowercased()
            let normalized = stem.replacingOccurrences(of: "^img_e(?=[0-9]+$)", with: "img_", options: .regularExpression)
            return path.deletingLastPathComponent + "/" + normalized
        }
    }
    let selection: [String]
    let files: [File]
    let started_utc: String?
    let usb_device_key: String?
}

public struct ExportBatch {
    public let videos: [ExportedVideo]
    public let started: Date?
    public let sessionIdentity: String?
}

public enum ExportReader {
    public static func read(_ data: Data) throws -> ExportBatch {
        let batch = try JSONDecoder().decode(Manifest.self, from: data)
        guard !batch.selection.isEmpty, Set(batch.selection).count == batch.selection.count else {
            throw InvalidBatch("The export selection is empty or contains repeated paths.")
        }
        var byPath = [String: Manifest.File]()
        var incomplete = Set<String>()
        var groupsWithStills = Set<String>()
        let stillExtensions: Set<String> = ["heic", "heif", "jpg", "jpeg", "dng", "png"]
        let selection = Set(batch.selection)
        for row in batch.files {
            let parts = row.file.components(separatedBy: "/")
            guard parts.first == "DCIM", parts.count >= 2,
                  !parts.contains(where: { $0.isEmpty || $0 == "." || $0 == ".." || $0.contains("\\") }),
                  row.source == "/" + row.file, byPath[row.source] == nil,
                  (row.role == "selected video") == selection.contains(row.source)
            else { throw InvalidBatch("The manifest contains inconsistent file paths or selections.") }
            if let flat = row.flattened_backup {
                guard row.status == "flattened_verified", row.fingerprint != nil,
                      flat.bytes > 0, flat.seconds.isFinite, flat.seconds > 0, !flat.filename.isEmpty,
                      !flat.filename.contains("/"), !flat.filename.contains("\\"),
                      flat.digest != row.fingerprint?.sha256, flat.digest.utf8.count == 64,
                      flat.digest.utf8.allSatisfy({ (48...57).contains($0) || (97...102).contains($0) })
                else { throw InvalidBatch("Invalid flattened backup. Sync again from Windows.") }
            } else if row.status == "flattened_verified" {
                throw InvalidBatch("Missing flattened backup details. Sync again from Windows.")
            }
            byPath[row.source] = row
            if row.fingerprint == nil { incomplete.insert(row.group) }
            if stillExtensions.contains((row.source as NSString).pathExtension.lowercased()) {
                groupsWithStills.insert(row.group)
            }
        }
        let videos = try batch.selection.map { path in
            guard let row = byPath[path] else { throw InvalidBatch("A selected video is missing from the manifest.") }
            let problem: ReviewProblem?
            if row.historical_review?.state == "pc_unverified" { problem = ReviewProblem(.archive, "PC archive failed its latest verification") }
            else if row.fingerprint == nil { problem = ReviewProblem(.archive, "PC export was not verified") }
            else if incomplete.contains(row.group) { problem = ReviewProblem(.archive, "Related export file was not verified") }
            else if groupsWithStills.contains(row.group) { problem = ReviewProblem(.related, "Export includes a matching still image. This may be a Live Photo.") }
            else { problem = nil }
            return ExportedVideo(id: path, filename: row.flattened_backup?.filename ?? (path as NSString).lastPathComponent,
                                 fingerprint: row.fingerprint, problem: problem, historicalReview: row.historical_review,
                                 flattened: row.flattened_backup)
        }
        let started = batch.started_utc.flatMap { timestamp in
            let format = ISO8601DateFormatter()
            format.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
            if let date = format.date(from: timestamp) { return date }
            format.formatOptions = [.withInternetDateTime]
            return format.date(from: timestamp)
        }
        return ExportBatch(videos: videos, started: started,
                           sessionIdentity: batch.started_utc.map { (batch.usb_device_key ?? "") + "\n" + $0 })
    }
}

public struct PhoneVideo: Equatable {
    public let id: String
    public let captured, modified: Date?
    public let duration: Double
    public let editable: Bool
    public init(id: String, captured: Date?, modified: Date?, duration: Double, editable: Bool) {
        self.id = id; self.captured = captured; self.modified = modified
        self.duration = duration; self.editable = editable
    }
}

public struct Candidate {
    public let video: PhoneVideo
    public let fingerprint: Fingerprint? // nil when Photos could not supply all original bytes
    public let readDetail: String?
    public let current: Fingerprint?
    public init(_ video: PhoneVideo, _ fingerprint: Fingerprint?, detail: String? = nil, current: Fingerprint? = nil) {
        self.video = video; self.fingerprint = fingerprint; self.readDetail = detail
        self.current = current
    }

    public static func verify(_ asset: PhoneVideo, allowDownloads: Bool,
                              describe: (Error) -> (needsNetwork: Bool, description: String),
                              read: (Bool) async throws -> Fingerprint) async throws -> Candidate {
        do {
            let fingerprint = try await read(false)
            return Candidate(asset, fingerprint, detail: "Original read locally.")
        } catch {
            try Task.checkCancellation()
            let local = describe(error)
            let detail = local.needsNetwork ? "Photos requires a network download for this original." : "Local read failed."
            let firstAttempt = "\(detail) \(local.description)"
            guard allowDownloads else {
                let hint = local.needsNetwork ? " Enable iCloud downloads and verify again." : ""
                return Candidate(asset, nil, detail: firstAttempt + hint)
            }
            do {
                let fingerprint = try await read(true)
                let result = local.needsNetwork ? "Photos required a download. Original read successfully."
                    : "Original read with downloads enabled. First attempt: \(local.description)"
                return Candidate(asset, fingerprint, detail: result)
            } catch {
                try Task.checkCancellation()
                return Candidate(asset, nil, detail: "\(firstAttempt)\nRetry with downloads enabled: \(describe(error).description)")
            }
        }
    }
}

public struct ReviewRow: Identifiable {
    public let file: ExportedVideo
    public var video: PhoneVideo?
    var problem: ReviewProblem?
    public var issue: String? { problem?.message }
    public var status: ReviewStatus { problem?.status ?? .verified }
    public var detail: String?
    public var historicallyAbsent = false
    public var id: String { file.id }

    public func stillMatches(_ current: PhoneVideo, originalNames: [String]) -> Bool {
        issue == nil && current.editable && video == current &&
            originalNames.contains { Matcher.key($0) == Matcher.key(file.filename) }
    }
}

public struct ReviewGroup: Identifiable {
    public let id: ReviewStatus
    public let rows: [ReviewRow]

    public static func sections(for rows: [ReviewRow]) -> [ReviewGroup] {
        let grouped = Dictionary(grouping: rows, by: \.status)
        return ReviewStatus.allCases.compactMap { status in
            grouped[status].map { ReviewGroup(id: status, rows: $0) }
        }
    }
}

public enum Matcher {
    public static func key(_ name: String) -> String { name.precomposedStringWithCanonicalMapping.lowercased() }

    // A related filename is evidence to display, never an identity for removal.
    public static func nameFamily(_ name: String) -> String {
        let stem = (key(name) as NSString).deletingPathExtension
        return stem.replacingOccurrences(of: "^img_e(?=[0-9]+$)", with: "img_", options: .regularExpression)
    }

    public static func resolve(_ exports: [ExportedVideo], candidates: [String: [Candidate]],
                               observations: [String: Set<String>] = [:]) -> [ReviewRow] {
        var rows = exports.map { file -> ReviewRow in
            var row = ReviewRow(file: file, problem: file.problem)
            guard row.issue == nil, let expected = file.fingerprint else { return row }
            let named = candidates[key(file.filename)] ?? []
            let exact = named.filter { $0.fingerprint == expected }
            if named.isEmpty {
                let observed = observations[nameFamily(file.filename)] ?? []
                row.problem = ReviewProblem(observed.isEmpty ? .missing : .related, "No standalone original found under this filename.")
                row.historicallyAbsent = observed.isEmpty && file.historicalReview?.state == "inferred_removed"
                row.detail = observed.isEmpty ? nil : observed.sorted().joined(separator: "\n")
            }
            else if named.contains(where: { $0.fingerprint == nil }) {
                let failed = named.filter { $0.fingerprint == nil }
                row.problem = ReviewProblem(.unreadable, "Photos could not read \(failed.count) of \(named.count) same-name originals.")
                row.detail = failed.enumerated().compactMap { index, candidate in
                    candidate.readDetail.map { failed.count == 1 ? $0 : "Unreadable original \(index + 1): \($0)" }
                }.joined(separator: "\n")
            }
            else if exact.isEmpty {
                row.problem = ReviewProblem(.different, "Original bytes differ from the export")
                row.historicallyAbsent = file.historicalReview?.state == "inferred_removed"
            }
            else if Set(exact.map { $0.video.id }).count != 1 { row.problem = ReviewProblem(.ambiguous, "Multiple Photos items contain this exact original") }
            else if !exact[0].video.editable { row.problem = ReviewProblem(.readOnly, "Photos does not allow deletion of this item") }
            else if let flat = file.flattened,
                    exact[0].video.id.split(separator: "/").first.map(String.init)?.uppercased() != flat.asset.uuidString ||
                    abs(exact[0].video.duration - flat.seconds) >= 0.05 || exact[0].current != flat.fingerprint {
                row.problem = ReviewProblem(.archive, "Could not confirm this Photos edit against the flattened PC backup. Check access and sync again.")
                row.detail = exact[0].readDetail
            }
            else {
                row.video = exact[0].video
                row.detail = exact[0].readDetail

            }
            return row
        }
        let counts = rows.compactMap(\.video?.id).reduce(into: [String: Int]()) { $0[$1, default: 0] += 1 }
        for i in rows.indices {
            if let asset = rows[i].video, counts[asset.id, default: 0] > 1 {
                rows[i].video = nil
                rows[i].problem = ReviewProblem(.ambiguous, "Two exported paths refer to the same Photos item")
            }
        }
        return rows
    }
}
