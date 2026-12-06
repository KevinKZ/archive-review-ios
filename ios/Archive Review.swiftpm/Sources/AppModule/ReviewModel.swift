import ArchiveCore
import CryptoKit
import Foundation
import Photos
import SwiftUI

private func readManifest(_ url: URL) async throws -> Data {
    let scoped = url.startAccessingSecurityScopedResource()
    defer { if scoped { url.stopAccessingSecurityScopedResource() } }
    var coordinationError: NSError?
    var result: Result<Data, Error>?
    NSFileCoordinator(filePresenter: nil).coordinate(readingItemAt: url, options: [], error: &coordinationError) { readable in
        result = Result { try Data(contentsOf: readable) }
    }
    if let coordinationError { throw coordinationError }
    guard let result else { throw ReviewError("Could not open this manifest.") }
    return try result.get()
}

@MainActor
final class ReviewModel: ObservableObject {
    @Published var batchLabel = ""
    @Published var rows: [ReviewRow] = []
    @Published var selected: Set<String> = []
    @Published var completed: Set<String> = []
    @Published var historicalRows: [ReviewRow] = []
    @Published var network = false
    @Published var scanning = false
    @Published var submitting = false
    @Published var message = ""
    @Published var errorText: String?
    private let library = DeviceLibrary()
    private var files: [ExportedVideo] = []
    private var task: Task<Void, Never>?
    private var generation = UUID()
    private let documents = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
    private var journal: RemovalJournal?
    private var manifestData = Data()
    private var usbSnapshot: URL?
    private var pendingRequests = 0
    private var retryReceipt: (URL, Date)?
    @Published var needsSave = false

    var hasBatch: Bool { !files.isEmpty }
    var removedFiles: [ExportedVideo] { files.filter { completed.contains($0.id) } }
    var available: [ReviewRow] { rows.filter { $0.video != nil && !completed.contains($0.id) } }
    var selection: [ReviewRow] { available.filter { selected.contains($0.id) } }

    func load(_ url: URL) {
        guard !submitting, !needsSave else { return }
        cancelScan()
        files = []; rows = []; selected = []; completed = []
        historicalRows = []
        journal = nil
        batchLabel = url.lastPathComponent
        message = "Opening the manifest…"
        scanning = true
        let token = generation
        task = Task {
            do {
                let data = try await readManifest(url)
                let imported = try ExportReader.read(data)
                guard generation == token else { return }
                guard let identity = imported.sessionIdentity else { throw ReviewError("Sync the original Windows session manifest with the iPhone.") }
                let session = SHA256.hash(data: Data(identity.utf8)).map { String(format: "%02x", $0) }.joined()
                let store = try RemovalJournal(root: documents.appendingPathComponent(RemovalJournal.directoryName), session: session)
                let local = url.standardizedFileURL.resolvingSymlinksInPath()
                usbSnapshot = local.deletingLastPathComponent().path == documents.standardizedFileURL.resolvingSymlinksInPath().path
                    ? local : nil
                let history = try store.reconcile(data, usbSnapshot: usbSnapshot)
                journal = store
                manifestData = data
                completed = history.completed
                pendingRequests = history.pending
                files = imported.videos
                if let date = imported.started {
                    batchLabel = "PC export · " + date.formatted(date: .abbreviated, time: .shortened)
                }
                task = nil
                scan()
            } catch {
                guard generation == token else { return }
                scanning = false
                task = nil
                errorText = "Could not open the PC export. \(error.localizedDescription)"
            }
        }
    }

    func cancelScan() {
        generation = UUID()
        task?.cancel()
        task = nil
        scanning = false
        message = "Verification stopped."
    }

    func enableSync() {
        do {
            try FileManager.default.createDirectory(at: documents.appendingPathComponent(RemovalJournal.directoryName),
                                                    withIntermediateDirectories: true)
        } catch { errorText = "Could not enable USB sync. \(error.localizedDescription)" }
    }

    var pendingNotice: String? {
        pendingRequests == 0 ? nil : "\(pendingRequests) removal request(s) have an unconfirmed outcome. Check Photos and Recently Deleted. Sync records only confirmed removals."
    }

    func scan() {
        guard hasBatch, !submitting, !needsSave else { return }
        cancelScan()
        let token = generation
        let inputs = files.filter { !completed.contains($0.id) }
        let allowNetwork = network
        scanning = true
        rows = []; historicalRows = []; selected = []
        guard !inputs.isEmpty else {
            scanning = false
            message = "Photos has confirmed removal of all \(completed.count) videos in this session."
            return
        }
        message = "Opening Photos…"
        task = Task {
            do {
                let review = try await library.scan(inputs, network: allowNetwork) { text in
                    if self.generation == token { self.message = text }
                }
                guard generation == token else { return }
                historicalRows = review.filter(\.historicallyAbsent)
                rows = review.filter { !$0.historicallyAbsent }
                message = "\(available.count) of \(rows.count) remaining videos available to select. \(completed.count) confirmed removals. \(historicalRows.count) historical removals inferred from the verified archive and library check."
            } catch {
                guard generation == token else { return }
                errorText = error.localizedDescription
                message = "Verification did not finish."
            }
            scanning = false
            task = nil
        }
    }

    func submit(_ reviewed: [ReviewRow]) {
        guard let journal, !submitting, !scanning, !needsSave, !reviewed.isEmpty,
              Set(reviewed.map(\.id)) == selected else { return }
        submitting = true
        Task {
            defer { submitting = false }
            do {
                let staged = try journal.stage(reviewed.map(\.file))
                do {
                    try await library.moveToRecentlyDeleted(reviewed)
                } catch {
                    try FileManager.default.removeItem(at: staged)
                    throw error
                }
                completed.formUnion(reviewed.map(\.id))
                rows.removeAll { completed.contains($0.id) }
                selected = []
                retryReceipt = (staged, Date())
                needsSave = true
                saveRemoval()
            } catch {
                // Invalidate these matches even for interruptions with an uncertain outcome.
                rows = []; selected = []
                message = "Scan again to see the current library."
                errorText = error.localizedDescription
            }
        }
    }

    func saveRemoval() {
        guard needsSave, let journal else { return }
        do {
            if let (file, date) = retryReceipt {
                try journal.confirm(file, at: date)
                retryReceipt = nil
            }
            let history = try journal.reconcile(manifestData, usbSnapshot: usbSnapshot)
            completed = history.completed
            pendingRequests = history.pending
            needsSave = false
            message = "Photos confirmed removal. Choose Sync manifest with iPhone on Windows to update your PC session."
        } catch {
            errorText = "Photos confirmed removal. Keep Archive Review open and tap Retry saving removal record. \(error.localizedDescription)"
        }
    }
}
