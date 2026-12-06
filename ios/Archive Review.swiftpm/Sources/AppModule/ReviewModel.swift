import ArchiveCore
import Foundation
import Photos
import SwiftUI

private func readManifest(_ url: URL) async throws -> ExportBatch {
    let scoped = url.startAccessingSecurityScopedResource()
    defer { if scoped { url.stopAccessingSecurityScopedResource() } }
    var coordinationError: NSError?
    var result: Result<ExportBatch, Error>?
    NSFileCoordinator(filePresenter: nil).coordinate(readingItemAt: url, options: [], error: &coordinationError) { readable in
        result = Result { try ExportReader.read(Data(contentsOf: readable)) }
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
    @Published var network = false
    @Published var scanning = false
    @Published var submitting = false
    @Published var message = ""
    @Published var errorText: String?
    private let library = DeviceLibrary()
    private var files: [ExportedVideo] = []
    private var alternateNames: [String: String] = [:]
    private var task: Task<Void, Never>?
    private var generation = UUID()

    var hasBatch: Bool { !files.isEmpty }
    var available: [ReviewRow] { rows.filter { $0.video != nil && !completed.contains($0.id) } }
    var selection: [ReviewRow] { available.filter { selected.contains($0.id) } }

    func load(_ url: URL) {
        guard !submitting else { return }
        cancelScan()
        files = []; rows = []; selected = []; completed = []
        alternateNames = [:]
        batchLabel = url.lastPathComponent
        message = "Opening the manifest…"
        scanning = true
        let token = generation
        task = Task {
            do {
                let imported = try await readManifest(url)
                guard generation == token else { return }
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

    func scan() {
        guard hasBatch, !submitting else { return }
        cancelScan()
        let token = generation
        let inputs = files
        let allowNetwork = network
        let names = alternateNames
        scanning = true
        rows = []; selected = []
        message = "Opening Photos…"
        task = Task {
            do {
                let review = try await library.scan(inputs, network: allowNetwork, alternateNames: names) { text in
                    if self.generation == token { self.message = text }
                }
                guard generation == token else { return }
                rows = review
                message = "\(available.count) of \(inputs.count) exported videos available to select."
            } catch {
                guard generation == token else { return }
                errorText = error.localizedDescription
                message = "Verification did not finish."
            }
            scanning = false
            task = nil
        }
    }

    func alternateName(for row: ReviewRow) -> String { alternateNames[row.id] ?? "" }

    func verifyAlternate(_ filename: String, for row: ReviewRow) {
        let name = filename.trimmingCharacters(in: .whitespacesAndNewlines)
        alternateNames[row.id] = name.isEmpty ? nil : name
        scan()
    }

    func submit(_ reviewed: [ReviewRow]) {
        guard !submitting, !scanning, !reviewed.isEmpty,
              Set(reviewed.map(\.id)) == selected else { return }
        submitting = true
        Task {
            defer { submitting = false }
            do {
                try await library.moveToRecentlyDeleted(reviewed)
                completed.formUnion(reviewed.map(\.id))
                selected = []
                message = "Photos removed \(reviewed.count) selected videos. Open Recently Deleted in Photos to check recovery."
            } catch {
                // Invalidate these matches even for interruptions with an uncertain outcome.
                rows = []; selected = []
                message = "Scan again to see the current library."
                errorText = error.localizedDescription
            }
        }
    }
}
