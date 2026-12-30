import AVFoundation
import CoreLocation
import CryptoKit
import Foundation
import OSLog
import Photos
import SwiftUI
import UIKit

// Windows publishes a finished video by rename into Restore Inbox/<sha256>/.
// Only this queue is consumed. Manifests and manually transferred files stay separate.
// A queued payload alone is never permission to import. Windows publishes a
// short-lived, single-use ticket only after an explicit Restore command.
func claimRestore(_ job: URL) throws -> Bool {
    struct Ticket: Decodable { let job: String; let request: UUID }
    let url = job.appendingPathComponent("import-now.json")
    guard let modified = try? url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate,
          (-180...2).contains(modified.timeIntervalSinceNow),
          let data = try? Data(contentsOf: url),
          let order = try? JSONDecoder().decode(Ticket.self, from: data),
          order.job == job.lastPathComponent else { return false }
    // Never defer an import until an extraction finishes.
    try FileManager.default.removeItem(at: url)
    return BackupProgress.read()?.active != true
}

actor RestoreInbox {
    static let shared = RestoreInbox()
    private var failed = Set<URL>()

    func retryFailures() { failed.removeAll() }

    private func originalDigest(_ file: URL) throws -> String {
        let input = try FileHandle(forReadingFrom: file)
        defer { try? input.close() }
        var hash = SHA256()
        while let bytes = try input.read(upToCount: 1024 * 1024), !bytes.isEmpty {
            try Task.checkCancellation()
            hash.update(data: bytes)
        }
        return hash.finalize().map { String(format: "%02x", $0) }.joined()
    }

    static func captureMetadata(_ file: URL) -> (Date?, CLLocation?) {
        let asset = AVURLAsset(url: file)
        let tags = asset.metadata(forFormat: .quickTimeMetadata)
        let dateTag = AVMetadataItem.metadataItems(from: tags, filteredByIdentifier: .quickTimeMetadataCreationDate).first
        let date = dateTag?.dateValue ?? dateTag?.stringValue.flatMap { ISO8601DateFormatter().date(from: $0) }
            ?? asset.creationDate?.dateValue
        guard let tag = AVMetadataItem.metadataItems(from: tags, filteredByIdentifier: .quickTimeMetadataLocationISO6709).first,
              let text = tag.stringValue else { return (date, nil) }
        let scanner = Scanner(string: text)
        scanner.locale = Locale(identifier: "en_US_POSIX")
        guard let lat = scanner.scanDouble(), let lon = scanner.scanDouble(),
              CLLocationCoordinate2DIsValid(CLLocationCoordinate2D(latitude: lat, longitude: lon)) else { return (date, nil) }
        if let altitude = scanner.scanDouble() {
            return (date, CLLocation(coordinate: CLLocationCoordinate2D(latitude: lat, longitude: lon),
                                     altitude: altitude, horizontalAccuracy: -1, verticalAccuracy: -1,
                                     timestamp: date ?? Date()))
        }
        return (date, CLLocation(latitude: lat, longitude: lon))
    }

    func next(preserveHidden: Bool) throws -> String? {
        let fm = FileManager.default
        let inbox = fm.urls(for: .documentDirectory, in: .userDomainMask)[0].appendingPathComponent("Restore Inbox")
        try fm.createDirectory(at: inbox, withIntermediateDirectories: true)
        for name in ["hidden-restores-v1", "favorite-restores-v1"] {
            let capability = inbox.appendingPathComponent(name)
            if !fm.fileExists(atPath: capability.path) { try Data().write(to: capability, options: .atomic) }
        }
        let jobs = try fm.contentsOfDirectory(at: inbox, includingPropertiesForKeys: [.isDirectoryKey, .isSymbolicLinkKey],
                                              options: [.skipsHiddenFiles])
        for job in jobs.sorted(by: { $0.lastPathComponent < $1.lastPathComponent }) {
            let name = job.lastPathComponent
            let wasHidden = name.hasSuffix(".hidden")
            let digest = wasHidden ? String(name.dropLast(".hidden".count)) : name
            guard digest.utf8.count == 64, digest.utf8.allSatisfy({ (48...57).contains($0) || (97...102).contains($0) }),
                  !failed.contains(job) else { continue }
            let values = try job.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
            guard values.isDirectory == true, values.isSymbolicLink != true else { continue }
            let done = job.appendingPathComponent("imported.receipt")
            if fm.fileExists(atPath: done.path) { continue }
            let pending = job.appendingPathComponent("pending.receipt")
            do {
                if fm.fileExists(atPath: pending.path) {
                    let id = try String(contentsOf: pending, encoding: .utf8)
                    let options = PHFetchOptions()
                    options.includeHiddenAssets = true
                    guard !id.isEmpty, PHAsset.fetchAssets(withLocalIdentifiers: [id], options: options).count == 1 else {
                        throw ReviewError("An earlier import was interrupted. Check Hidden and Recently Saved in Photos before retrying.")
                    }
                    try fm.moveItem(at: pending, to: done)
                    return "Confirmed a previous import in Photos."
                }
                let files = try fm.contentsOfDirectory(at: job, includingPropertiesForKeys: [.isRegularFileKey, .isSymbolicLinkKey],
                                                       options: [.skipsHiddenFiles]).filter {
                    ["mov", "mp4", "m4v"].contains($0.pathExtension.lowercased())
                }
                guard let file = files.first, try claimRestore(job) else { continue }
                let attrs = try file.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey])
                guard files.count == 1, attrs.isRegularFile == true, attrs.isSymbolicLink != true,
                      try originalDigest(file) == digest else {
                    throw ReviewError("The received video failed verification against the PC export.")
                }
                try Task.checkCancellation()
                let (date, location) = Self.captureMetadata(file)
                // The sender publishes this marker before the verified movie's final rename.
                let favorite = fm.fileExists(atPath: job.appendingPathComponent("favorite-v1").path)
                // A durable pending receipt prevents a second creation if the process
                // stops between the Photos commit and publication of the final receipt.
                try Data().write(to: pending, options: .withoutOverwriting)
                do {
                    try PHPhotoLibrary.shared().performChangesAndWait {
                        let request = PHAssetCreationRequest.forAsset()
                        if favorite { request.isFavorite = true }
                        if wasHidden && preserveHidden { request.isHidden = true }
                        if let date { request.creationDate = date }
                        if let location { request.location = location }
                        let options = PHAssetResourceCreationOptions()
                        options.originalFilename = file.lastPathComponent
                        options.shouldMoveFile = true
                        request.addResource(with: .video, fileURL: file, options: options)
                        if let id = request.placeholderForCreatedAsset?.localIdentifier {
                            try? id.write(to: pending, atomically: true, encoding: .utf8)
                        }
                    }
                } catch {
                    // Photos declined the transaction. Leave the source for a retry.
                    try fm.removeItem(at: pending)
                    throw error
                }
                try fm.moveItem(at: pending, to: done)
                return wasHidden && preserveHidden ? "Restored \(file.lastPathComponent) to Hidden."
                    : "Imported \(file.lastPathComponent) into Photos."
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                failed.insert(job)
                throw error
            }
        }
        return nil
    }
}

@MainActor
final class RestoreMonitor: ObservableObject {
    @Published var message = "Waiting for Windows. Keep Photo Shuttle open."
    @Published var failure: String?
    @Published var attempt = 0
    private let log = Logger(subsystem: "local.videoarchive.review", category: "Photos import")

    func run(preserveHidden: Bool, imports: Bool, network: Bool, legacyCapture: Bool) async {
        log.notice("Starting foreground restore watcher")
        while UIApplication.shared.applicationState != .active {
            do { try await Task.sleep(nanoseconds: 300_000_000) } catch { return }
        }
        let current = PHPhotoLibrary.authorizationStatus(for: .readWrite)
        if current == .notDetermined { message = "Allow Photos access to start importing." }
        log.notice("Initial Photos permission: \(current.rawValue, privacy: .public)")
        let status = current == .notDetermined ? await PHPhotoLibrary.requestAuthorization(for: .readWrite) : current
        guard !Task.isCancelled else { return }
        log.notice("Resolved Photos permission: \(status.rawValue, privacy: .public)")
        guard status == .authorized || status == .limited else {
            failure = "Allow Photos access in Settings, then retry."
            return
        }
        await RestoreInbox.shared.retryFailures()
        message = "Waiting for Windows. Keep Photo Shuttle open."
        failure = nil
        while !Task.isCancelled {
            do {
                if (imports || legacyCapture), UIApplication.shared.applicationState == .active,
                   let result = try await processEditedMovies(preserveHidden: preserveHidden, imports: imports, network: network, legacyCapture: legacyCapture) {
                    message = result
                    failure = nil
                    continue
                }
                if UIApplication.shared.applicationState == .active,
                   let result = try await prepareWindowsExport(network: network) {
                    message = result
                    failure = nil
                    continue
                }
                if imports, UIApplication.shared.applicationState == .active,
                   let result = try await RestoreInbox.shared.next(preserveHidden: preserveHidden) {
                    message = result
                    continue
                }
            } catch is CancellationError { return }
            catch {
                let ns = error as NSError
                log.error("Import failed: \(ns.domain, privacy: .public) \(ns.code, privacy: .public)")
                failure = error.localizedDescription
            }
            try? await Task.sleep(nanoseconds: 1_000_000_000)
        }
    }
}
