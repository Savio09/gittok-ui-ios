import Foundation

/// Identity and provenance only. Reopening always obtains the media from the current backend.
public struct RuntimeRecording: Codable, Equatable, Sendable, Identifiable {
    public let id: String
    public let repoId: Int64
    public let slug: String
    public let commit: String
    public let scenario: String
    public let capturedAt: String
    public let durationMs: Int
    public let mediaBytes: Int
    public let mediaSha256: String

    public enum Scenario: String, Sendable {
        case tileMove = "2048-arrow-v1"
        case todoPersistence = "todo-persistence-v1"
    }

    public var observedScenario: Scenario? { Scenario(rawValue: scenario) }

    var valid: Bool {
        func isHex(_ text: String, count: Int) -> Bool {
            text.utf8.count == count && text.utf8.allSatisfy { (48...57).contains($0) || (97...102).contains($0) }
        }
        return repoId > 0 && (try? RepoAddress(slug)) != nil && observedScenario != nil
            && isHex(id, count: 64) && isHex(commit, count: 40) && isHex(mediaSha256, count: 64)
            && (1...60_000).contains(durationMs) && (1...5*1024*1024).contains(mediaBytes)
    }
}
