import AVKit
import Combine
import Photos
import SwiftUI

@MainActor
struct VideoPreview: View {
    let assetID: String
    let filename: String
    let allowDownloads: Bool
    @State private var request: PHImageRequestID?
    @State private var generation = UUID()
    @State private var player: AVPlayer?
    @State private var message: String?
    @State private var needsDownload = false

    var body: some View {
        Group {
            if let message {
                VStack(spacing: 16) {
                    Text(message).multilineTextAlignment(.center)
                    Button(needsDownload ? "Allow download for this preview" : "Try again") {
                        load(network: allowDownloads || needsDownload)
                    }
                }.padding()
            } else if let player, let item = player.currentItem {
                VideoPlayer(player: player)
                    .onReceive(item.publisher(for: \.status).receive(on: DispatchQueue.main)) { status in
                        if status == .failed { message = item.error?.localizedDescription ?? "Playback failed." }
                    }
                    .onReceive(NotificationCenter.default.publisher(for: .AVPlayerItemFailedToPlayToEndTime, object: item)) { note in
                        let error = note.userInfo?[AVPlayerItemFailedToPlayToEndTimeErrorKey] as? Error
                        message = error?.localizedDescription ?? "Playback stopped before the end."
                    }
            } else {
                ProgressView("Preparing video…")
            }
        }
        .navigationTitle(filename)
        .navigationBarTitleDisplayMode(.inline)
        .onAppear { load(network: allowDownloads) }
        .onDisappear { stop() }
    }

    private func stop() {
        generation = UUID()
        if let request { PHImageManager.default().cancelImageRequest(request) }
        request = nil
        player?.pause()
        player = nil
    }

    private func load(network: Bool) {
        stop()
        message = nil
        needsDownload = false
        let token = generation
        guard let asset = PHAsset.fetchAssets(withLocalIdentifiers: [assetID], options: libraryFetchOptions()).firstObject else {
            message = "Photos can no longer access this video. Return to the library and verify again."
            return
        }
        let options = PHVideoRequestOptions()
        options.version = .current
        options.isNetworkAccessAllowed = network
        request = PHImageManager.default().requestPlayerItem(forVideo: asset, options: options) { item, info in
            DispatchQueue.main.async {
                guard generation == token else { return }
                request = nil
                if let item {
                    let ready = AVPlayer(playerItem: item)
                    player = ready
                    ready.play()
                } else {
                    let failure = (info?[PHImageErrorKey] as? Error).map(PhotosFailure.init)
                    needsDownload = !network && ((info?[PHImageResultIsInCloudKey] as? Bool) == true || failure?.needsNetwork == true)
                    message = needsDownload ? "Photos needs to download this preview from iCloud."
                        : failure?.description ?? "Photos could not prepare this video for playback."
                }
            }
        }
    }
}
