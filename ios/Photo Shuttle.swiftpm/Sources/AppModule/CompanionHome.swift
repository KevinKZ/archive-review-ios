import Foundation
import Photos
import SwiftUI
import UIKit

// Display only. This snapshot never triggers an import or a Photos change.
struct BackupProgress: Decodable {
    let version: Int
    let id: UUID
    let phase, message: String
    let fraction: Double
    let total, verified: Int

    static func read() -> BackupProgress? {
        let url = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Backup Progress.json")
        guard let values = try? url.resourceValues(forKeys: [.contentModificationDateKey, .fileSizeKey]),
              let modified = values.contentModificationDate, (values.fileSize ?? 0) < 16384,
              let data = try? Data(contentsOf: url),
              let snapshot = try? JSONDecoder().decode(Self.self, from: data),
              snapshot.version == 1, snapshot.total > 0, (0...snapshot.total).contains(snapshot.verified),
              (0...1).contains(snapshot.fraction) else { return nil }
        let age = -modified.timeIntervalSinceNow
        guard age >= -2, age < (snapshot.active ? 8 : 60) else { return nil }
        return snapshot
    }
    var active: Bool { phase == "review" || phase == "transfer" }
    var title: String {
        switch phase {
        case "review": return "Ready to extract"
        case "transfer": return "Extracting to PC"
        case "done": return "Backup complete"
        case "reviewResults": return "Check backup results"
        default: return "Backup stopped"
        }
    }
}

@MainActor
struct CompanionHome: View {
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.openURL) private var openURL
    @StateObject private var commands = PhotosCommandReceiver()
    @StateObject private var monitor = RestoreMonitor()
    @StateObject private var history = ReviewModel()
    @AppStorage("allowCloudDownloads") private var network = true
    @AppStorage("automaticUSBRestores") private var autoRestore = true
    @AppStorage("preserveHiddenOnRestore") private var preserveHidden = true
    @State private var settings = false
    @State private var legacyCapture = false
    @State private var recovery = false
    @State private var progress: BackupProgress?
    @State private var permission = PHPhotoLibrary.authorizationStatus(for: .readWrite)
    @State private var lastRun: UUID?

    private var allowed: Bool { permission == .authorized || permission == .limited }
    private var access: String {
        if permission == .limited { return "Limited" }
        return allowed ? "Full" : "Required"
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 24) {
                    hero
                    VStack(spacing: 14) {
                        row("desktopcomputer", "Windows PC", progress?.active == true ? "Connected" : "Waiting for Windows")
                        Divider()
                        row("photo.on.rectangle", "Photos access", access)
                        if let progress {
                            Divider()
                            row("square.stack", "Selected videos", String(progress.total))
                            if progress.phase != "review" {
                                Divider()
                                row("checkmark.circle", "Originals checked", "\(progress.verified) of \(progress.total)")
                            }
                        }
                    }
                    .padding().background(Color(uiColor: .secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 18))
                    if permission == .notDetermined {
                        Button("Allow Photos access") {
                            Task { permission = await PHPhotoLibrary.requestAuthorization(for: .readWrite) }
                        }.buttonStyle(.borderedProminent)
                    } else if !allowed || permission == .limited {
                        Button("Photos access settings") {
                            if let url = URL(string: UIApplication.openSettingsURLString) { openURL(url) }
                        }
                    }
                    if let failure = monitor.failure {
                        Text(failure).foregroundStyle(.orange).font(.footnote)
                        Button("Retry") { monitor.attempt += 1 }
                    }
                    if !commands.videos.isEmpty {
                        Button("View Windows selection") { commands.showing = true }
                    }
                    if commands.status != "Waiting for a Windows command." {
                        Text(commands.status).font(.footnote).multilineTextAlignment(.center)
                    }
                    if progress?.active == true {
                        Label("Keep USB connected. Local backups work with Photo Shuttle closed.", systemImage: "cable.connector")
                            .font(.footnote).foregroundStyle(.secondary)
                    } else if !monitor.message.isEmpty {
                        Text(monitor.message).font(.footnote).foregroundStyle(.secondary)
                    }
                }.padding().frame(maxWidth: 560).frame(maxWidth: .infinity)
            }
            .background(Color(uiColor: .systemGroupedBackground))
            .navigationTitle("Photo Shuttle")
            .toolbar {
                ToolbarItem(placement: .navigationBarTrailing) {
                    Button { settings = true } label: { Image(systemName: "gearshape") }
                        .accessibilityLabel("Settings")
                }
            }
        }
        .tint(.green)
        .sheet(isPresented: $settings) { preferences }
        .fullScreenCover(isPresented: $commands.showing) {
            CommandVideoView(receiver: commands, network: network)
        }
        .onAppear { history.network = network; history.enableSync() }
        .onChange(of: network) { history.network = $0 }
        .task(id: scenePhase) {
            guard scenePhase == .active else { return }
            permission = PHPhotoLibrary.authorizationStatus(for: .readWrite)
            await commands.listen()
        }
        .task(id: scenePhase) {
            guard scenePhase == .active else { return }
            while !Task.isCancelled {
                progress = BackupProgress.read()
                if let current = progress, current.active, lastRun != current.id {
                    lastRun = current.id
                    commands.status = "Waiting for a Windows command."
                }
                try? await Task.sleep(nanoseconds: 800_000_000)
            }
        }
        .task(id: "\(scenePhase)-\(allowed)-\(autoRestore)-\(preserveHidden)-\(network)-\(legacyCapture)-\(monitor.attempt)") {
            guard scenePhase == .active, allowed else { return }
            await monitor.run(preserveHidden: preserveHidden, imports: autoRestore, network: network, legacyCapture: legacyCapture)
        }
    }

    private var hero: some View {
        VStack(spacing: 14) {
            ZStack {
                Circle().fill(Color.green.opacity(0.08))
                if let progress, progress.phase == "transfer" {
                    Circle().stroke(Color.secondary.opacity(0.15), lineWidth: 9)
                    Circle().trim(from: 0, to: progress.fraction)
                        .stroke(.green, style: StrokeStyle(lineWidth: 9, lineCap: .round))
                        .rotationEffect(.degrees(-90))
                    Text(progress.fraction, format: .percent.precision(.fractionLength(0)))
                        .font(.largeTitle.bold()).monospacedDigit()
                } else {
                    Image(systemName: progress?.phase == "done" ? "checkmark.circle" : "desktopcomputer")
                        .font(.system(size: 60, weight: .light)).foregroundStyle(.green)
                }
            }.frame(width: 148, height: 148).accessibilityHidden(true)
            Text(progress?.title ?? (allowed ? "Ready for Windows" : "Local backup uses USB")).font(.title2.bold())
            Text(progress?.message ?? (allowed ? "Choose videos in Windows. Open this app for iCloud, restore or removal requests." : "Windows can copy local videos directly. Allow Photos access for additional commands."))
                .foregroundStyle(.secondary).multilineTextAlignment(.center)
        }.padding(.vertical, 12)
    }

    private func row(_ icon: String, _ title: String, _ value: String) -> some View {
        HStack { Label(title, systemImage: icon); Spacer(); Text(value).foregroundStyle(.secondary) }
    }

    private var preferences: some View {
        NavigationStack {
            Form {
                Section {
                    Toggle("Allow downloads from iCloud on this device", isOn: $network).accessibilityIdentifier("cloudDownloads")
                } header: { Text("iCloud") } footer: {
                    Text("Download missing resources when Windows requests them. This may use cellular data.")
                }
                Section {
                    Toggle("Import USB restores into Photos", isOn: $autoRestore).accessibilityIdentifier("enableUSBRestores")
                    Toggle("Return originally hidden videos to Hidden", isOn: $preserveHidden).accessibilityIdentifier("preserveHiddenOnRestore")
                    if let failure = monitor.failure {
                        Text(failure)
                        Button("Retry") { monitor.attempt += 1 }
                    }
                    Text(monitor.message).font(.footnote)
                } header: { Text("Restore from PC") } footer: {
                    Text("Start a restore explicitly in Windows. Backing up never requests an import.")
                }
                Section("Recovery tools") {
                    Toggle("Prepare edits for older Windows apps", isOn: $legacyCapture)
                        .accessibilityIdentifier("legacyCapture")
                    Text("Only for older clients. This processes pending edit requests and may use storage. Turns off when the app quits.")
                        .font(.footnote).foregroundStyle(.secondary)
                    Button("Review an older backup") { recovery = true }
                    NavigationLink("Manage staged exports") { PhotosExportView(network: network) }
                }
                if let id = Bundle.main.bundleIdentifier {
                    Section("Bundle ID") { Text(id).font(.footnote).textSelection(.enabled) }
                }
            }
            .navigationTitle("Settings")
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { settings = false } } }
            .sheet(isPresented: $recovery) { ReviewView(model: history) }
        }.tint(.green)
    }
}
