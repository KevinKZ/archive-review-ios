import Foundation

public struct PhotosCommand: Codable {
    public enum Action: String, Codable { case show, remove }
    public let version: Int
    public let id: UUID
    public let session: UUID
    public let tick: Int
    public let action: Action
    public let assets: [UUID]

    public func accepts(job: UUID, foreground: UUID, currentTick: Int) -> Bool {
        version == 1 && id == job && session == foreground && tick >= 0 &&
        tick <= currentTick && currentTick - tick <= 8 && !assets.isEmpty &&
        Set(assets).count == assets.count
    }
}
