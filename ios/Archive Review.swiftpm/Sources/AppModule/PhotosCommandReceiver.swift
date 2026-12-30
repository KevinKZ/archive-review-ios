import ArchiveCore
import Photos
import SwiftUI
import UIKit

private struct ReceiverHeartbeat: Encodable {
    let version = 1
    let session: UUID
    let tick: Int
}

private struct CommandReceipt: Encodable {
    let id: UUID
    let session: UUID
    let action: PhotosCommand.Action
    let assets: [UUID]
    let state: String
    let message: String
    let presentation: String?
    let capture: String?
}

@MainActor
final class PhotosCommandReceiver: ObservableObject {
    @Published var status = "Waiting for a Windows command."
    @Published var videos: [PHAsset] = []
    @Published var index = 0
    @Published var showing = false
    @Published var previewNote = ""
    private var processing = false
    private var tick: Int { Int(ProcessInfo.processInfo.systemUptime) }

    func listen() async {
        let fm = FileManager.default
        let session = UUID()
        do {
            let root = try fm.url(for: .documentDirectory, in: .userDomainMask, appropriateFor: nil, create: false)
                .appendingPathComponent("Photos Commands v1")
            let inbox = root.appendingPathComponent(session.uuidString)
            try fm.createDirectory(at: root, withIntermediateDirectories: true)
            while !Task.isCancelled && UIApplication.shared.applicationState == .active {
                if !processing {
                    let heartbeat = ReceiverHeartbeat(session: session, tick: tick)
                    try JSONEncoder().encode(heartbeat).write(to: root.appendingPathComponent("receiver.json"), options: .atomic)
                    let jobs = fm.fileExists(atPath: inbox.path) ? try fm.contentsOfDirectory(at: inbox, includingPropertiesForKeys: nil) : []
                    for job in jobs {
                        guard !Task.isCancelled, UIApplication.shared.applicationState == .active else { return }
                        guard let id = UUID(uuidString: job.lastPathComponent),
                              !fm.fileExists(atPath: job.appendingPathComponent("receipt.json").path),
                              let data = try? Data(contentsOf: job.appendingPathComponent("request.json")),
                              let command = try? JSONDecoder().decode(PhotosCommand.self, from: data),
                              command.id == id else { continue }
                        processing = true
                        await process(command, in: job, session: session)
                        processing = false
                    }
                }
                try await Task.sleep(nanoseconds: 800_000_000)
            }
        } catch {
            if !Task.isCancelled { status = "USB receiver stopped. Reopen Archive Review. \(error.localizedDescription)" }
        }
    }

    private func process(_ command: PhotosCommand, in folder: URL, session: UUID) async {
        let receipt = folder.appendingPathComponent("receipt.json")
        func record(_ state: String, _ message: String, presentation: String? = nil, capture: String? = nil) throws {
            let result = CommandReceipt(id: command.id, session: command.session, action: command.action,
                                        assets: command.assets, state: state, message: message,
                                        presentation: presentation, capture: capture)
            try JSONEncoder().encode(result).write(to: receipt, options: .atomic)
            status = message
        }
        var applied = false
        do {
            guard command.accepts(job: command.id, foreground: session, currentTick: tick) else {
                throw ReviewError("The request expired. Send a fresh command with Archive Review open.")
            }
            // Persist the claim before calling Photos. An interrupted request is never replayed.
            try record("processing", "Resolving \(command.assets.count) selected video(s)…")
            let auth = PHPhotoLibrary.authorizationStatus(for: .readWrite)
            guard auth == .authorized || auth == .limited else {
                throw ReviewError("Allow Photos access for Archive Review in iPhone Settings.")
            }
            let wanted = Set(command.assets)
            var found: [UUID: PHAsset] = [:]
            func match(_ candidates: PHFetchResult<PHAsset>) {
                candidates.enumerateObjects { asset, _, stop in
                    if asset.mediaType == .video, let raw = asset.localIdentifier.split(separator: "/").first,
                       let id = UUID(uuidString: String(raw)), wanted.contains(id) {
                        found[id] = asset
                        if found.count == wanted.count { stop.pointee = true }
                    }
                }
            }
            match(PHAsset.fetchAssets(with: .video, options: libraryFetchOptions()))
            if found.count < wanted.count,
               let hidden = PHAssetCollection.fetchAssetCollections(with: .smartAlbum,
                   subtype: .smartAlbumAllHidden, options: nil).firstObject {
                match(PHAsset.fetchAssets(in: hidden, options: libraryFetchOptions()))
            }
            let ordered = command.assets.compactMap { found[$0] }
            guard ordered.count == wanted.count else {
                throw ReviewError("Photos can access \(ordered.count) of \(wanted.count) selected videos. A locked Hidden collection, limited access, or an item removed since the Windows scan can cause this. The command stopped.")
            }
            guard !Task.isCancelled, UIApplication.shared.applicationState == .active else {
                throw ReviewError("Archive Review left the foreground before it could execute the command.")
            }
            switch command.action {
            case .remove:
                guard ordered.allSatisfy({ $0.canPerform(.delete) && $0.sourceType == .typeUserLibrary }) else {
                    throw ReviewError("Select only removable videos in your personal or shared iCloud Photos library. Shared Album and computer-synced items are excluded.")
                }
                let names = ordered.prefix(3).compactMap { video in
                    PHAssetResource.assetResources(for: video).first { $0.type == .video }?.originalFilename
                }.joined(separator: ", ")
                status = "Confirm removal in Photos · " + names + (ordered.count > 3 ? " and \(ordered.count - 3) more" : "")
                try await PHPhotoLibrary.shared().performChanges {
                    PHAssetChangeRequest.deleteAssets(ordered as NSArray)
                }
                applied = true
                try record("completed", "Photos confirmed removal of \(ordered.count) video(s). Rescan the Windows library to refresh it.")
            case .show:
                videos = ordered
                index = 0
                // Finish writing the receipt even if iOS backgrounds us during the handoff.
                let task = UIApplication.shared.beginBackgroundTask(withName: "Photos search receipt")
                defer { if task != .invalid { UIApplication.shared.endBackgroundTask(task) } }
                if let search = try await openCurrentInPhotos() {
                    try record("completed", "Photos accepted the date search. Select the matching video or return to Archive Review for the exact preview.",
                               presentation: "search", capture: search.capture)
                } else {
                    showing = true
                    try record("completed", previewNote, presentation: "preview")
                }
            }
        } catch {
            if applied {
                status = "Photos confirmed removal, but saving the receipt failed. Rescan the library before sending another command."
                return
            }
            do { try record("failed", error.localizedDescription) }
            catch { status = "Could not save the response to the Windows command." }
        }
    }

    @discardableResult
    func openCurrentInPhotos() async throws -> PhotosSearch? {
        guard videos.indices.contains(index),
              let asset = PHAsset.fetchAssets(withLocalIdentifiers: [videos[index].localIdentifier],
                                             options: libraryFetchOptions()).firstObject,
              asset.mediaType == .video else {
            previewNote = "Photos can no longer access this selection. Refresh the Windows library."
            throw ReviewError(previewNote)
        }
        guard let search = PhotosSearch(date: asset.creationDate, hidden: asset.isHidden) else {
            previewNote = asset.isHidden
                ? "Hidden videos stay in Archive Review for private preview."
                : "No searchable capture date. Preview the video in Archive Review."
            return nil
        }
        guard await UIApplication.shared.open(search.url) else {
            previewNote = "Photos declined the search. Preview the video in Archive Review."
            return nil
        }
        previewNote = "Photos searches by date. Use this preview for the exact selection."
        return search
    }
}

struct CommandVideoView: View {
    @ObservedObject var receiver: PhotosCommandReceiver
    let network: Bool
    var body: some View {
        NavigationStack {
            if receiver.videos.indices.contains(receiver.index) {
                let asset = receiver.videos[receiver.index]
                let name = PHAssetResource.assetResources(for: asset).first(where: { $0.type == .video })?.originalFilename ?? "Selected video"
                VStack {
                    Text("Video \(receiver.index + 1) of \(receiver.videos.count)").font(.headline)
                    VideoPreview(assetID: asset.localIdentifier, filename: name, allowDownloads: network)
                        .id(asset.localIdentifier)
                    Text(receiver.previewNote).font(.footnote)
                    HStack {
                        Button("Open in Photos") { Task { _ = try? await receiver.openCurrentInPhotos() } }
                            .disabled(asset.isHidden || asset.creationDate == nil)
                        Button("Next video") {
                            receiver.index += 1
                            Task { _ = try? await receiver.openCurrentInPhotos() }
                        }.disabled(receiver.index + 1 >= receiver.videos.count)
                    }
                }.padding()
                .toolbar { Button("Done") { receiver.showing = false } }
            }
        }
    }
}
