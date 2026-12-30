import ArchiveCore
import CryptoKit
import Foundation
import Photos

struct ReviewError: LocalizedError {
    let message: String
    var errorDescription: String? { message }
    init(_ message: String) { self.message = message }
}

// PhotoKit delivers the data and completion blocks on a serial queue. Cancellation
// can arrive on another queue, including before requestData returns its ID.
final class ResourceRead: @unchecked Sendable {
    private let manager = PHAssetResourceManager.default()
    private let lock = NSLock()
    private var requestID: PHAssetResourceDataRequestID?
    private var cancelled = false
    private var hash = SHA256()
    private var bytes: Int64 = 0

    private func register(_ id: PHAssetResourceDataRequestID) {
        lock.lock()
        requestID = id
        let shouldCancel = cancelled
        lock.unlock()
        if shouldCancel { manager.cancelDataRequest(id) }
    }

    private func cancel() {
        lock.lock()
        cancelled = true
        let id = requestID
        lock.unlock()
        if let id { manager.cancelDataRequest(id) }
    }

    func read(_ resource: PHAssetResource, network: Bool) async throws -> Fingerprint {
        let options = PHAssetResourceRequestOptions()
        options.isNetworkAccessAllowed = network
        return try await withTaskCancellationHandler(operation: {
            try Task.checkCancellation()
            return try await withCheckedThrowingContinuation { continuation in
                let id = manager.requestData(for: resource, options: options, dataReceivedHandler: { data in
                    self.hash.update(data: data)
                    self.bytes += Int64(data.count)
                }, completionHandler: { error in
                    if let error { continuation.resume(throwing: error); return }
                    let digest = self.hash.finalize().map { String(format: "%02x", $0) }.joined()
                    continuation.resume(returning: Fingerprint(self.bytes, digest))
                })
                register(id)
            }
        }, onCancel: { self.cancel() })
    }
}

func libraryFetchOptions() -> PHFetchOptions {
    let options = PHFetchOptions()
    options.includeHiddenAssets = true
    options.includeAssetSourceTypes = [.typeUserLibrary, .typeCloudShared, .typeiTunesSynced]
    return options
}

struct PhotosFailure {
    let needsNetwork: Bool
    let description: String

    init(_ error: Error) {
        var chain = [error as NSError]
        while let next = chain.last?.userInfo[NSUnderlyingErrorKey] as? NSError,
              chain.count < 8, !chain.contains(where: { $0 === next }) {
            chain.append(next)
        }
        needsNetwork = chain.contains {
            $0.domain == PHPhotosErrorDomain && $0.code == PHPhotosError.Code.networkAccessRequired.rawValue
        }
        description = chain.map { "\($0.localizedDescription) (\($0.domain) \($0.code))" }.joined(separator: " → ")
    }
}

actor DeviceLibrary {
    private func videoRole(_ type: PHAssetResourceType) -> String? {
        switch type {
        case .video: return "original video"
        case .fullSizeVideo: return "edited video"
        case .adjustmentBaseVideo: return "base video for edits"
        case .pairedVideo, .fullSizePairedVideo, .adjustmentBasePairedVideo: return "Live Photo motion component"
        default: return nil
        }
    }

    private func snapshot(_ asset: PHAsset) -> PhoneVideo {
        PhoneVideo(id: asset.localIdentifier, captured: asset.creationDate, modified: asset.modificationDate,
                   duration: asset.duration, editable: asset.canPerform(.delete) && !asset.sourceType.contains(.typeCloudShared))
    }

    func scan(_ files: [ExportedVideo], network: Bool,
              progress: @MainActor (String) -> Void) async throws -> [ReviewRow] {
        let names = Set(files.filter { $0.issue == nil }.map { Matcher.key($0.filename) })
        if names.isEmpty { return Matcher.resolve(files, candidates: [:]) }
        let status = await PHPhotoLibrary.requestAuthorization(for: .readWrite)
        guard status == .authorized || status == .limited else {
            throw ReviewError("Allow Photos access in Settings to compare your exported videos.")
        }
        let families = Set(names.map(Matcher.nameFamily))
        let flattened = Set(files.compactMap { $0.flattened?.asset.uuidString })
        var renders: [String: PHAssetResource] = [:]
        let videos = PHAsset.fetchAssets(with: .video, options: libraryFetchOptions())
        let liveOptions = libraryFetchOptions()
        liveOptions.predicate = NSPredicate(format: "(mediaSubtype & %d) != 0", PHAssetMediaSubtype.photoLive.rawValue)
        let livePhotos = PHAsset.fetchAssets(with: .image, options: liveOptions)
        var observations: [String: Set<String>] = [:]
        var reads: [(PhoneVideo, PHAssetResource)] = []
        for (assets, label) in [(videos, "videos"), (livePhotos, "Live Photos")] {
            for i in 0..<assets.count {
                try Task.checkCancellation()
                if i % 100 == 0 { await progress("Searching \(i + 1) of \(assets.count) \(label)…") }
                let asset = assets.object(at: i)
                let resources = PHAssetResource.assetResources(for: asset)
                if let uid = asset.localIdentifier.split(separator: "/").first, flattened.contains(uid.uppercased()) {
                    let current = resources.filter { $0.type == .fullSizeVideo }
                    if current.count == 1 { renders[asset.localIdentifier] = current[0] }
                }
                for resource in resources {
                    guard let role = videoRole(resource.type) else { continue }
                    let filename = resource.originalFilename
                    let family = Matcher.nameFamily(filename)
                    guard families.contains(family) else { continue }
                    observations[family, default: []].insert("Photos lists \(filename) as \(role).")
                    if asset.mediaType == .video, resource.type == .video, names.contains(Matcher.key(filename)) {
                        reads.append((snapshot(asset), resource))
                    }
                }
            }
        }
        var candidates: [String: [Candidate]] = [:]
        for (index, pair) in reads.enumerated() {
            try Task.checkCancellation()
            let (asset, resource) = pair
            await progress("Verifying \(index + 1) of \(reads.count) · \(resource.originalFilename)")
            var candidate = try await Candidate.verify(asset, allowDownloads: network, describe: {
                let failure = PhotosFailure($0)
                return (failure.needsNetwork, failure.description)
            }) { allowNetwork in
                try await ResourceRead().read(resource, network: allowNetwork)
            }
            try Task.checkCancellation()
            if let original = candidate.fingerprint, let render = renders[asset.id] {
                await progress("Checking flattened backup · \(resource.originalFilename)")
                do {
                    let current = try await ResourceRead().read(render, network: network)
                    candidate = Candidate(asset, original, detail: candidate.readDetail, current: current)
                } catch {
                    try Task.checkCancellation()
                    candidate = Candidate(asset, original, detail: PhotosFailure(error).description)
                }
            }
            candidates[Matcher.key(resource.originalFilename), default: []].append(candidate)
        }
        return Matcher.resolve(files, candidates: candidates, observations: observations)
    }

    func moveToRecentlyDeleted(_ rows: [ReviewRow]) async throws {
        let permission = PHPhotoLibrary.authorizationStatus(for: .readWrite)
        guard permission == .authorized || permission == .limited else {
            throw ReviewError("Photos access changed. Check Settings and scan again.")
        }
        let ids = rows.compactMap(\.video?.id)
        guard !rows.isEmpty, ids.count == rows.count, Set(ids).count == ids.count,
              rows.allSatisfy({ $0.issue == nil }) else { throw ReviewError("Review the matches again.") }
        let fetched = PHAsset.fetchAssets(withLocalIdentifiers: ids, options: libraryFetchOptions())
        var current: [String: PHAsset] = [:]
        fetched.enumerateObjects { asset, _, _ in current[asset.localIdentifier] = asset }
        var approved: [PHAsset] = []
        for row in rows {
            guard let reviewed = row.video, let asset = current[reviewed.id], asset.mediaType == .video else {
                throw ReviewError("A reviewed video is no longer available. Scan again.")
            }
            let originals = PHAssetResource.assetResources(for: asset).filter { $0.type == .video }
            guard row.stillMatches(snapshot(asset), originalNames: originals.map(\.originalFilename)) else {
                throw ReviewError("A reviewed video changed. Scan again.")
            }
            approved.append(asset)
        }
        let exactSelection = approved as NSArray
        try await PHPhotoLibrary.shared().performChanges {
            PHAssetChangeRequest.deleteAssets(exactSelection)
        }
    }
}
