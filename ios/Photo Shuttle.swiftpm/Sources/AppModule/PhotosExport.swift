import ArchiveCore
import AVFoundation
import Foundation
import Photos
import PhotosUI
import SwiftUI
import UniformTypeIdentifiers

private struct ExportOrder: Codable {
    let asset: UUID
    let filename: String
    let version: String
}

private struct ExportRecord: Codable {
    let asset: UUID
    let version, filename, digest: String
    let bytes: Int64
    let seconds: Double
    let modified, captured, latitude, longitude: Double?
    let hidden, favorite, edited: Bool
}

private struct ExportJob: Identifiable {
    let id: UUID
    let folder: URL
    let order: ExportOrder

    func load<T: Decodable>(_ filename: String, as type: T.Type) throws -> T {
        try JSONDecoder().decode(type, from: Data(contentsOf: folder.appendingPathComponent(filename)))
    }
    var record: ExportRecord? { try? load("export.json", as: ExportRecord.self) }
    func acknowledged(_ record: ExportRecord) -> Bool {
        let ack = try? load("verified.json", as: [String: String].self)
        return confirmsVideoExport(ack, job: id, digest: record.digest)
    }
    var payload: URL { folder.appendingPathComponent("resource-6") }

    // An older USB import may have created the flattened asset without its heart.
    // Resolve that exact import using its receipt, even after staging was cleared.
    func importedCopy(_ record: ExportRecord) -> String? {
        guard record.favorite, record.asset == order.asset, record.version == order.version,
              acknowledged(record) else { return nil }
        let inbox = folder.deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Restore Inbox")
        let job = inbox.appendingPathComponent(record.digest + (record.hidden ? ".hidden" : ""))
        guard let id = try? String(contentsOf: job.appendingPathComponent("imported.receipt"), encoding: .utf8),
              let first = id.split(separator: "/").first, let uuid = UUID(uuidString: String(first)),
              uuid != record.asset else { return nil }
        return id
    }
}

private func restoreFavorite(_ id: String, record: ExportRecord, network: Bool) async throws {
    func lookup() throws -> PHAsset {
        let result = PHAsset.fetchAssets(withLocalIdentifiers: [id], options: libraryFetchOptions())
        guard let asset = result.firstObject, asset.mediaType == .video else {
            throw ReviewError("The previously imported video is unavailable in Photos.")
        }
        return asset
    }
    let asset = try lookup()
    let originals = PHAssetResource.assetResources(for: asset).filter { $0.type == .video }
    guard originals.count == 1,
          try await ResourceRead().read(originals[0], network: network) == Fingerprint(record.bytes, record.digest) else {
        throw ReviewError("The imported movie differs from this export. Favorite was left unchanged.")
    }
    if asset.isFavorite { return }
    guard asset.canPerform(.properties), try lookup().modificationDate == asset.modificationDate else {
        throw ReviewError("The video changed or cannot be updated. Refresh and try again.")
    }
    try await PHPhotoLibrary.shared().performChanges {
        PHAssetChangeRequest(for: asset).isFavorite = true
    }
    guard try lookup().isFavorite else { throw ReviewError("Photos did not confirm the Favorite change.") }
}

private func exportJobs() throws -> [ExportJob] {
    let root = try FileManager.default.url(for: .documentDirectory, in: .userDomainMask,
                                            appropriateFor: nil, create: false).appendingPathComponent("Photos Exports v1")
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    return try FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: nil).compactMap { folder in
        guard let id = UUID(uuidString: folder.lastPathComponent),
              let data = try? Data(contentsOf: folder.appendingPathComponent("request.json")),
              let order = try? JSONDecoder().decode(ExportOrder.self, from: data),
              ["original", "current"].contains(order.version) else { return nil }
        return ExportJob(id: id, folder: folder, order: order)
    }.sorted { ($0.order.filename, $0.id.uuidString) < ($1.order.filename, $1.id.uuidString) }
}

private func sourceAsset(_ job: ExportJob) throws -> PHAsset {
    let opts = libraryFetchOptions()
    let assets = PHAsset.fetchAssets(with: .video, options: opts)
    var match: PHAsset?
    assets.enumerateObjects { asset, _, stop in
        if asset.localIdentifier.split(separator: "/").first.map(String.init)?.uppercased() == job.order.asset.uuidString {
            match = asset
            stop.pointee = true
        }
    }
    guard let match else { throw ReviewError("This video is unavailable in the accessible Photos library.") }
    return match
}

private actor ExportGate {
    static let shared = ExportGate()
    private var busy = Set<UUID>()
    func prepare(_ job: ExportJob, network: Bool) async throws {
        guard busy.insert(job.id).inserted else { throw ReviewError("This video is already being prepared.") }
        defer { busy.remove(job.id) }
        try await writeMovie(job, network: network)
    }
}

func prepareWindowsExport(network: Bool) async throws -> String? {
    struct Preparation: Decodable { let request: String; let repairDigest: String? }
    for job in try exportJobs() {
        try Task.checkCancellation()
        let marker = job.folder.appendingPathComponent("prepare.json")
        guard FileManager.default.fileExists(atPath: marker.path),
              let ticket = try? job.load("prepare.json", as: Preparation.self),
              UUID(uuidString: ticket.request) != nil else { continue }
        // Do not recreate deliberately cleared exports from a stale preparation ticket.
        if let prior = job.record {
            guard ticket.repairDigest == prior.digest, !job.acknowledged(prior),
                  !FileManager.default.fileExists(atPath: job.payload.path) else { continue }
        } else if ticket.repairDigest != nil { continue }
        let errorURL = job.folder.appendingPathComponent("prepare-error.json")
        if let prior = try? job.load("prepare-error.json", as: [String: String].self),
           prior["request"] == ticket.request { continue }
        do {
            try await ExportGate.shared.prepare(job, network: network)
            return "Prepared " + job.order.filename + " for Windows."
        } catch is CancellationError { throw CancellationError() }
        catch {
            try JSONEncoder().encode(["request": ticket.request, "message": error.localizedDescription])
                .write(to: errorURL, options: .atomic)
            throw error
        }
    }
    return nil
}

private func writeMovie(_ job: ExportJob, network: Bool) async throws {
    let asset = try sourceAsset(job)
    let previous = job.record
    if let previous {
        guard !job.acknowledged(previous), !FileManager.default.fileExists(atPath: job.payload.path) else {
            throw ReviewError("This export is already prepared.")
        }
    }
    let resources = PHAssetResource.assetResources(for: asset)
    guard let original = resources.first(where: { $0.type == .video }) else { throw ReviewError("Original video unavailable.") }
    let full = resources.first { $0.type == .fullSizeVideo }
    let edited = full != nil || resources.contains { $0.type == .adjustmentData }
    let current = job.order.version == "current"
    let native = current && edited ? full : original
    let temp = job.folder.appendingPathComponent(UUID().uuidString + ".mov")
    defer { try? FileManager.default.removeItem(at: temp) }
    if let native {
        let options = PHAssetResourceRequestOptions()
        options.isNetworkAccessAllowed = network
        try await PHAssetResourceManager.default().writeData(for: native, toFile: temp, options: options)
    } else {
        try await renderCurrent(asset, to: temp, network: network)
    }
    let movie = AVURLAsset(url: temp)
    let seconds = try await movie.load(.duration).seconds
    let tracks = try await movie.loadTracks(withMediaType: .video)
    guard seconds.isFinite, seconds > 0, !tracks.isEmpty, !current || abs(seconds - asset.duration) < 0.1 else {
        throw ReviewError("Exported video does not match the requested version.")
    }
    let type = native.flatMap { UTType($0.uniformTypeIdentifier) } ?? .quickTimeMovie
    let name = URL(fileURLWithPath: original.originalFilename).lastPathComponent as NSString
    let filename = UTType(filenameExtension: name.pathExtension) == type ? name as String :
        name.deletingPathExtension + "." + (type.preferredFilenameExtension ?? "mov")
    let bytes = try temp.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0
    let record = ExportRecord(asset: job.order.asset, version: job.order.version, filename: filename,
        digest: try movieHash(temp), bytes: Int64(bytes), seconds: seconds,
        modified: asset.modificationDate?.timeIntervalSince1970, captured: asset.creationDate?.timeIntervalSince1970,
        latitude: asset.location?.coordinate.latitude, longitude: asset.location?.coordinate.longitude,
        hidden: asset.isHidden, favorite: asset.isFavorite, edited: edited)
    guard bytes > 0, try sourceAsset(job).modificationDate == asset.modificationDate else {
        throw ReviewError("The video changed. Prepare it again.")
    }
    let fm = FileManager.default
    if let previous {
        guard previous.asset == record.asset, previous.version == record.version,
              previous.digest == record.digest, previous.bytes == record.bytes,
              previous.modified == record.modified, !job.acknowledged(previous) else {
            throw ReviewError("The video differs from the original request. Request a new export in Windows.")
        }
        try fm.moveItem(at: temp, to: job.payload)
        return
    }
    if fm.fileExists(atPath: job.payload.path) { try fm.removeItem(at: job.payload) }
    try fm.moveItem(at: temp, to: job.payload)
    try JSONEncoder().encode(record).write(to: job.folder.appendingPathComponent("export.json"), options: .atomic)
}

private func replaceMovie(_ job: ExportJob) async throws {
    guard let record = job.record, record.asset == job.order.asset, record.version == "current", record.edited,
          job.acknowledged(record), try movieHash(job.payload) == record.digest else {
        throw ReviewError("A verified PC copy of the current edit is required.")
    }
    let asset = try sourceAsset(job)
    guard let modified = asset.modificationDate?.timeIntervalSince1970, modified == record.modified,
          asset.canPerform(.delete), asset.sourceType == .typeUserLibrary else {
        throw ReviewError("Photos cannot replace this source, or the edit changed. Export it again.")
    }
    let albums = PHAssetCollection.fetchAssetCollectionsContaining(asset, with: .album, options: nil)
    var writable: [PHAssetCollection] = []
    albums.enumerateObjects { album, _, _ in
        if album.canPerform(.addContent) { writable.append(album) }
    }
    // Photos commits the creation, writable album memberships and deletion together.
    try await PHPhotoLibrary.shared().performChanges {
        let creation = PHAssetCreationRequest.forAsset()
        creation.creationDate = asset.creationDate
        creation.location = asset.location
        creation.isHidden = asset.isHidden
        creation.isFavorite = asset.isFavorite
        let options = PHAssetResourceCreationOptions()
        options.originalFilename = record.filename
        options.uniformTypeIdentifier = UTType(filenameExtension: (record.filename as NSString).pathExtension)?.identifier
        creation.addResource(with: .video, fileURL: job.payload, options: options)
        if let placeholder = creation.placeholderForCreatedAsset {
            for album in writable {
                PHAssetCollectionChangeRequest(for: album)?.addAssets([placeholder] as NSArray)
            }
        }
        PHAssetChangeRequest.deleteAssets([asset] as NSArray)
    }
    try FileManager.default.removeItem(at: job.payload)
}

struct PhotosExportView: View {
    let network: Bool
    @State private var jobs: [ExportJob] = []
    @State private var message = ""
    @State private var busy = false
    @State private var confirm: ExportJob?
    @State private var confirmedFavorites = Set<String>()
    @State private var picked: PhotosPickerItem?

    private func addPicked(_ item: PhotosPickerItem) async throws {
        let permission = await PHPhotoLibrary.requestAuthorization(for: .readWrite)
        guard [.authorized, .limited].contains(permission), let id = item.itemIdentifier,
              let asset = PHAsset.fetchAssets(withLocalIdentifiers: [id], options: libraryFetchOptions()).firstObject,
              let prefix = id.split(separator: "/").first, let uuid = UUID(uuidString: String(prefix)),
              let original = PHAssetResource.assetResources(for: asset).first(where: { $0.type == .video }) else {
            throw ReviewError("Allow Photos access to the selected video.")
        }
        let order = ExportOrder(asset: uuid, filename: original.originalFilename, version: "current")
        let root = try FileManager.default.url(for: .documentDirectory, in: .userDomainMask,
                                                appropriateFor: nil, create: true)
        let folder = root.appendingPathComponent("Photos Exports v1").appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try JSONEncoder().encode(order).write(to: folder.appendingPathComponent("request.json"), options: .atomic)
    }

    private func reload() {
        do { jobs = try exportJobs() } catch { message = error.localizedDescription }
    }

    private func run(_ action: @escaping () async throws -> Void) {
        busy = true
        message = "Working…"
        Task {
            do { try await action(); message = "Finished." }
            catch { message = error.localizedDescription }
            busy = false
            reload()
        }
    }

    var body: some View {
        List {
            PhotosPicker("Choose a video on this iPhone", selection: $picked, matching: .videos, photoLibrary: .shared())
                .onChange(of: picked) { item in
                    if let item { run { try await addPicked(item); picked = nil } }
                }
            Button("Refresh requests and PC confirmations") { reload() }
            if jobs.isEmpty { Text("Choose a video here or request one from Photos library on Windows.") }
            if !message.isEmpty { Text(message) }
            ForEach(jobs) { job in
                Section {
                    if let record = job.record {
                        Text("\(record.filename) · \(record.seconds, specifier: "%.1f") s")
                        if let id = job.importedCopy(record) {
                            if confirmedFavorites.contains(id) {
                                Label("Imported copy verified as Favorite", systemImage: "heart.fill")
                            } else {
                                Button("Restore Favorite on imported copy") {
                                    run {
                                        try await restoreFavorite(id, record: record, network: network)
                                        confirmedFavorites.insert(id)
                                    }
                                }
                            }
                        }
                        if !FileManager.default.fileExists(atPath: job.payload.path) {
                            if job.acknowledged(record) {
                                Text("Staged file cleared")
                            } else {
                                Button("Prepare missing file again") {
                                    run { try await ExportGate.shared.prepare(job, network: network) }
                                }
                            }
                        } else if job.acknowledged(record) {
                            Text("PC copy verified")
                            if record.edited && record.version == "current" {
                                Button("Replace original with flattened video…", role: .destructive) { confirm = job }
                            }
                            Button("Clear staged file and keep Photos as is") {
                                run { try FileManager.default.removeItem(at: job.payload) }
                            }
                        } else { Text("Ready for Collect on Windows") }
                    } else {
                        Button("Prepare \(job.order.version == "current" ? "current version" : "original") for PC") {
                            run {
                                let permission = await PHPhotoLibrary.requestAuthorization(for: .readWrite)
                                guard [.authorized, .limited].contains(permission) else { throw ReviewError("Allow Photos access in Settings.") }
                                try await ExportGate.shared.prepare(job, network: network)
                            }
                        }
                    }
                } header: { Text(job.order.filename) }
            }
        }
        .navigationTitle("Photos exports")
        .disabled(busy)
        .onAppear { reload() }
        .alert(item: $confirm) { job in
            Alert(title: Text("Replace \(job.order.filename)?"),
                  message: Text("Photos creates a new video at the capture date with the current edits baked in, copies location, Hidden, Favorite and writable albums, and moves the editable original to Recently Deleted across synced devices. The new item has a new identity. Check Shared Library placement afterward. The trim cannot be undone in the new video."),
                  primaryButton: .destructive(Text("Replace in Photos")) { run { try await replaceMovie(job) } },
                  secondaryButton: .cancel())
        }
    }
}
