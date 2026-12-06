import Foundation

/// One immutable receipt per successful PhotoKit transaction. USB readers ignore staged requests.
public struct RemovalJournal {
    public static let directoryName = "Removal Sync v1"
    public let folder: URL
    let session: String

    struct Item: Codable {
        let source: String
        let source_bytes: Int64
        let sha256: String
    }

    struct Receipt: Codable {
        let version: Int
        let session: String
        let items: [Item]
    }

    public init(root: URL, session: String) throws {
        guard session.range(of: "^[a-f0-9]{64}$", options: .regularExpression) != nil else {
            throw InvalidBatch("Invalid session identifier.")
        }
        self.session = session
        folder = root.appendingPathComponent(session, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    public func stage(_ files: [ExportedVideo]) throws -> URL {
        let items = try files.map { file -> Item in
            guard let fp = file.fingerprint, file.issue == nil else { throw InvalidBatch("Unverified video in selection.") }
            return Item(source: file.id, source_bytes: fp.bytes, sha256: fp.sha256)
        }
        guard !items.isEmpty else { throw InvalidBatch("Empty removal request.") }
        let url = folder.appendingPathComponent("pending-\(UUID().uuidString.lowercased()).json")
        try JSONEncoder().encode(Receipt(version: 1, session: session, items: items)).write(to: url, options: .atomic)
        return url
    }

    public func confirm(_ pending: URL, at date: Date) throws {
        let suffix = pending.lastPathComponent.dropFirst("pending-".count)
        let target = folder.appendingPathComponent("confirmed-\(Int(date.timeIntervalSince1970))-\(suffix)")
        try FileManager.default.moveItem(at: pending, to: target)
    }

    public func reconcile(_ data: Data, usbSnapshot: URL?) throws -> (completed: Set<String>, pending: Int) {
        let batch = try ExportReader.read(data)
        let videos = Dictionary(uniqueKeysWithValues: batch.videos.map { ($0.id, $0) })
        var removed = [String: String]()
        var pending = 0
        let formatter = ISO8601DateFormatter()
        for url in try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil) {
            let name = url.lastPathComponent
            if name.hasPrefix("pending-") && url.pathExtension == "json" { pending += 1 }
            guard name.hasPrefix("confirmed-"), url.pathExtension == "json" else { continue }
            let parts = String(name.dropFirst("confirmed-".count).dropLast(5)).split(separator: "-", maxSplits: 1)
            guard parts.count == 2, let seconds = Int64(parts[0]), UUID(uuidString: String(parts[1])) != nil else {
                throw InvalidBatch("Invalid Photos removal receipt filename.")
            }
            let date = formatter.string(from: Date(timeIntervalSince1970: Double(seconds)))
            let receipt = try JSONDecoder().decode(Receipt.self, from: Data(contentsOf: url))
            guard receipt.session == session, receipt.version == 1, !receipt.items.isEmpty else {
                throw InvalidBatch("Removal receipt belongs to another session or version.")
            }
            for item in receipt.items {
                guard let file = videos[item.source] else { continue }
                guard file.fingerprint == Fingerprint(item.source_bytes, item.sha256) else {
                    throw InvalidBatch("Removal receipt differs from the export for \(file.filename).")
                }
                removed[file.id] = min(removed[file.id] ?? date, date)
            }
        }
        guard var manifest = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              var rows = manifest["files"] as? [[String: Any]] else { throw InvalidBatch("Invalid manifest.") }
        var completed = Set<String>()
        for i in rows.indices {
            guard let source = rows[i]["source"] as? String, let video = videos[source] else { continue }
            var stamp = removed[source]
            if let previous = rows[i]["photos_removed_utc"] {
                guard let previous = previous as? String, formatter.date(from: previous) != nil, video.fingerprint != nil
                else { throw InvalidBatch("Invalid removal record for \(video.filename).") }
                stamp = min(stamp ?? previous, previous)
            }
            if let stamp {
                rows[i]["photos_removed_utc"] = stamp
                completed.insert(source)
            }
        }
        manifest["files"] = rows
        let updated = try JSONSerialization.data(withJSONObject: manifest, options: [.sortedKeys])
        try updated.write(to: folder.appendingPathComponent("manifest.json"), options: .atomic)
        if let usbSnapshot, !removed.isEmpty {
            try updated.write(to: usbSnapshot, options: .atomic)
        }
        return (completed, pending)
    }
}
