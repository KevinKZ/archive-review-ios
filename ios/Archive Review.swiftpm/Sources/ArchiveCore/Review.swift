import Foundation

public struct Fingerprint: Hashable {
    public let bytes: Int64
    public let sha256: String
    public init(_ bytes: Int64, _ sha256: String) { self.bytes = bytes; self.sha256 = sha256 }
}

public struct ExportedVideo: Identifiable {
    public let id: String      // Full DCIM path from the PC manifest
    public let filename: String
    public let fingerprint: Fingerprint?
    public let issue: String?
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
        var fingerprint: Fingerprint? {
            guard status == "verified", source_bytes > 0, let hash = sha256?.lowercased(),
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
}

public struct ExportBatch {
    public let videos: [ExportedVideo]
    public let started: Date?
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
            byPath[row.source] = row
            if row.fingerprint == nil { incomplete.insert(row.group) }
            if stillExtensions.contains((row.source as NSString).pathExtension.lowercased()) {
                groupsWithStills.insert(row.group)
            }
        }
        let videos = try batch.selection.map { path in
            guard let row = byPath[path] else { throw InvalidBatch("A selected video is missing from the manifest.") }
            let issue: String?
            if row.fingerprint == nil { issue = "PC export was not verified" }
            else if incomplete.contains(row.group) { issue = "Related export file was not verified" }
            else if groupsWithStills.contains(row.group) { issue = "Export includes a matching still image. This may be a Live Photo." }
            else { issue = nil }
            return ExportedVideo(id: path, filename: (path as NSString).lastPathComponent,
                                 fingerprint: row.fingerprint, issue: issue)
        }
        let started = batch.started_utc.flatMap { timestamp in
            let format = ISO8601DateFormatter()
            format.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
            if let date = format.date(from: timestamp) { return date }
            format.formatOptions = [.withInternetDateTime]
            return format.date(from: timestamp)
        }
        return ExportBatch(videos: videos, started: started)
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
    public init(_ video: PhoneVideo, _ fingerprint: Fingerprint?, detail: String? = nil) {
        self.video = video; self.fingerprint = fingerprint; self.readDetail = detail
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
    public var issue: String?
    public var detail: String?
    public var matchedFilename: String?
    public var id: String { file.id }

    public func stillMatches(_ current: PhoneVideo, originalNames: [String]) -> Bool {
        issue == nil && current.editable && video == current &&
            originalNames.contains { Matcher.key($0) == Matcher.key(matchedFilename ?? file.filename) }
    }
}

public enum Matcher {
    public static func key(_ name: String) -> String { name.precomposedStringWithCanonicalMapping.lowercased() }

    // A related filename is evidence to display, never an identity for removal.
    public static func nameFamily(_ name: String) -> String {
        let stem = (key(name) as NSString).deletingPathExtension
        return stem.replacingOccurrences(of: "^img_e(?=[0-9]+$)", with: "img_", options: .regularExpression)
    }

    public static func lookupKeys(for file: ExportedVideo, alternate: String?) -> [String] {
        let primary = key(file.filename)
        guard let alternate, !alternate.isEmpty, key(alternate) != primary else { return [primary] }
        return [primary, key(alternate)]
    }

    public static func resolve(_ exports: [ExportedVideo], candidates: [String: [Candidate]],
                               observations: [String: Set<String>] = [:], searchScope: String = "",
                               alternateNames: [String: String] = [:]) -> [ReviewRow] {
        var rows = exports.map { file -> ReviewRow in
            var row = ReviewRow(file: file, issue: file.issue)
            guard row.issue == nil, let expected = file.fingerprint else { return row }
            let keys = lookupKeys(for: file, alternate: alternateNames[file.id])
            let named = keys.flatMap { candidates[$0] ?? [] }
            let exact = named.filter { $0.fingerprint == expected }
            if named.isEmpty {
                row.issue = "No standalone original found under this filename."
                let observed = Set(keys.flatMap { observations[nameFamily($0)] ?? [] })
                let explanation = observed.isEmpty
                    ? ["Check Hidden in Photos. A locked Hidden album can exclude videos even with Full Access. If the import name differs, try its Photos filename."]
                    : observed.sorted()
                row.detail = ([searchScope] + explanation).filter { !$0.isEmpty }.joined(separator: "\n")
            }
            else if named.contains(where: { $0.fingerprint == nil }) {
                let failed = named.filter { $0.fingerprint == nil }
                row.issue = "Photos could not read \(failed.count) of \(named.count) same-name originals."
                row.detail = failed.enumerated().compactMap { index, candidate in
                    candidate.readDetail.map { failed.count == 1 ? $0 : "Unreadable original \(index + 1): \($0)" }
                }.joined(separator: "\n")
            }
            else if exact.isEmpty { row.issue = "Original bytes differ from the export" }
            else if Set(exact.map { $0.video.id }).count != 1 { row.issue = "Multiple Photos items contain this exact original" }
            else if !exact[0].video.editable { row.issue = "Photos does not allow deletion of this item" }
            else {
                row.video = exact[0].video
                row.detail = exact[0].readDetail
                if let alternate = alternateNames[file.id], keys.count == 2,
                   !(candidates[key(file.filename)] ?? []).contains(where: { $0.fingerprint == expected }) {
                    row.matchedFilename = alternate
                }
            }
            return row
        }
        let counts = rows.compactMap(\.video?.id).reduce(into: [String: Int]()) { $0[$1, default: 0] += 1 }
        for i in rows.indices {
            if let asset = rows[i].video, counts[asset.id, default: 0] > 1 {
                rows[i].video = nil
                rows[i].issue = "Two exported paths refer to the same Photos item"
            }
        }
        return rows
    }
}
