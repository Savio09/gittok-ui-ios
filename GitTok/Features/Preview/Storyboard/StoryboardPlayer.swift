import SwiftUI
import GitTokCore

struct StoryboardPlayer: View {
    let beats: [ResolvedStoryBeat]
    var active: Bool
    let evidenceIdentity: String?
    let cursor: PreviewCursor
    let onCursor: (PreviewCursor) -> Void
    let onEvidence: (String?) -> Void
    var tierBadge: String? = nil
    var isEnhancingAI: Bool = false
    var enhanceError: String? = nil
    var onEnhanceAI: (() -> Void)? = nil
    @State private var playback: StoryboardPlayback?

    var body: some View {
        VStack(spacing: 0) {
            if let playback {
                StoryboardContent(
                    playback: playback,
                    active: active,
                    tierBadge: tierBadge,
                    isEnhancingAI: isEnhancingAI,
                    enhanceError: enhanceError,
                    onEnhanceAI: onEnhanceAI,
                    onEvidence: onEvidence
                )
            }
        }
        // Allocate only when mounted, and release the actual driver on withdrawal.
        // https://developer.apple.com/documentation/swiftui/state
        .onAppear { if playback == nil { playback = StoryboardPlayback(beats: beats, cursor: cursor) } }
        // Nil disables restoration, but unchanged live content keeps its player.
        // Only this fallback compares beats; published fingerprints use view identity.
        .onChange(of: evidenceIdentity == nil ? beats : []) { _, current in
            guard evidenceIdentity == nil, playback != nil else { return }
            playback?.stop()
            playback = StoryboardPlayback(beats: current)
        }
        .onDisappear {
            guard let playback else { return }
            onCursor(playback.cursor)
            playback.stop()
            self.playback = nil
        }
    }
}

private struct StoryboardContent: View {
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @ScaledMetric(relativeTo: .caption2) private var headerFontSize: CGFloat = 8
    @ScaledMetric(relativeTo: .caption2) private var provenanceFontSize: CGFloat = 9
    let playback: StoryboardPlayback
    var active: Bool
    var tierBadge: String? = nil
    var isEnhancingAI: Bool = false
    var enhanceError: String? = nil
    var onEnhanceAI: (() -> Void)? = nil
    let onEvidence: (String?) -> Void
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    private var headerBadgeText: String {
        (tierBadge ?? "SOURCE WALKTHROUGH").uppercased()
    }
    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            sceneNavigation
            Group {
                if dynamicTypeSize.isAccessibilitySize {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(playback.beat.sceneTitle).font(.caption.weight(.semibold)).accessibilityIdentifier("preview.title")
                        Text(headerBadgeText).font(.system(size: headerFontSize, weight: .medium)).tracking(1).accessibilityIdentifier("preview.tier-badge")
                    }
                } else {
                    HStack(alignment: .firstTextBaseline) {
                        Text(playback.beat.sceneTitle).font(.caption.weight(.semibold)).accessibilityIdentifier("preview.title")
                        Spacer(minLength: 4)
                        Text(headerBadgeText).font(.system(size: headerFontSize, weight: .medium)).tracking(1).accessibilityIdentifier("preview.tier-badge")
                    }
                }
            }.foregroundStyle(Folio.paper.opacity(0.9))
            StoryboardVisual(visual: playback.beat.visual, revealed: playback.revealed, progress: playback.visualProgress, playing: playback.isPlaying)
            StoryboardCaption(narration: playback.beat.narration, wordRange: playback.wordRange)
            if playback.state == .unavailable {
                Label("No native voice is available. Read the captions and use the arrows.", systemImage: "speaker.slash")
                    .font(.caption2).foregroundStyle(Folio.paper).accessibilityIdentifier("storyboard.unavailable")
            }
            Group {
                if dynamicTypeSize.isAccessibilitySize {
                    VStack(alignment: .leading, spacing: 4) {
                        Button { playback.pause(); onEvidence(playback.beat.evidenceID) } label: {
                            Label("Read supporting source", systemImage: "text.magnifyingglass").font(.caption.weight(.semibold)).frame(minHeight: 44)
                        }.accessibilityIdentifier("preview.sources")
                        Text("Source only · Not executed").font(.system(size: provenanceFontSize)).accessibilityIdentifier("preview.source-mode")
                    }
                } else {
                    HStack {
                        Button { playback.pause(); onEvidence(playback.beat.evidenceID) } label: {
                            Label("Read supporting source", systemImage: "text.magnifyingglass").font(.caption.weight(.semibold)).frame(minHeight: 44)
                        }.accessibilityIdentifier("preview.sources")
                        Spacer(minLength: 4)
                        Text("Source only · Not executed").font(.system(size: provenanceFontSize)).accessibilityIdentifier("preview.source-mode")
                    }
                }
            }.foregroundStyle(Folio.paper.opacity(0.9))
            controls
            #if DEBUG
            if playback.usesManualDriver { testControls }
            if playback.usesUnavailableTestDriver { Text("Unavailable narration test driver · no speech audio").font(.caption2).foregroundStyle(Folio.paper) }
            #endif
        }.padding(12).background(Folio.olive, in: RoundedRectangle(cornerRadius: 6))
            .onChange(of: active) { _, value in if !value { playback.pause() } }
            .onChange(of: scenePhase) { _, value in if value != .active { playback.pause() } }
    }
    private var sceneNavigation: some View {
        ScrollViewReader { proxy in
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 4) {
                    ForEach(Array(playback.beats.enumerated()), id: \.element.id) { index, beat in
                        Button { playback.select(index) } label: {
                            Capsule().fill(index <= playback.index ? Folio.accentLight : Folio.paper.opacity(0.25))
                                .frame(width: max(22, min(70, 280 / CGFloat(playback.beats.count))), height: 3).frame(minWidth: 44, minHeight: 44)
                        }.id(beat.id).accessibilityLabel("Walkthrough beat \(index + 1) of \(playback.beats.count): \(beat.sceneTitle)")
                            .accessibilityAddTraits(index == playback.index ? .isSelected : [])
                    }
                }
            }.onChange(of: playback.index) { _, _ in
                withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.2)) { proxy.scrollTo(playback.beat.id, anchor: .center) }
            }
        }
    }
    private var controls: some View {
        VStack(spacing: 4) {
            if dynamicTypeSize.isAccessibilitySize {
                VStack(spacing: 6) {
                    previousButton
                    narrationButton
                    nextButton
                }
            } else {
                HStack(spacing: 6) {
                    previousButton
                    Spacer(minLength: 0)
                    narrationButton
                    Spacer(minLength: 0)
                    nextButton
                }
            }
            HStack {
                Button { playback.replay() } label: { Label("Replay beat", systemImage: "arrow.counterclockwise").font(.caption2).frame(minHeight: 44) }
                    .disabled(!active || playback.state == .unavailable).accessibilityIdentifier("preview.replay")
                Spacer()
                Button { playback.toggleMute() } label: {
                    Image(systemName: playback.isMuted ? "speaker.slash.fill" : "speaker.wave.2.fill")
                        .font(.caption)
                        .frame(width: 44, height: 44)
                        .contentShape(Rectangle())
                }
                .accessibilityLabel(playback.isMuted ? "Unmute narration" : "Mute narration for silent read-along")
                .accessibilityIdentifier("preview.mute")
                Text("\(playback.index + 1) / \(playback.beats.count)").font(.caption2.monospacedDigit()).accessibilityIdentifier("preview.position")
            }
            if let onEnhanceAI {
                VStack(alignment: .leading, spacing: 6) {
                    Button(action: onEnhanceAI) {
                        HStack(spacing: 8) {
                            if isEnhancingAI {
                                ProgressView().controlSize(.small).tint(Folio.paper)
                            } else {
                                Image(systemName: "sparkles")
                            }
                            Text(isEnhancingAI ? "Enhancing walkthrough…" : "Enhance with AI walkthrough")
                                .font(.caption.weight(.semibold))
                        }
                        .frame(maxWidth: .infinity, minHeight: 44)
                        .overlay(RoundedRectangle(cornerRadius: 8).stroke(Folio.paper.opacity(0.35)))
                    }
                    .disabled(isEnhancingAI || !active)
                    .accessibilityIdentifier("preview.enhance-ai")
                    if let enhanceError {
                        Text(enhanceError).font(.caption2).foregroundStyle(Folio.paper.opacity(0.85))
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                .padding(.top, 4)
            }
        }.foregroundStyle(Folio.paper)
    }
    private var previousButton: some View {
        Button { playback.previous() } label: { Image(systemName: "backward.end.fill").frame(width: 44, height: 44).contentShape(Rectangle()) }
            .disabled(playback.index == 0).accessibilityLabel("Previous walkthrough beat").accessibilityIdentifier("preview.previous")
    }
    private var narrationButton: some View {
        Button { playback.toggle() } label: {
            Label(playback.buttonTitle, systemImage: playback.isPlaying ? "pause.fill" : "play.fill")
                .font(.caption.weight(.semibold)).padding(.horizontal, 12)
                .frame(maxWidth: dynamicTypeSize.isAccessibilitySize ? .infinity : nil, minHeight: 44)
                .overlay(Capsule().stroke(Folio.paper.opacity(0.3)))
        }.disabled(!active || playback.state == .unavailable).accessibilityIdentifier("preview.play")
    }
    private var nextButton: some View {
        Button { playback.next() } label: { Image(systemName: "forward.end.fill").frame(width: 44, height: 44).contentShape(Rectangle()) }
            .disabled(playback.index == playback.beats.count - 1).accessibilityLabel("Next walkthrough beat").accessibilityIdentifier("preview.next")
    }
    #if DEBUG
    private var testControls: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("Manual narration test driver · no speech audio").font(.caption2)
            HStack {
                Button("Test: next spoken word") { playback.testNextWord() }.accessibilityIdentifier("storyboard.test.word")
                Spacer()
                Button("Test: finish narration") { playback.testFinish() }.accessibilityIdentifier("storyboard.test.finish")
            }.font(.caption2).frame(minHeight: 44)
            Button("Test: stale completion") { playback.testStaleCompletion() }.font(.caption2).frame(minHeight: 44).accessibilityIdentifier("storyboard.test.stale")
        }.foregroundStyle(Folio.paper).padding(8).overlay(RoundedRectangle(cornerRadius: 4).stroke(Folio.paper.opacity(0.4)))
    }
    #endif
}
