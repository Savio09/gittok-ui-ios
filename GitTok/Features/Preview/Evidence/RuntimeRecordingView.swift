import AVFoundation
import Combine
import GitTokCore
import SwiftUI

extension RuntimeRecording.Scenario {
    var purpose: String {
        switch self {
        case .tileMove: "Slide numbered tiles across the board. Matching tiles combine, and the goal is to make a 2048 tile."
        case .todoPersistence: "Keep a task list that remembers which items you’ve completed when you reload the page."
        }
    }

    var title: String {
        switch self {
        case .tileMove: "A move to the right"
        case .todoPersistence: "Complete a task and reload"
        }
    }

    var caption: String {
        switch self {
        case .tileMove: "Watch the tiles slide right and a new tile appear."
        case .todoPersistence: "A task is added, checked off, and still complete after the page reloads."
        }
    }
}

struct RuntimeRecordingCard: View {
    let recording: RuntimeRecording
    let scenario: RuntimeRecording.Scenario
    let canOpen: () -> Bool
    let load: @MainActor () async throws -> Data
    @State private var opened = false

    var body: some View {
        Button {
            if canOpen() { opened = true }
        } label: {
            HStack(spacing: 16) {
                Image(systemName: "play.fill").font(.title3)
                    .foregroundStyle(Folio.paper).frame(width: 46, height: 46)
                    .background(Folio.ink, in: Circle())
                VStack(alignment: .leading, spacing: 5) {
                    Text("Sandbox recording").font(.caption.weight(.semibold)).foregroundStyle(Folio.accentText)
                    Text(scenario.title).font(Folio.serif(24)).foregroundStyle(Folio.ink)
                    Text("\(recording.slug.split(separator: "/").last ?? "") · \(Double(recording.durationMs) / 1000, format: .number.precision(.fractionLength(1))) seconds")
                        .font(.subheadline).foregroundStyle(Folio.secondary)
                }
                Spacer(minLength: 0)
            }
            .padding(16).frame(maxWidth: .infinity, alignment: .leading)
            .background(Folio.surface, in: RoundedRectangle(cornerRadius: 10))
            .overlay(RoundedRectangle(cornerRadius: 10).stroke(Folio.rule))
        }
        .buttonStyle(.plain).accessibilityHint("Play the recorded interaction")
        .accessibilityIdentifier("recording.open")
        .sheet(isPresented: $opened) { RecordingPlayer(recording: recording, scenario: scenario, load: load) }
    }
}

private struct RecordingPlayer: View {
    let recording: RuntimeRecording
    let scenario: RuntimeRecording.Scenario
    let load: @MainActor () async throws -> Data
    @State private var file: URL?
    @State private var player: AVPlayer?
    @State private var ended = false
    @State private var paused = false
    @State private var failure: String?
    private let unavailable = "The recording is unavailable. Close it and open it again to retry."

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            FolioSheetHeading(eyebrow: "SANDBOX RECORDING", title: scenario.title)
            Group {
                if let failure {
                    Text(failure)
                        .font(.body).foregroundStyle(Folio.paper).padding()
                } else if let player {
                    RecordingSurface(player: player).accessibilityLabel(scenario.title)
                } else {
                    ProgressView("Loading recording…").tint(Folio.paper).foregroundStyle(Folio.paper)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(Folio.ink, in: RoundedRectangle(cornerRadius: 10))
            .clipShape(RoundedRectangle(cornerRadius: 10))
            Text(scenario.caption)
                .font(.body).fixedSize(horizontal: false, vertical: true)
            HStack {
                Text(String(recording.commit.prefix(7))).font(.caption.monospaced()).foregroundStyle(Folio.secondary)
                    .accessibilityLabel("Commit " + String(recording.commit.prefix(7))).accessibilityIdentifier("recording.commit")
                Spacer()
                if let player, failure == nil {
                    Button {
                        if ended {
                            player.seek(to: .zero)
                            ended = false
                            paused = false
                            player.play()
                        } else if paused {
                            paused = false
                            player.play()
                        } else {
                            paused = true
                            player.pause()
                        }
                    } label: {
                        Label(ended ? "Replay" : paused ? "Resume" : "Pause",
                              systemImage: ended ? "arrow.counterclockwise" : paused ? "play.fill" : "pause.fill")
                    }.buttonStyle(FolioButtonStyle()).accessibilityIdentifier("recording.control")
                }
            }
        }
        .padding(20).background(Folio.paper).foregroundStyle(Folio.ink)
        .presentationDragIndicator(.visible).presentationDetents([.large])
        .task(id: recording.id) {
            do {
                let bytes = try await load()
                try Task.checkCancellation()
                let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".mp4")
                try bytes.write(to: url, options: [.atomic, .completeFileProtection])
                file = url
                let movie = AVPlayer(url: url)
                player = movie
                movie.play()
            } catch APIError.authenticationRequired {
                if !Task.isCancelled { failure = "Sign in to GitTok to play this recording." }
            } catch { if !Task.isCancelled { failure = unavailable } }
        }
        .onReceive(NotificationCenter.default.publisher(for: .AVPlayerItemDidPlayToEndTime)) { notice in
            if let item = notice.object as? AVPlayerItem, item === player?.currentItem { ended = true }
        }
        .onReceive(player?.currentItem?.publisher(for: \.status).eraseToAnyPublisher() ?? Just(.unknown).eraseToAnyPublisher()) { status in
            if status == .failed { failure = unavailable }
        }
        .onReceive(NotificationCenter.default.publisher(for: .AVPlayerItemFailedToPlayToEndTime)) { notice in
            if let item = notice.object as? AVPlayerItem, item === player?.currentItem { failure = unavailable }
        }
        .onDisappear {
            player?.pause()
            player = nil
            if let file { try? FileManager.default.removeItem(at: file) }
            file = nil
        }
    }
}

private struct RecordingSurface: UIViewRepresentable {
    let player: AVPlayer
    final class Surface: UIView {
        override class var layerClass: AnyClass { AVPlayerLayer.self }
        var video: AVPlayerLayer { layer as! AVPlayerLayer }
    }
    func makeUIView(context: Context) -> Surface {
        let view = Surface()
        view.video.videoGravity = .resizeAspect
        return view
    }
    func updateUIView(_ view: Surface, context: Context) { view.video.player = player }
    static func dismantleUIView(_ view: Surface, coordinator: ()) { view.video.player = nil }
}

/// Generalized sandbox status & commit-pinned container observation card.
/// Shows real stdout/command/exit-code transcripts when observed in an isolated
/// container, or an honest queued / static-only eligibility reason otherwise.
struct SandboxObservationCard: View {
    let sandbox: SandboxStatus

    var body: some View {
        if sandbox.isObservedRunning, let obs = sandbox.observation {
            observedCard(obs)
        } else {
            statusPill
        }
    }

    private func observedCard(_ obs: RuntimeObservation) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 8) {
                Label("Observed running", systemImage: "checkmark.seal.fill")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(Folio.paper)
                    .padding(.horizontal, 10).padding(.vertical, 5)
                    .background(Folio.olive, in: Capsule())
                Spacer(minLength: 4)
                Text("exit \(obs.exitCode) · \(obs.durationMs) ms")
                    .font(.caption2.monospaced())
                    .foregroundStyle(Folio.secondary)
            }
            Text(verbatim: "$ \(obs.command)")
                .font(.system(.caption, design: .monospaced).weight(.semibold))
                .foregroundStyle(Folio.ink)
                .textSelection(.enabled)
            if let stdout = obs.stdout, !stdout.isEmpty {
                ScrollView(.horizontal, showsIndicators: false) {
                    Text(verbatim: stdout)
                        .font(.system(.caption2, design: .monospaced))
                        .foregroundStyle(Folio.paper)
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .padding(12)
                .background(Folio.olive, in: RoundedRectangle(cornerRadius: 8))
            }
            HStack(spacing: 8) {
                Text(obs.isolation)
                    .font(.caption2.monospaced())
                    .foregroundStyle(Folio.secondary)
                    .lineLimit(1)
                Spacer(minLength: 4)
                Text(String(obs.commit.prefix(7)))
                    .font(.caption2.monospaced())
                    .foregroundStyle(Folio.secondary)
            }
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Folio.surface, in: RoundedRectangle(cornerRadius: 12))
        .overlay(RoundedRectangle(cornerRadius: 12).stroke(Folio.rule))
        .accessibilityIdentifier("sandbox.observed")
    }

    private var statusPill: some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: sandbox.isQueued ? "clock.arrow.circlepath" : "shield.lefthalf.filled")
                .font(.subheadline)
                .foregroundStyle(sandbox.isQueued ? Folio.accentText : Folio.secondary)
                .padding(.top, 2)
            VStack(alignment: .leading, spacing: 3) {
                Text(sandbox.isQueued ? "Sandbox observation queued" : "Static only · Not executed")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(Folio.ink)
                Text(sandbox.isQueued
                     ? "Static preview shown now. Isolated container probe (\(sandbox.recipe ?? "sandbox")) will cache results when the worker runs."
                     : sandbox.reason)
                    .font(.caption2)
                    .foregroundStyle(Folio.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Folio.surface, in: RoundedRectangle(cornerRadius: 10))
        .overlay(RoundedRectangle(cornerRadius: 10).stroke(Folio.rule))
        .accessibilityIdentifier("sandbox.status")
    }
}
