import AVFoundation
import Combine
import GitTokCore
import SwiftUI

struct RuntimeRecordingCard: View {
    let recording: RuntimeRecording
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
                    Text("A move to the right").font(Folio.serif(24)).foregroundStyle(Folio.ink)
                    Text("2048 · \(Double(recording.durationMs) / 1000, format: .number.precision(.fractionLength(1))) seconds")
                        .font(.subheadline).foregroundStyle(Folio.secondary)
                }
                Spacer(minLength: 0)
            }
            .padding(16).frame(maxWidth: .infinity, alignment: .leading)
            .background(Folio.surface, in: RoundedRectangle(cornerRadius: 10))
            .overlay(RoundedRectangle(cornerRadius: 10).stroke(Folio.rule))
        }
        .buttonStyle(.plain).accessibilityHint("Play the recorded move")
        .accessibilityIdentifier("recording.open")
        .sheet(isPresented: $opened) { RecordingPlayer(recording: recording, load: load) }
    }
}

private struct RecordingPlayer: View {
    let recording: RuntimeRecording
    let load: @MainActor () async throws -> Data
    @State private var file: URL?
    @State private var player: AVPlayer?
    @State private var ended = false
    @State private var paused = false
    @State private var failure: String?
    private let unavailable = "The recording is unavailable. Close it and open it again to retry."

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            FolioSheetHeading(eyebrow: "SANDBOX RECORDING", title: "A move to the right")
            Group {
                if let failure {
                    Text(failure)
                        .font(.body).foregroundStyle(Folio.paper).padding()
                } else if let player {
                    RecordingSurface(player: player).accessibilityLabel("2048 game recording")
                } else {
                    ProgressView("Loading recording…").tint(Folio.paper).foregroundStyle(Folio.paper)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(Folio.ink, in: RoundedRectangle(cornerRadius: 10))
            .clipShape(RoundedRectangle(cornerRadius: 10))
            Text("Watch the tiles slide right and a new tile appear.")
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
