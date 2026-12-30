import ArchiveCore
import AVFoundation
import CryptoKit
import Foundation
import Photos

private struct CaptureRequest: Decodable {
    let asset: UUID
    let sha256: String
    let currentSeconds: Double
}
private struct RestoreRequest: Decodable {
    let bundle: EditedMovie
    let hidden: Bool
    let favorite: Bool?
}

private func importSet(_ resources: [MovieResource]) throws -> [MovieResource] {
    let essential = resources.filter { [2, 6, 7, 12].contains($0.type) }
    for set in [resources, essential] {
        if set.allSatisfy({ PHAssetResourceType(rawValue: $0.type) != nil }),
           PHAssetCreationRequest.supportsAssetResourceTypes(set.map { NSNumber(value: $0.type) }) {
            return set
        }
    }
    throw ReviewError("Photos cannot import these resource types: \(resources.map(\.type)).")
}

// An edited movie may have a virtual current version without a full-size resource.
// Ask Photos to render it, so its color, tone, trim and audio mix are all applied.
func renderCurrent(_ asset: PHAsset, to file: URL, network: Bool = true) async throws {
    let options = PHVideoRequestOptions()
    options.version = .current
    options.isNetworkAccessAllowed = network
    options.deliveryMode = .highQualityFormat
    let session: AVAssetExportSession = try await withCheckedThrowingContinuation { continuation in
        PHImageManager.default().requestExportSession(forVideo: asset, options: options,
                exportPreset: AVAssetExportPresetHighestQuality) { session, info in
            if let session { continuation.resume(returning: session) }
            else { continuation.resume(throwing: info?[PHImageErrorKey] as? Error ?? ReviewError("Photos could not render the current edit.")) }
        }
    }
    session.outputURL = file
    session.outputFileType = .mov
    await session.export()
    guard session.status == .completed else { throw session.error ?? ReviewError("Photos render did not finish.") }
    let seconds = try await AVURLAsset(url: file).load(.duration).seconds
    guard abs(seconds - asset.duration) < 0.05 else { throw ReviewError("Photos rendered a different duration.") }
}

func movieHash(_ file: URL) throws -> String {
    let stream = try FileHandle(forReadingFrom: file)
    defer { try? stream.close() }
    var hash = SHA256()
    while let bytes = try stream.read(upToCount: 1024 * 1024), !bytes.isEmpty {
        try Task.checkCancellation()
        hash.update(data: bytes)
    }
    return hash.finalize().map { String(format: "%02x", $0) }.joined()
}

private func duration(_ asset: PHAsset, _ version: PHVideoRequestOptionsVersion, network: Bool = true) async throws -> Double {
    let options = PHVideoRequestOptions()
    options.version = version
    options.deliveryMode = .highQualityFormat
    options.isNetworkAccessAllowed = network
    let media: AVAsset = try await withCheckedThrowingContinuation { continuation in
        PHImageManager.default().requestAVAsset(forVideo: asset, options: options) { video, _, info in
            if let video { continuation.resume(returning: video) }
            else { continuation.resume(throwing: info?[PHImageErrorKey] as? Error ?? ReviewError("Photos could not read this video version.")) }
        }
    }
    return try await media.load(.duration).seconds
}

private func captureResources(_ job: URL, request: CaptureRequest, network: Bool) async throws {
    let assets = PHAsset.fetchAssets(with: .video, options: libraryFetchOptions())
    var match: PHAsset?
    assets.enumerateObjects { asset, _, stop in
        if asset.localIdentifier.split(separator: "/").first.map(String.init)?.uppercased() == request.asset.uuidString {
            match = asset
            stop.pointee = true
        }
    }
    guard let asset = match, abs(asset.duration - request.currentSeconds) < 0.05 else {
        throw ReviewError("This Photos asset is unavailable or its edit changed. Repeat the PC export.")
    }
    let resources = PHAssetResource.assetResources(for: asset)
    let diagnostic = resources.map { ["type": String($0.type.rawValue), "filename": $0.originalFilename, "uti": $0.uniformTypeIdentifier] }
    try JSONEncoder().encode(diagnostic).write(to: job.appendingPathComponent("inventory.json"), options: .atomic)
    var records: [MovieResource] = []
    for (index, resource) in resources.enumerated() {
        let slot = records.contains { $0.type == resource.type.rawValue } ? 1000 + index : resource.type.rawValue
        let fingerprint: Fingerprint
        if resource.type == .video {
            fingerprint = try await ResourceRead().read(resource, network: network)
            guard fingerprint.sha256 == request.sha256 else { throw ReviewError("The Photos original differs from the PC archive.") }
        } else {
            let file = job.appendingPathComponent("resource-\(slot)")
            if FileManager.default.fileExists(atPath: file.path) { try FileManager.default.removeItem(at: file) }
            let options = PHAssetResourceRequestOptions()
            options.isNetworkAccessAllowed = network
            try await PHAssetResourceManager.default().writeData(for: resource, toFile: file, options: options)
            let size = try file.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0
            fingerprint = Fingerprint(Int64(size), try movieHash(file))
        }
        var record = MovieResource(type: resource.type.rawValue, filename: resource.originalFilename,
                                   uti: resource.uniformTypeIdentifier, digest: fingerprint.sha256, bytes: fingerprint.bytes)
        record.slot = slot
        records.append(record)
    }
    if !records.contains(where: { $0.type == PHAssetResourceType.fullSizeVideo.rawValue }) {
        let file = job.appendingPathComponent("resource-6")
        if FileManager.default.fileExists(atPath: file.path) { try FileManager.default.removeItem(at: file) }
        try await renderCurrent(asset, to: file, network: network)
        let size = try file.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0
        records.append(MovieResource(type: 6, filename: "Edited.mov", uti: "com.apple.quicktime-movie",
                                     digest: try movieHash(file), bytes: Int64(size)))
    }
    let original = try await duration(asset, .original, network: network)
    let current = try await duration(asset, .current, network: network)
    let bundle = EditedMovie(asset: request.asset, originalSeconds: original, currentSeconds: current, resources: records)
    let latest = PHAsset.fetchAssets(withLocalIdentifiers: [asset.localIdentifier], options: libraryFetchOptions()).firstObject
    guard bundle.valid(), abs(current - request.currentSeconds) < 0.05,
          latest?.modificationDate == asset.modificationDate, latest != nil else {
        throw ReviewError("Photos could not supply a complete, restorable set of edits. Keep the source on the phone.")
    }
    try JSONEncoder().encode(bundle).write(to: job.appendingPathComponent("bundle.json"), options: .atomic)
}

private func restoreResources(_ job: URL, request: RestoreRequest, preserveHidden: Bool) async throws {
    let bundle = request.bundle
    let fm = FileManager.default
    let pending = job.appendingPathComponent("pending.receipt")
    guard bundle.valid() else {
        throw ReviewError("Photos cannot restore these edit resources on this device.")
    }
    let importing = try importSet(bundle.resources)
    if !fm.fileExists(atPath: pending.path) {
        for r in bundle.resources {
            let file = job.appendingPathComponent("resource-\(r.fileSlot)")
            guard Int64(try file.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0) == r.bytes,
                  try movieHash(file) == r.digest else { throw ReviewError("A restore resource failed its checksum.") }
        }
        let originalURL = job.appendingPathComponent("resource-2")
        let (date, location) = RestoreInbox.captureMetadata(originalURL)
        try Task.checkCancellation()
        try Data().write(to: pending, options: .withoutOverwriting)
        do {
            try PHPhotoLibrary.shared().performChangesAndWait {
                let change = PHAssetCreationRequest.forAsset()
                if request.favorite == true { change.isFavorite = true }
                if let date { change.creationDate = date }
                if let location { change.location = location }
                if request.hidden && preserveHidden { change.isHidden = true }
                for r in importing {
                    let options = PHAssetResourceCreationOptions()
                    options.originalFilename = r.filename
                    options.uniformTypeIdentifier = r.uti
                    change.addResource(with: PHAssetResourceType(rawValue: r.type)!,
                                       fileURL: job.appendingPathComponent("resource-\(r.fileSlot)"), options: options)
                }
                if let id = change.placeholderForCreatedAsset?.localIdentifier {
                    try? id.write(to: pending, atomically: true, encoding: .utf8)
                }
            }
        } catch {
            try fm.removeItem(at: pending)
            throw error
        }
    }
    let id = try String(contentsOf: pending, encoding: .utf8)
    guard let asset = PHAsset.fetchAssets(withLocalIdentifiers: [id], options: libraryFetchOptions()).firstObject,
          id.split(separator: "/").first.map(String.init)?.uppercased() != bundle.asset.uuidString else {
        throw ReviewError("Could not identify the new asset. The pending receipt prevents a duplicate import.")
    }
    let original = try await duration(asset, .original)
    let current = try await duration(asset, .current)
    if request.favorite == true && !asset.isFavorite {
        throw ReviewError("The restored video could not be verified as a Favorite.")
    }
    guard abs(original - bundle.originalSeconds) < 0.05, abs(current - bundle.currentSeconds) < 0.05,
          abs(asset.duration - bundle.currentSeconds) < 0.05 else {
        throw ReviewError("Restored durations differ. Photos reports \(current)s current and \(original)s original.")
    }
    let restored = PHAssetResource.assetResources(for: asset)
    for r in importing {
        var matched = false
        for candidate in restored where candidate.type.rawValue == r.type {
            let check = try await ResourceRead().read(candidate, network: true)
            if check.sha256 == r.digest && check.bytes == r.bytes { matched = true; break }
        }
        guard matched else { throw ReviewError("Restored resource type \(r.type) differs from the archive.") }
    }
    let receipt: [String: Any] = ["asset": id, "favorite": asset.isFavorite,
                                  "originalSeconds": original, "currentSeconds": current,
                                  "originalSHA256": bundle.resources.first { $0.type == 2 }!.digest]
    try JSONSerialization.data(withJSONObject: receipt).write(to: job.appendingPathComponent("verified.json"), options: .atomic)
    for r in bundle.resources { try? fm.removeItem(at: job.appendingPathComponent("resource-\(r.fileSlot)")) }
}

// Only readiness markers written last by Windows activate a job. Prior companions ignore this inbox.
func processEditedMovies(preserveHidden: Bool, imports: Bool, network: Bool, legacyCapture: Bool) async throws -> String? {
    let fm = FileManager.default
    let root = fm.urls(for: .documentDirectory, in: .userDomainMask)[0].appendingPathComponent("Photos Edits v1")
    try fm.createDirectory(at: root, withIntermediateDirectories: true)
    for job in try fm.contentsOfDirectory(at: root, includingPropertiesForKeys: nil) {
        let capture = job.lastPathComponent.hasPrefix("capture-")
        // Modern Windows reads local edits over USB. Never activate an old capture from a restore.
        guard capture ? legacyCapture : (imports && job.lastPathComponent.hasPrefix("restore-")) else { continue }
        let marker = job.appendingPathComponent("request.json")
        let failure = job.appendingPathComponent("error.json")
        let result = job.appendingPathComponent(capture ? "bundle.json" : "verified.json")
        guard fm.fileExists(atPath: marker.path), !fm.fileExists(atPath: failure.path), !fm.fileExists(atPath: result.path) else { continue }
        do {
            if !capture { guard imports, try claimRestore(job) else { continue } }
            let data = try Data(contentsOf: marker)
            if capture { try await captureResources(job, request: JSONDecoder().decode(CaptureRequest.self, from: data), network: network) }
            else { try await restoreResources(job, request: JSONDecoder().decode(RestoreRequest.self, from: data), preserveHidden: preserveHidden) }
            return capture ? "Prepared Photos edits for the PC." : "Verified restored playback, original and edit resources in Photos."
        } catch is CancellationError { throw CancellationError() }
        catch {
            try JSONEncoder().encode(["error": error.localizedDescription]).write(to: failure, options: .atomic)
            throw error
        }
    }
    return nil
}
