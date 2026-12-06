import Foundation

public func confirmsVideoExport(_ receipt: [String: String]?, job: UUID, digest: String) -> Bool {
    guard let receipt, let id = receipt["job"], UUID(uuidString: id) == job,
          digest.utf8.count == 64, digest.utf8.allSatisfy({ (48...57).contains($0) || (97...102).contains($0) })
    else { return false }
    return receipt["digest"] == digest
}
