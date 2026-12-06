import Foundation

public struct MovieResource: Codable {
    public var type: Int
    public var filename: String
    public var uti: String
    public var digest: String
    public var bytes: Int64
    public var slot: Int?
    public var fileSlot: Int { slot ?? type }
    public init(type: Int, filename: String, uti: String, digest: String, bytes: Int64) {
        self.type = type
        self.filename = filename
        self.uti = uti
        self.digest = digest
        self.bytes = bytes
    }
}

public struct EditedMovie: Codable {
    public var version = 1
    public var asset: UUID
    public var originalSeconds: Double
    public var currentSeconds: Double
    public var resources: [MovieResource]
    public init(asset: UUID, originalSeconds: Double, currentSeconds: Double, resources: [MovieResource]) {
        self.asset = asset
        self.originalSeconds = originalSeconds
        self.currentSeconds = currentSeconds
        self.resources = resources
    }
    public func valid() -> Bool {
        let types = resources.map(\.type)
        let slots = resources.map(\.fileSlot)
        return version == 1 && types.filter { $0 == 2 }.count == 1 && types.contains(7)
            && Set(slots).count == slots.count && resources.count <= 64
            && originalSeconds.isFinite && originalSeconds > 0 && currentSeconds.isFinite && currentSeconds > 0
            && resources.allSatisfy { r in
                r.bytes > 0 && (1...255).contains(r.type) && (1...2048).contains(r.fileSlot)
                    && !r.filename.isEmpty && !r.uti.isEmpty && r.digest.utf8.count == 64
                    && r.digest.utf8.allSatisfy { (48...57).contains($0) || (97...102).contains($0) }
            }
    }
}
