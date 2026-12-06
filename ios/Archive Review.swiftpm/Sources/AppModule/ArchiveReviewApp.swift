import ArchiveCore
import Photos
import SwiftUI
import UIKit
import UniformTypeIdentifiers

@main
@MainActor
struct ArchiveReviewApp: App {
    var body: some Scene { WindowGroup { ReviewView() } }
}

@MainActor
private struct ReviewView: View {
    @StateObject private var model = ReviewModel()
    @StateObject private var restores = RestoreMonitor()
    @AppStorage("automaticUSBRestores") private var autoRestore = false
    @AppStorage("preserveHiddenOnRestore") private var preserveHidden = true
    @Environment(\.scenePhase) private var scenePhase
    @State private var importing = false
    @State private var confirming = false
    @State private var alternateRow: ReviewRow?
    @State private var alternateName = ""
    @Environment(\.openURL) private var openURL

    private var limited: Bool { PHPhotoLibrary.authorizationStatus(for: .readWrite) == .limited }

    var body: some View {
        NavigationStack {
            List {
                Section {
                    Button { importing = true } label: { Label("Open PC manifest", systemImage: "doc.badge.plus") }
                    Button { openUSBManifest() } label: { Label("Open latest USB manifest", systemImage: "externaldrive") }
                    Toggle("Allow downloads from iCloud on this device", isOn: $model.network)
                } header: {
                    Text("PC export")
                } footer: {
                    VStack(alignment: .leading, spacing: 4) {
                        Text("On Windows, choose Send manifest to iPhone. Keep the verified batch on your PC.")
                        if let id = Bundle.main.bundleIdentifier {
                            Text("Bundle ID: " + id).textSelection(.enabled)
                        }
                    }
                }
                .disabled(model.scanning || model.submitting)

                Section {
                    Toggle("Import USB restores into Photos", isOn: $autoRestore)
                        .accessibilityIdentifier("enableUSBRestores")
                    Toggle("Return originally hidden videos to Hidden", isOn: $preserveHidden)
                        .accessibilityIdentifier("preserveHiddenOnRestore")
                    if autoRestore {
                        Text(restores.message).font(.footnote)
                        if let failure = restores.failure {
                            Text(failure).font(.footnote)
                            Button("Retry failed imports") { restores.attempt += 1 }
                        }
                    }
                } header: { Text("Restore from PC") }

                if model.hasBatch || model.scanning {
                    Section {
                        if model.scanning {
                            HStack { ProgressView(); Text(model.message).padding(.leading, 4) }
                            Button("Stop verification") { model.cancelScan() }
                        } else {
                            Text(model.message).accessibilityLabel("Status. \(model.message)")
                            Button("Verify again") { model.scan() }.disabled(model.submitting)
                        }
                        if limited {
                            Text("Limited Photos access. Results cover only the videos available to this app.")
                            Button("Photos access settings") { openSettings() }
                        } else if PHPhotoLibrary.authorizationStatus(for: .readWrite) == .denied {
                            Button("Open Settings to allow Photos access") { openSettings() }
                        }
                    } header: { Text(model.batchLabel) }
                }
                if !model.rows.isEmpty {
                    Section {
                        if !model.available.isEmpty {
                            Button(model.selected.count == model.available.count ? "Clear selection" : "Select all matches") {
                                model.selected = model.selected.count == model.available.count ? [] : Set(model.available.map(\.id))
                            }
                        }
                        ForEach(model.rows) { row in
                            let moved = model.completed.contains(row.id)
                            if row.video != nil && !moved {
                                Button {
                                    if !model.selected.insert(row.id).inserted { model.selected.remove(row.id) }
                                } label: {
                                    HStack {
                                        FileRow(row: row, moved: false)
                                        Spacer()
                                        Image(systemName: model.selected.contains(row.id) ? "checkmark.circle.fill" : "circle")
                                            .foregroundStyle(model.selected.contains(row.id) ? Color.accentColor : .secondary)
                                    }
                                }
                                .buttonStyle(.plain)
                                .accessibilityAddTraits(model.selected.contains(row.id) ? .isSelected : [])
                            } else {
                                FileRow(row: row, moved: moved)
                                if !moved, row.file.issue == nil, row.issue != nil {
                                    if !model.alternateName(for: row).isEmpty {
                                        Text("Also searched: \(model.alternateName(for: row))").font(.caption)
                                    }
                                    Button("Try another Photos filename") {
                                        alternateName = model.alternateName(for: row)
                                        alternateRow = row
                                    }
                                }
                            }
                        }
                    } header: { Text("Exported videos") }
                    .disabled(model.submitting)
                }
            }
            .navigationTitle("Archive Review")
            .safeAreaInset(edge: .bottom) {
                if !model.available.isEmpty || model.submitting {
                    Button {
                        confirming = true
                    } label: {
                        Text(model.submitting ? "Waiting for Photos…" : "Review selection (\(model.selected.count))")
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.borderedProminent)
                    .disabled(model.selected.isEmpty || model.submitting)
                    .padding().background(.regularMaterial)
                }
            }
            .fileImporter(isPresented: $importing, allowedContentTypes: [.json]) { result in
                switch result {
                case .success(let url): model.load(url)
                case .failure(let error):
                    if (error as NSError).code != NSUserCancelledError { model.errorText = error.localizedDescription }
                }
            }
            .sheet(isPresented: $confirming) {
                ConfirmationView(rows: model.selection, allowDownloads: model.network) { rows in
                    confirming = false
                    model.submit(rows)
                }
            }
            .sheet(item: $alternateRow) { row in
                NavigationStack {
                    Form {
                        Section {
                            TextField("Filename including extension", text: $alternateName)
                                .textInputAutocapitalization(.never).autocorrectionDisabled()
                        } header: { Text("Photos filename for \(row.file.filename)") } footer: {
                            Text("Use the filename shown in the video’s Info panel in Photos. Verification checks both names and compares the original bytes to your export.")
                        }
                        Button("Verify batch") {
                            alternateRow = nil
                            model.verifyAlternate(alternateName, for: row)
                        }
                    }.navigationTitle("Photos filename").navigationBarTitleDisplayMode(.inline)
                        .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Cancel") { alternateRow = nil } } }
                }
            }
            .alert("Archive Review", isPresented: Binding(
                get: { model.errorText != nil }, set: { if !$0 { model.errorText = nil } }
            )) { Button("OK", role: .cancel) {} } message: { Text(model.errorText ?? "") }
        }
        .tint(.green)
        .task(id: "\(autoRestore)-\(preserveHidden)-\(scenePhase == .active)-\(restores.attempt)") {
            if autoRestore && scenePhase == .active { await restores.run(preserveHidden: preserveHidden) }
        }
    }

    private func openSettings() {
        if let url = URL(string: UIApplication.openSettingsURLString) { openURL(url) }
    }

    private func openUSBManifest() {
        let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        do {
            let files = try FileManager.default.contentsOfDirectory(at: docs, includingPropertiesForKeys: [.contentModificationDateKey, .isRegularFileKey])
            let candidates = try files.compactMap { url -> (URL, Date)? in
                let name = url.lastPathComponent
                guard name == "manifest.json" || (name.hasPrefix("ArchiveReview-") && url.pathExtension == "json") else { return nil }
                let values = try url.resourceValues(forKeys: [.contentModificationDateKey, .isRegularFileKey])
                guard values.isRegularFile == true else { return nil }
                return (url, values.contentModificationDate ?? .distantPast)
            }
            if let latest = candidates.max(by: { ($0.1, $0.0.lastPathComponent) < ($1.1, $1.0.lastPathComponent) }) {
                model.load(latest.0)
            } else {
                model.errorText = "No USB manifest yet. Send a batch manifest from the Windows app."
            }
        } catch { model.errorText = error.localizedDescription }
    }
}

private struct FileRow: View {
    let row: ReviewRow
    let moved: Bool
    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(row.file.filename).font(.headline)
            Text(row.file.id).font(.caption).foregroundStyle(.secondary)
            if let filename = row.matchedFilename {
                Text("Photos filename: \(filename)").font(.caption)
            }
            if moved {
                Label("Removed by Photos", systemImage: "trash").font(.subheadline)
            } else if let issue = row.issue {
                Text(issue).font(.subheadline).foregroundStyle(.secondary)
            } else if let video = row.video, let fingerprint = row.file.fingerprint {
                let size = ByteCountFormatter.string(fromByteCount: fingerprint.bytes, countStyle: .file)
                let seconds = Int(max(0, video.duration.rounded()))
                Text("\(size) · \(seconds / 60)m \(seconds % 60)s · SHA-256 matched").font(.subheadline)
                if let date = video.captured {
                    Text(date.formatted(date: .abbreviated, time: .shortened)).font(.caption).foregroundStyle(.secondary)
                }
            }
            if !moved, let detail = row.detail, !detail.isEmpty {
                let note = Text(detail).font(.caption).foregroundStyle(.secondary)
                if row.issue != nil { note.textSelection(.enabled) } else { note }
            }
        }.padding(.vertical, 3)
    }
}

private struct ConfirmationView: View {
    let rows: [ReviewRow]
    let allowDownloads: Bool
    let onConfirm: ([ReviewRow]) -> Void
    @Environment(\.dismiss) private var dismiss
    var body: some View {
        NavigationStack {
            List {
                Section {
                    ForEach(rows) { row in
                        if let video = row.video {
                            NavigationLink {
                                VideoPreview(assetID: video.id, filename: row.file.filename, allowDownloads: allowDownloads)
                            } label: {
                                HStack(spacing: 12) {
                                    VideoThumbnail(assetID: video.id)
                                        .overlay { Image(systemName: "play.circle.fill").font(.title).foregroundStyle(.white).shadow(radius: 2) }
                                    FileRow(row: row, moved: false)
                                }
                            }.accessibilityHint("Play video")
                        }
                    }
                } header: { Text("\(rows.count) selected") } footer: {
                    Text("The match verifies the original video. Edits and album membership may exist only in Photos. Removal syncs to your other devices and Shared Library participants. Recently Deleted normally keeps videos for 30 days. If you’re over your iCloud storage limit, Apple says deletion can be immediate.")
                }
                Button(role: .destructive) { onConfirm(rows) } label: {
                    Label("Move \(rows.count) to Recently Deleted", systemImage: "trash")
                }.disabled(rows.isEmpty)
            }
            .navigationTitle("Review selection")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } } }
        }
    }
}

private struct VideoThumbnail: View {
    let assetID: String
    @State private var thumbnail: UIImage?
    @State private var request: PHImageRequestID?
    @Environment(\.displayScale) private var scale

    var body: some View {
        ZStack {
            Rectangle().fill(Color.secondary.opacity(0.12))
            if let thumbnail { Image(uiImage: thumbnail).resizable().scaledToFill() }
            else { Image(systemName: "video").foregroundStyle(.secondary) }
        }
        .frame(width: 64, height: 64)
        .clipShape(RoundedRectangle(cornerRadius: 8))
        .accessibilityHidden(true)
        .onAppear {
            let options = libraryFetchOptions()
            guard let asset = PHAsset.fetchAssets(withLocalIdentifiers: [assetID], options: options).firstObject else { return }
            let pixels = 64 * scale
            let imageOptions = PHImageRequestOptions()
            imageOptions.isNetworkAccessAllowed = false
            request = PHImageManager.default().requestImage(for: asset, targetSize: CGSize(width: pixels, height: pixels),
                    contentMode: .aspectFill, options: imageOptions) { image, _ in
                if let image { DispatchQueue.main.async { thumbnail = image } }
            }
        }
        .onDisappear {
            if let request { PHImageManager.default().cancelImageRequest(request) }
            request = nil
        }
    }
}
