import Foundation

/// A route's source-reading lifecycle, independent of sheets and paid/playback eligibility.
public struct SourceReadingContext: Equatable, Sendable {
    public let readingIdentity: UUID
    public let generation: UUID
    public let foregroundReturn: UInt64
    public let selected: Bool
    public let foreground: Bool
    public init(generation: UUID, foregroundReturn: UInt64, selected: Bool, foreground: Bool, readingIdentity: UUID? = nil) {
        self.readingIdentity = readingIdentity ?? generation
        self.generation = generation; self.foregroundReturn = foregroundReturn
        self.selected = selected; self.foreground = foreground
    }
}

public enum SourceCheckState: Equatable, Sendable {
    case retained, checking, succeeded, unverified, unavailable
    public func message(showingWalkthrough: Bool) -> String? {
        let retained = showingWalkthrough ? "Showing the previously accepted walkthrough." : "Showing a previously loaded source preview."
        switch self {
        case .retained: return retained + " A current repository check hasn’t completed."
        case .checking: return "Checking this repository… " + retained
        case .succeeded: return "Repository checked."
        case .unverified: return "Couldn’t check this repository. " + retained
        case .unavailable: return "This repository preview is unavailable at this address."
        }
    }
}

struct SourceReturnDemand {
    private(set) var context: SourceReadingContext?
    private var entered = false
    private var left = false
    private var consumedReturn: UInt64?
    mutating func update(_ next: SourceReadingContext, eligible: Bool) -> Bool? {
        context = next
        if !next.selected { left = true }
        guard eligible, next.selected, next.foreground else { return nil }
        defer { entered = true; left = false; consumedReturn = next.foregroundReturn }
        if !entered { return false }
        return left || consumedReturn != next.foregroundReturn ? true : nil
    }
}

/// Cancellation can arrive off MainActor before a queued source request is dispatched.
final class SourceRequestCancellation: @unchecked Sendable {
    private let lock = NSLock()
    private var cancelled = false
    private var worker: Task<Void, Never>?
    var isCancelled: Bool { lock.withLock { cancelled } }
    func install(_ worker: Task<Void, Never>) {
        let cancelled = lock.withLock { self.worker = worker; return self.cancelled }
        if cancelled { worker.cancel() }
    }
    func retire() { lock.withLock { worker = nil } }
    func cancel() {
        let worker = lock.withLock { cancelled = true; return self.worker }
        worker?.cancel() // Never cancel a task while holding the lock.
    }
}

/// Captured with a rendered evidence action; generation is route-local, fingerprint is already cached.
public struct SourceEvidenceAdmission: Equatable, Sendable {
    let generation: UUID
    let fingerprint: String
}
