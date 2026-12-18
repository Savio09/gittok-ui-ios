import SwiftUI
import GitTokCore

struct DetailView: View {
    let address: RepoAddress
    let openEvidenceOnLoad: Bool
    let onSkip: (() -> Void)?
    let isActive: Bool
    let sourceContext: SourceReadingContext
    let sourceIsCurrent: @MainActor () -> Bool
    let sourceCopies: SourceCopyOwner?
    let savedSourceOrigin: SavedSourceOrigin?
    let validSourceOrigin: Bool
    private let api: any RepositoryAPI
    @State private var store: DetailStore
    @State private var evidence: EvidencePresentation?
    @State private var openedInitialEvidence = false
    @State private var showingCreateConfirmation = false
    @State private var enhancedWalkthrough: NarratedWalkthrough?
    @State private var isEnhancingWalkthrough = false
    @State private var enhanceWalkthroughError: String?
    @State private var walkthroughCursor = PreviewCursor()
    private var walkthroughActive: Bool { isActive && evidence == nil && sourceCopies != nil && validSourceOrigin }
    @Environment(AccountSession.self) private var account
    @Environment(DiscoveryPreferences.self) private var preferences
    @Environment(\.dismiss) private var dismiss

    init(route: WalkthroughOwner.Route, api: any RepositoryAPI, walkthrough: WalkthroughOwner,
         sourceCopies: SourceCopyOwner?, savedSourceOrigin: SavedSourceOrigin?, validSourceOrigin: Bool, openEvidenceOnLoad: Bool = false, sourceContext: SourceReadingContext, sourceIsCurrent: @escaping @MainActor () -> Bool, isActive: Bool = true, onSkip: (() -> Void)? = nil) {
        self.api = api
        self.sourceContext = sourceContext; self.sourceIsCurrent = sourceIsCurrent
        self.sourceCopies = sourceCopies; self.savedSourceOrigin = savedSourceOrigin; self.validSourceOrigin = validSourceOrigin
        self.address = route.address; self.openEvidenceOnLoad = openEvidenceOnLoad; self.isActive = isActive; self.onSkip = onSkip
        // SwiftUI can discard this initial value on a redraw. Bind sources only from
        // updateSourceBinding(), where the retained store owns the route's requests.
        _store = State(initialValue: walkthrough.makeDetailStore(api: api, route: route))
    }
    var body: some View {
        let reading = walkthroughActive && sourceContext.foreground && sourceContext.selected
        let readerID = reading ? store.pendingReaderID : nil
        let selection = isActive && validSourceOrigin && sourceContext.foreground && sourceContext.selected ? store.indexSelection : nil
        let admission = store.evidenceAdmission
        return ScrollViewReader { scroll in
            ScrollView {
                VStack(alignment: .leading, spacing: 24) {
                    if store.sourceDenied {
                        StateMessage(title: "Preview unavailable", message: "This repository preview is unavailable at this address.", symbol: "doc.text.magnifyingglass")
                            .accessibilityIdentifier("detail.source-denied")
                        Button("Try again") { Task { await store.load(address) } }.buttonStyle(FolioButtonStyle())
                            .disabled(store.isLoading).accessibilityIdentifier("detail.retry")
                    } else if store.isLoading {
                        BrowsingProgress(label: "Opening \(address.name)…").frame(maxWidth: .infinity, minHeight: 260).accessibilityIdentifier("detail.loading")
                    } else if let error = store.error {
                        StateMessage(title: "Preview unavailable", message: error, symbol: "doc.text.magnifyingglass")
                        Button("Try again") { Task { await store.load(address) } }.buttonStyle(FolioButtonStyle()).accessibilityIdentifier("detail.retry")
                    } else if let repo = store.preview {
                        let guide = store.visibleCodeGuide
                        let brief = repo.projectBrief
                        let overview = !repo.isWalkthrough && repo.media == nil
                        let studying = overview && (guide != nil || store.visibleSourceTrace != nil ||
                            store.visibleRecording != nil || selection != nil)
                        if let progress = store.walkthroughProgress {
                            HStack(spacing: 10) {
                                ProgressView().controlSize(.small)
                                Text(progress).font(.caption).foregroundStyle(Folio.secondary)
                            }.accessibilityElement(children: .combine).accessibilityIdentifier("walkthrough.progress")
                        }
                        if store.walkthroughStorageFailure != nil {
                            VStack(alignment: .leading, spacing: 8) {
                                Text("Saved walkthroughs couldn’t be opened. You can keep reading sources.")
                                    .font(.caption).foregroundStyle(Folio.secondary).fixedSize(horizontal: false, vertical: true)
                                    .accessibilityIdentifier("walkthrough.storage-error")
                                walkthroughButton("Retry saved walkthroughs") { Task { try? await store.retryWalkthroughStorage() } }
                                    .disabled(!walkthroughActive)
                                    .accessibilityIdentifier("walkthrough.storage-retry")
                            }
                        }
                        if store.walkthroughIdentityMismatch, let message = store.walkthroughMessage {
                            Text(message).font(.caption).foregroundStyle(Folio.secondary)
                                .fixedSize(horizontal: false, vertical: true)
                                .accessibilityIdentifier("walkthrough.identity-mismatch")
                        }
                        if store.canResumeWalkthroughAccess {
                            walkthroughButton("Resume walkthrough access") { account.resumeWalkthroughAccess(store) }
                                .disabled(!walkthroughActive || !account.canResumeWalkthrough)
                                .accessibilityIdentifier("walkthrough.resume-access")
                        }
                        if store.canCheckNewWalkthrough || store.newWalkthroughAvailability != nil {
                            VStack(alignment: .leading, spacing: 8) {
                                if let availability = store.newWalkthroughAvailability {
                                    Text(availability.message).font(.caption).foregroundStyle(Folio.secondary)
                                        .fixedSize(horizontal: false, vertical: true)
                                        .accessibilityIdentifier("walkthrough.availability")
                                }
                                walkthroughButton("Check new walkthrough availability") { account.checkNewWalkthrough(store) }
                                    .disabled(!walkthroughActive || !account.canCheckNewWalkthrough || !store.canCheckNewWalkthrough)
                                    .accessibilityIdentifier("walkthrough.check-new")
                                if store.canCreateNewWalkthrough {
                                    walkthroughButton("Create a new walkthrough…") {
                                        showingCreateConfirmation = account.beginCreateConfirmation(store) != nil
                                    }
                                    .disabled(!walkthroughActive || !account.canCheckNewWalkthrough)
                                    .accessibilityIdentifier("walkthrough.create-new")
                                }
                            }
                        }
                        if store.isCreatingNewWalkthrough {
                            ProgressView("Preparing your new walkthrough…")
                                .font(.caption).accessibilityIdentifier("walkthrough.creating")
                        }
                        if !store.walkthroughIdentityMismatch && store.walkthroughStorageFailure == nil && (!store.sourceRecoveryRequiresResume || store.canResumeAfterSourceRecovery) && (store.preparationPaused || store.recoveryRequired || store.canResumeAfterSourceRecovery) {
                            VStack(alignment: .leading, spacing: 8) {
                                Text(store.sourceRecoveryRequiresResume ? "Sources are available again. Resume when you’re ready to check the saved walkthrough." : (store.walkthroughMessage ?? "Walkthrough preparation is paused. Resume when you’re ready."))
                                    .font(.caption).foregroundStyle(Folio.secondary).fixedSize(horizontal: false, vertical: true)
                                    .accessibilityIdentifier("walkthrough.message")
                                walkthroughButton("Resume walkthrough") { account.resumeWalkthrough(store) }
                                    .disabled(!walkthroughActive || !account.canResumeWalkthrough)
                                    .accessibilityIdentifier("walkthrough.resume")
                            }
                        }
                        if let refreshError = store.refreshError {
                            Text(refreshError).font(.caption).foregroundStyle(Folio.secondary)
                                .accessibilityIdentifier("detail.refresh-error")
                        }
                        if store.refreshError == nil, let message = store.sourceCheckMessage, store.sourceCheck != .succeeded {
                            Text(message).font(.caption).foregroundStyle(Folio.secondary)
                                .accessibilityIdentifier("detail.source-check")
                        }
                        if overview {
                            identity(repo)
                            projectPurpose(brief, repo: repo, guide: guide, admission: admission)
                        }
                        if repo.isRepositoryDescriptionMissing && brief.purpose == nil && repo.adaptiveBlueprint == nil {
                            Text("No repository description was supplied in this preview. The available source facts may provide more context.")
                                .font(.caption).foregroundStyle(Folio.secondary)
                                .fixedSize(horizontal: false, vertical: true)
                                .accessibilityIdentifier("detail.missing-description")
                        }
                        if !repo.isWalkthrough,
                           let activeWalkthrough = enhancedWalkthrough ?? repo.narratedWalkthrough,
                           let beats = activeWalkthrough.resolvedBeats {
                            let canEnhanceAI = account.signedIn
                                && account.capabilities?.aiWalkthroughsEnabled == true
                                && !activeWalkthrough.isAIEnhanced
                            VStack(alignment: .leading, spacing: 8) {
                                Label("Narrated walkthrough", systemImage: "waveform")
                                    .font(.subheadline.weight(.semibold))
                                    .accessibilityAddTraits(.isHeader)
                                StoryboardPlayer(
                                    beats: beats,
                                    active: isActive && evidence == nil,
                                    evidenceIdentity: (store.previewIdentity ?? repo.slug) + "|" + activeWalkthrough.tier,
                                    cursor: walkthroughCursor,
                                    onCursor: { walkthroughCursor = $0 },
                                    onEvidence: { presentEvidence(repo: repo, admission: admission, selectedID: $0, walkthrough: activeWalkthrough) },
                                    tierBadge: activeWalkthrough.badgeTitle,
                                    isEnhancingAI: isEnhancingWalkthrough,
                                    enhanceError: enhanceWalkthroughError,
                                    onEnhanceAI: canEnhanceAI ? { enhanceCurrentWalkthrough() } : nil
                                )
                                .id((store.previewIdentity ?? repo.slug) + "|" + activeWalkthrough.tier)
                            }
                            .accessibilityIdentifier("detail.narrated-walkthrough")
                        }
                        if let blueprint = repo.adaptiveBlueprint {
                            AdaptivePreviewCard(repo: repo, blueprint: blueprint)
                        }
                        if let sandbox = repo.sandbox {
                            SandboxObservationCard(sandbox: sandbox)
                        }
                        if isActive, sourceContext.foreground, sourceContext.selected, validSourceOrigin,
                           let recording = store.visibleRecording, let scenario = recording.observedScenario {
                            RuntimeRecordingCard(recording: recording, scenario: scenario,
                                canOpen: { store.mayPresentEvidence(repo, admission: admission) },
                                load: { try await store.recordingData(recording, admission: admission) })
                                .id(recording.id)
                        }
                        if let trace = guide?.trace ?? store.visibleSourceTrace {
                            SourceTraceCard(trace: trace, guide: guide, repo: repo, canOpen: {
                                store.mayPresentEvidence(repo, admission: admission)
                            })
                                .id(trace.slug + trace.commit)
                        } else if selection != nil, let state = store.indexFeedback {
                            switch state {
                            case .preparing:
                                HStack(spacing: 12) {
                                    ProgressView()
                                    Text("Following calls and looking for tests…").font(.subheadline)
                                }.accessibilityElement(children: .combine).accessibilityIdentifier("trace.preparing")
                            case .failed, .unavailable:
                                Text("Couldn’t finish the walkthrough. You can still read the project sources.").font(.footnote).foregroundStyle(.secondary)
                            case .unsupported:
                                Text("The indexer couldn’t follow a call in this version. Use the cited files below.").font(.footnote).foregroundStyle(.secondary)
                            case .ready: EmptyView()
                            }
                        }
                        if overview, let guidance = brief.contribution {
                            contributionNote(guidance.summary, entry: guidance.source, repo: repo, admission: admission)
                        }
                        let player = PreviewPlayer(repo: repo, onEvidence: { presentEvidence(repo: repo, admission: admission, selectedID: $0) }, active: isActive && evidence == nil, onSourcePageChange: {
                            // Explicit reading navigation starts the next source page below the fixed header.
                            // https://developer.apple.com/documentation/swiftui/scrollviewproxy/scrollto(_:anchor:)
                            scroll.scrollTo("detail.preview-player", anchor: .top)
                        }, evidenceIdentity: store.previewIdentity).id("detail.preview-player")
                        let collapsePlayer = studying || (repo.adaptiveBlueprint != nil && !repo.isWalkthrough && repo.media == nil)
                        if !collapsePlayer {
                            player
                            if !overview { identity(repo) }
                        }
                        let readerNotes = repo.readerNotes
                        if !readerNotes.isEmpty {
                            RepositoryNotes(notes: readerNotes).id(readerNotes.first?.link)
                        } else if readerID != nil {
                            Label("Reading the project files for notes…", systemImage: "doc.text.magnifyingglass")
                                .font(.footnote).foregroundStyle(Folio.secondary)
                                .accessibilityIdentifier("reader.pending")
                        }
                        interestContext(repo)
                        sourceContext(repo, brief: brief)
                        if collapsePlayer {
                            DisclosureGroup {
                                player
                            } label: {
                                Label(studying ? "Technical details" : "Detailed source claims & evidence", systemImage: "rectangle.stack")
                                    .font(.subheadline.weight(.medium)).frame(minHeight: 44)
                            }
                        }
                        if let handoff = repo.sections?.first(where: { $0.kind == "handoff" }) {
                            nextInvestigation(repo, section: handoff)
                        }
                        beforeYouClone(repo)
                        walkthroughButton("Refresh sources") { Task { await store.load(address) } }
                            .disabled(store.isRefreshing).accessibilityIdentifier("detail.refresh")
                        decisionActions(repo)
                    }
                }.padding(.horizontal, 20).padding(.bottom, 100).frame(maxWidth: 600).frame(maxWidth: .infinity)
            }
        }.background(Folio.paper).foregroundStyle(Folio.ink).navigationTitle("Project preview")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar(.visible, for: .navigationBar)
            .toolbarBackground(Folio.paper, for: .navigationBar)
            .toolbarBackground(.visible, for: .navigationBar)
            .toolbarColorScheme(.light, for: .navigationBar)
            .toolbar { ToolbarItem(placement: .topBarTrailing) { if let repo = store.preview { BookmarkButton(repo: repo) } } }
            .onChange(of: sourceContext, initial: true) { _, _ in updateSourceBinding() }
            .onChange(of: sourceCopies.map(ObjectIdentifier.init), initial: true) { _, _ in updateSourceBinding() }
            .onChange(of: validSourceOrigin) { _, _ in updateSourceBinding() }
            .onChange(of: walkthroughActive, initial: true) { _, active in store.setWalkthroughActive(active) }
            .task(id: readerID) {
                if let readerID { await store.observeReader(readerID) }
            }
            .task(id: selection) {
                if let selection { await store.observeIndex(selection) }
            }
            .onDisappear { store.setWalkthroughActive(false); store.cancelSourceIfInactive() }
            // Publication revisions distinguish genuine refreshes from withdrawal fallbacks, including identical pages.
            // https://developer.apple.com/documentation/swiftui/view/onchange(of:initial:_:)-4psgg
            .onChange(of: store.publication, initial: true) { _, publication in previewChanged(publication) }
            .onChange(of: store.withdrawnWalkthroughPresentationToken, initial: true) { _, token in
                if let token, evidence?.paidPresentationToken == token { evidence = nil }
            }
            .onChange(of: store.replacedWalkthroughPresentationToken, initial: true) { _, token in
                if let token, evidence?.paidPresentationToken == token { evidence = nil }
            }
            .onChange(of: store.evidenceGeneration, initial: true) { _, _ in
                // Inspect the current copy: a delayed denial notification cannot dismiss recovered evidence.
                if let admission = evidence?.sourceAdmission, !store.isEvidenceCurrent(admission) { evidence = nil }
            }
            .confirmationDialog("Create a new walkthrough for \(store.createConfirmation?.repository ?? address.slug)?",
                isPresented: $showingCreateConfirmation, titleVisibility: .visible, presenting: store.createConfirmation) { confirmation in
                Button("Create walkthrough") { account.confirmNewWalkthrough(store, confirmation: confirmation) }
                    .accessibilityIdentifier("walkthrough.confirm-create")
                Button("Cancel", role: .cancel) { account.cancelCreateConfirmation(store, confirmation: confirmation) }
            } message: { _ in
                Text("Use the repository currently shown. Existing work may be reused.")
            }
            .onChange(of: store.createConfirmation?.id) { _, id in
                if id == nil { showingCreateConfirmation = false }
            }
            .onChange(of: showingCreateConfirmation) { _, showing in
                if !showing, let confirmation = store.createConfirmation {
                    account.cancelCreateConfirmation(store, confirmation: confirmation)
                }
            }
            .sheet(item: $evidence) { EvidenceSheet(presentation: $0, sourceCheckMessage: store.sourceCheck.message(showingWalkthrough: $0.repo.isWalkthrough)) }
    }

    private func walkthroughButton(_ title: LocalizedStringKey, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title).font(.caption.weight(.semibold))
                .frame(minHeight: 44).contentShape(Rectangle())
        }
    }
    private func updateSourceBinding() {
        // A preferences/account transition must not bind the retained store to an invalid pair.
        guard let sourceCopies, validSourceOrigin else { store.cancelSourceIfInactive(); return }
        store.bindSourceCopies(sourceCopies, origin: savedSourceOrigin)
        store.updateSourceContext(address, context: sourceContext, isCurrent: sourceIsCurrent)
    }
    private func enhanceCurrentWalkthrough() {
        guard !isEnhancingWalkthrough else { return }
        isEnhancingWalkthrough = true
        enhanceWalkthroughError = nil
        let target = address
        Task { @MainActor in
            defer { isEnhancingWalkthrough = false }
            do {
                let upgraded = try await api.enhanceWalkthrough(target)
                guard upgraded.resolvedBeats != nil else {
                    enhanceWalkthroughError = "Enhanced walkthrough could not be verified."
                    return
                }
                enhancedWalkthrough = upgraded
                walkthroughCursor = PreviewCursor()
            } catch {
                enhanceWalkthroughError = error.localizedDescription
            }
        }
    }
    private func presentEvidence(repo: RepoPreview, admission: SourceEvidenceAdmission?, selectedID: String? = nil, metric: Metric? = nil, metricIndex: Int = 0, walkthrough: NarratedWalkthrough? = nil) {
        guard store.mayPresentEvidence(repo, admission: admission) else { return }
        evidence = EvidencePresentation(repo: repo, trace: store.visibleCodeGuide?.trace ?? store.visibleSourceTrace, guidePurpose: store.visibleCodeGuide?.purpose, selectedID: selectedID, metric: metric, metricIndex: metricIndex,
                                        paidPresentationToken: repo.isWalkthrough ? store.walkthroughPresentationToken : nil, sourceAdmission: admission, walkthrough: walkthrough)
    }
    private func previewChanged(_ publication: PreviewPublication) {
        guard publication == store.publication else { return }
        if let repo = store.preview {
            store.updateSavedPreview(in: preferences, publication: publication)
            if openEvidenceOnLoad && !openedInitialEvidence {
                openedInitialEvidence = true
                presentEvidence(repo: repo, admission: store.evidenceAdmission)
            }
        }
    }
    private func identity(_ repo: RepoPreview) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 10) {
                RepositoryMark(repo: repo)
                VStack(alignment: .leading, spacing: 4) {
                    Text(repo.name).font(.title2.weight(.semibold)).accessibilityAddTraits(.isHeader)
                    Text("\(repo.owner) / \(repo.name)").font(.caption2).foregroundStyle(Folio.secondary)
                }
                Spacer(minLength: 0)
                if repo.kindTitle != "Unclassified" {
                    Text(repo.kindTitle).font(.caption2).foregroundStyle(Folio.secondary).padding(.horizontal, 9).padding(.vertical, 6).overlay(Capsule().stroke(Folio.rule))
                }
            }
            RepositoryStats(repo: repo)
        }.accessibilityIdentifier("detail.content")
    }
    @ViewBuilder private func interestContext(_ repo: RepoPreview) -> some View {
        let matches = ProfileRanking.reasons(for: repo, profile: preferences.profile)
        if !matches.isEmpty {
            VStack(alignment: .leading, spacing: 8) {
                Label("Your interests", systemImage: "bookmark").font(.subheadline.weight(.semibold))
                Text(matches.map(\.explanation).joined(separator: "\n"))
                    .font(.footnote).fixedSize(horizontal: false, vertical: true).accessibilityIdentifier("detail.profile-matches")
            }.padding(15).frame(maxWidth: .infinity, alignment: .leading)
                .background(Folio.accentLight, in: RoundedRectangle(cornerRadius: 12))
        }
        if let summary = repo.fit?.summary, !summary.isEmpty, summary != repo.description {
            VStack(alignment: .leading, spacing: 8) {
                Text("Project summary").font(.subheadline.weight(.semibold))
                Text(summary).font(.footnote).fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("detail.repository-summary")
            }
        }
    }
    @ViewBuilder private func projectPurpose(_ brief: ProjectBrief, repo: RepoPreview, guide: CodeGuide?, admission: SourceEvidenceAdmission?) -> some View {
        let summary = guide?.purpose ?? store.visibleRecording?.observedScenario?.purpose ?? brief.purpose
        if let summary {
            VStack(alignment: .leading, spacing: 8) {
                Text("What it does").font(Folio.serif(26)).accessibilityAddTraits(.isHeader)
                Text(verbatim: summary).font(.body).lineSpacing(3)
                    .fixedSize(horizontal: false, vertical: true).accessibilityIdentifier("project.purpose")
            }
        }
        if let example = brief.example, let excerpt = example.claim.excerpt {
            let sample = DocumentedExample(excerpt)
            Button { presentEvidence(repo: repo, admission: admission, selectedID: example.id) } label: {
                VStack(alignment: .leading, spacing: 12) {
                    HStack {
                        Label("Example from the README", systemImage: "terminal")
                            .font(.subheadline.weight(.medium))
                        Spacer(minLength: 0)
                        Image(systemName: "chevron.right").font(.caption.weight(.semibold))
                    }.foregroundStyle(Folio.accentText)
                    Text(verbatim: sample.operation).font(.footnote.monospaced()).lineSpacing(3)
                        .lineLimit(7).fixedSize(horizontal: false, vertical: true).foregroundStyle(Folio.ink)
                    if let output = sample.output {
                        Divider()
                        Label {
                            Text(verbatim: output).font(.footnote.monospaced().weight(.medium))
                                .lineLimit(5).fixedSize(horizontal: false, vertical: true)
                        } icon: {
                            Image(systemName: "arrow.turn.down.right").font(.footnote).accessibilityLabel("Result")
                        }.foregroundStyle(Folio.olive)
                    }
                    Text("Documented · Not run").font(.caption).foregroundStyle(Folio.secondary)
                }
                .frame(maxWidth: .infinity, alignment: .leading).multilineTextAlignment(.leading)
                .padding(16).background(Folio.surface, in: RoundedRectangle(cornerRadius: 16))
            }.buttonStyle(PressFeedbackStyle()).accessibilityIdentifier("project.example")
        } else if let proof = store.visibleSourceTrace?.prediction(at: 0), !proof.isAssertion {
            let sample = DocumentedExample(proof.source.code)
            Link(destination: proof.citation) {
                VStack(alignment: .leading, spacing: 12) {
                    Label("Example from the code", systemImage: "arrow.up.right")
                        .font(.subheadline.weight(.medium)).foregroundStyle(Folio.accentText)
                    Text(verbatim: sample.operation).font(.footnote.monospaced()).foregroundStyle(Folio.ink)
                    if let output = sample.output {
                        Label(output, systemImage: "arrow.turn.down.right").font(.footnote.monospaced())
                            .foregroundStyle(Folio.olive)
                    }
                    Text("Documented · Not run").font(.caption).foregroundStyle(Folio.secondary)
                }.frame(maxWidth: .infinity, alignment: .leading).multilineTextAlignment(.leading)
                    .padding(16).background(Folio.surface, in: RoundedRectangle(cornerRadius: 16))
            }.accessibilityIdentifier("project.documented-call")
        }
    }

    private func contributionNote(_ note: String, entry: EvidenceEntry, repo: RepoPreview, admission: SourceEvidenceAdmission?) -> some View {
        Button { presentEvidence(repo: repo, admission: admission, selectedID: entry.id) } label: {
            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    Text("Before contributing").font(Folio.serif(23)).accessibilityAddTraits(.isHeader)
                    Spacer(minLength: 6)
                    Image(systemName: "chevron.right").font(.caption.weight(.semibold))
                }
                Text(verbatim: note).font(.subheadline).lineSpacing(2)
                    .lineLimit(5).fixedSize(horizontal: false, vertical: true)
                Label(entry.claim.source.ref, systemImage: "doc.text")
                    .font(.caption.monospaced()).foregroundStyle(Folio.accentText)
            }.foregroundStyle(Folio.ink).multilineTextAlignment(.leading).frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(Rectangle())
        }.buttonStyle(PressFeedbackStyle()).accessibilityIdentifier("project.contribution")
    }

    private func sourceContext(_ repo: RepoPreview, brief: ProjectBrief) -> some View {
        let admission = store.evidenceAdmission
        let sources = repo.isWalkthrough ? repo.evidenceEntries : brief.sources
        return VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text("Sources").font(Folio.serif(24))
                Spacer(minLength: 4)
                Button("View all") { presentEvidence(repo: repo, admission: admission) }
                    .font(.subheadline.weight(.medium)).foregroundStyle(Folio.accentText)
                    .frame(minHeight: 44).accessibilityIdentifier("detail.sources")
            }
            if sources.isEmpty {
                Text("Only GitHub metadata is available for this preview.").font(.footnote).foregroundStyle(Folio.secondary)
            } else {
                ForEach(sources.filter { repo.isWalkthrough || $0.id != brief.contribution?.source.id }.prefix(4)) { entry in
                    Button { presentEvidence(repo: repo, admission: admission, selectedID: entry.id) } label: {
                        HStack(spacing: 12) {
                            Image(systemName: "doc.text").foregroundStyle(Folio.secondary)
                            VStack(alignment: .leading, spacing: 4) {
                                Text(verbatim: entry.topic).font(.subheadline.weight(.medium)).foregroundStyle(Folio.ink)
                                Text(verbatim: entry.claim.source.ref).font(.caption.monospaced()).foregroundStyle(Folio.secondary)
                            }.frame(maxWidth: .infinity, alignment: .leading)
                            Image(systemName: "arrow.up.right").font(.caption).foregroundStyle(Folio.accentText)
                        }.multilineTextAlignment(.leading).padding(.vertical, 8)
                            .frame(minHeight: 48).contentShape(Rectangle())
                    }.buttonStyle(.plain).accessibilityIdentifier("claim.\(entry.claim.label)")
                    Divider()
                }
            }
        }
    }
    private func nextInvestigation(_ repo: RepoPreview, section: PreviewSection) -> some View {
        let admission = store.evidenceAdmission
        let narration = (section.claims ?? []).compactMap(\.supports).filter { !$0.isEmpty }.joined(separator: "\n\n")
        let entry = repo.evidenceEntries.first { $0.sectionKind == "handoff" }
        return VStack(alignment: .leading, spacing: 12) {
            Text("Where to look next").font(.subheadline.weight(.semibold))
            Text(narration.isEmpty ? (section.body ?? "Inspect the cited repository sources.") : narration)
                .font(.footnote).fixedSize(horizontal: false, vertical: true).accessibilityIdentifier("detail.handoff")
            if let entry {
                Button { presentEvidence(repo: repo, admission: admission, selectedID: entry.id) } label: {
                    HStack(alignment: .top, spacing: 10) {
                        Image(systemName: "text.magnifyingglass")
                        Text(entry.claim.source.ref).font(.system(.caption, design: .monospaced)).fixedSize(horizontal: false, vertical: true)
                        Spacer(minLength: 0)
                        Image(systemName: "arrow.right")
                    }.frame(minHeight: 44)
                }.foregroundStyle(Folio.accentText).accessibilityIdentifier("detail.handoff-source")
            }
            Text("Setup and execution are unverified.")
                .font(.caption2).foregroundStyle(Folio.secondary)
        }.padding(15).background(Folio.surface, in: RoundedRectangle(cornerRadius: 4)).overlay(RoundedRectangle(cornerRadius: 4).stroke(Folio.rule))
    }
    private func beforeYouClone(_ repo: RepoPreview) -> some View {
        let admission = store.evidenceAdmission
        let setupEntry = repo.setupEvidenceEntry
        let steps = repo.setupSteps
        let notes = repo.evidenceSections.filter { $0.kind == "decision" && $0.title != "Contribution documents" }.compactMap(\.body)
        return VStack(alignment: .leading, spacing: 14) {
            Text("Before you clone").font(Folio.serif(26)).accessibilityAddTraits(.isHeader)
                .accessibilityIdentifier("detail.before-clone")
            if let context = repo.sourceContext {
                Text(context.scopeLabel).font(.caption).foregroundStyle(Folio.secondary)
                if let observed = context.metadataObservedDate {
                    Text("Checked \(observed.formatted(date: .abbreviated, time: .shortened))")
                        .font(.caption2).foregroundStyle(Folio.secondary)
                        .accessibilityIdentifier("detail.metadata-observed")
                } else {
                    Text("Last check unknown")
                        .font(.caption2).foregroundStyle(Folio.secondary)
                }
            }
            if !steps.isEmpty {
                CheckoutGuide(steps: steps).id(steps.first?.link)
            } else if let summary = repo.setupSummary {
                setupFact("Declared setup", summary)
                    .accessibilityIdentifier("setup.summary")
                if let ref = repo.setupSource?.ref {
                    Text(ref).font(.system(.footnote, design: .monospaced))
                }
            } else {
                Text("No setup steps in the files checked.")
                    .font(.subheadline).foregroundStyle(Folio.secondary).accessibilityIdentifier("setup.summary")
                if let address = try? RepoAddress(repo.slug), let readme = URL(string: "https://github.com/\(address.slug)#readme") {
                    Link(destination: readme) {
                        Label("Check the project README", systemImage: "arrow.up.right")
                            .font(.subheadline.weight(.medium)).frame(minHeight: 44)
                    }.foregroundStyle(Folio.accentText).accessibilityIdentifier("setup.readme")
                }
            }
            if let setupEntry, !steps.contains(where: { $0.kind == .test || $0.kind == .ci }) {
                Button("Inspect setup sources →") {
                    presentEvidence(repo: repo, admission: admission, selectedID: setupEntry.id)
                }.font(.caption).foregroundStyle(Folio.accentText).frame(minHeight: 44)
            }
            ForEach(Array(notes.enumerated()), id: \.offset) { _, note in
                Label { Text(note).font(.caption).fixedSize(horizontal: false, vertical: true) } icon: { Image(systemName: "info.circle") }.foregroundStyle(Folio.secondary).padding(12).frame(maxWidth: .infinity, alignment: .leading).background(Folio.surface, in: RoundedRectangle(cornerRadius: 8))
            }
            if steps.isEmpty, repo.setupSummary != nil {
                Text("Declared in the project. No commands were run.")
                    .font(.caption).foregroundStyle(Folio.secondary)
            }
            if !(repo.metrics ?? []).isEmpty {
                DisclosureGroup("Repository activity and license") {
                    ForEach(Array((repo.metrics ?? []).enumerated()), id: \.offset) { index, metric in
                        Button { presentEvidence(repo: repo, admission: admission, metric: metric, metricIndex: index) } label: {
                            HStack {
                                Text(metric.label == "last push reported by GitHub" ? "Last push" : metric.label.capitalized)
                                Spacer()
                                if let date = ISO8601DateFormatter().date(from: metric.value) {
                                    Text(date.formatted(date: .abbreviated, time: .omitted))
                                } else { Text(metric.value) }
                                Image(systemName: "info.circle")
                            }.font(.subheadline).frame(minHeight: 44)
                        }.buttonStyle(.plain)
                    }
                }.font(.footnote).tint(Folio.accentText)
            }
        }
    }
    private func setupFact(_ label: String, _ value: String) -> some View {
        VStack(alignment: .leading, spacing: 8) { Text(label).font(.caption2).foregroundStyle(Folio.secondary); Text(value).font(.caption).fixedSize(horizontal: false, vertical: true) }
            .padding(12).frame(maxWidth: .infinity, alignment: .leading).background(Folio.surface, in: RoundedRectangle(cornerRadius: 12)).overlay(RoundedRectangle(cornerRadius: 12).stroke(Folio.rule))
    }
    private func decisionActions(_ repo: RepoPreview) -> some View {
        VStack(spacing: 10) {
            if let url = SafeURL.link(repo.githubUrl) {
                Link(destination: url) { HStack { Text("Open repository"); Spacer(); Image(systemName: "arrow.up.right") } }.buttonStyle(FolioButtonStyle()).accessibilityIdentifier("detail.github")
            }
            if let address = try? RepoAddress(repo.slug), let url = URL(string: "https://github.com/\(address.slug)/issues?q=is%3Aissue%20is%3Aopen") {
                Link(destination: url) {
                    Label("Check open issues on GitHub", systemImage: "arrow.up.right")
                        .font(.subheadline.weight(.medium)).frame(maxWidth: .infinity, minHeight: 44)
                }.foregroundStyle(Folio.accentText).accessibilityIdentifier("detail.issues")
            }
            Button { preferences.toggleSaved(repo) } label: { Label(preferences.isSaved(repo) ? "Saved for later" : "Save for later", systemImage: preferences.isSaved(repo) ? "bookmark.fill" : "bookmark").frame(maxWidth: .infinity) }.buttonStyle(FolioButtonStyle(secondary: true)).accessibilityIdentifier("detail.save")
            Button { if let onSkip { onSkip() } else { dismiss() } } label: {
                Label("Skip this project", systemImage: "arrow.right")
                    .frame(maxWidth: .infinity, minHeight: 44)
                    .contentShape(Rectangle())
            }.font(.caption).foregroundStyle(Folio.accentText).accessibilityIdentifier("detail.skip")
        }
    }
}

/// A project install and a development checkout serve different readers.
/// Keep each command next to the source that actually describes it.
private struct RepositoryNotes: View {
    let notes: [ReaderNote]
    @State private var selected: ReaderNote.Kind?

    var body: some View {
        if let current = notes.first(where: { $0.kind == selected }) ?? notes.first {
            VStack(alignment: .leading, spacing: 12) {
                Text("Repository notes").font(Folio.serif(26)).accessibilityAddTraits(.isHeader)
                    .accessibilityIdentifier("reader.heading")
                VStack(alignment: .leading, spacing: 8) {
                    if notes.count > 1 {
                        ViewThatFits(in: .horizontal) {
                            HStack(spacing: 4) { topics(current.kind) }.fixedSize(horizontal: true, vertical: false)
                            VStack(alignment: .leading, spacing: 0) { topics(current.kind) }
                        }
                    } else {
                        Text(current.kind.title).font(.subheadline.weight(.medium)).foregroundStyle(Folio.secondary)
                    }
                    Text(verbatim: current.kind == .contribute ? "“\(current.summary)”" : current.summary).font(.body).lineSpacing(2)
                        .fixedSize(horizontal: false, vertical: true)
                        .accessibilityIdentifier("reader.summary")
                    Link(destination: current.link) {
                        HStack(alignment: .firstTextBaseline, spacing: 6) {
                            Text(current.citationLabel).font(.footnote.weight(.medium))
                                .fixedSize(horizontal: false, vertical: true)
                            Image(systemName: "arrow.up.right").font(.caption2.bold())
                        }
                        .frame(minHeight: 44, alignment: .leading)
                        .contentShape(Rectangle())
                    }
                    .foregroundStyle(Folio.accentText).buttonStyle(PressFeedbackStyle())
                    .accessibilityLabel(current.citationLabel)
                    .accessibilityHint("Opens the cited lines on GitHub")
                    .accessibilityIdentifier("reader.source")
                    Divider()
                    Text(current.kind == .contribute ? "Project guidance · selected by AI" : "AI interpretation · Qwen3")
                        .font(.caption).foregroundStyle(Folio.secondary)
                }
                .padding(.horizontal, 16).padding(.vertical, 12)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Folio.surface, in: RoundedRectangle(cornerRadius: 16))
                .overlay(RoundedRectangle(cornerRadius: 16).stroke(Folio.rule))
            }
        }
    }

    private func topics(_ current: ReaderNote.Kind) -> some View {
        ForEach(notes) { item in
            let active = current == item.kind
            Button { selected = item.kind } label: {
                Text(item.kind.title).font(.subheadline.weight(.medium))
                    .padding(.horizontal, 12).padding(.vertical, 8)
                    .foregroundStyle(active ? Folio.surface : Folio.secondary)
                    .background(active ? Folio.olive : Color.clear, in: Capsule())
                    .frame(minHeight: 44).contentShape(Rectangle())
            }
            .buttonStyle(PressFeedbackStyle())
            .accessibilityAddTraits(active ? .isSelected : [])
            .accessibilityIdentifier("reader.pick.\(item.id)")
        }
    }
}

private struct CheckoutGuide: View {
    let steps: [SetupInstruction]
    @State private var windows = false

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            let environment = steps.filter { ![.install, .guide, .contribution].contains($0.kind) }
            if !environment.isEmpty {
                VStack(alignment: .leading, spacing: 0) {
                    if steps.contains(where: { $0.windows != nil }) {
                        Picker("Development platform", selection: $windows) {
                            Text("Linux").tag(false)
                            Text("Windows").tag(true)
                        }.pickerStyle(.segmented).padding(.bottom, 10)
                            .accessibilityIdentifier("setup.platform")
                    }
                    ForEach(environment) { step in
                        if step.id != environment.first?.id { Divider() }
                        row(step)
                    }
                }
                .padding(.horizontal, 16).padding(.vertical, 12)
                .background(Folio.surface, in: RoundedRectangle(cornerRadius: 16))
                .overlay(RoundedRectangle(cornerRadius: 16).stroke(Folio.rule))
            }
            ForEach(steps.filter { $0.kind == .install || $0.kind == .guide }) { row($0) }
            if steps.contains(where: { [.environment, .prepare, .test, .install, .ci].contains($0.kind) }) {
                Text("Documented commands · Not run by GitTok")
                    .font(.caption).foregroundStyle(Folio.secondary).fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("setup.scope")
            }
            ForEach(steps.filter { $0.kind == .contribution }) { row($0) }
        }
    }

    private func row(_ step: SetupInstruction) -> some View {
        let text = windows ? step.windows ?? step.text : step.text
        let prose = [.guide, .contribution, .requirements, .suite].contains(step.kind)
        return Link(destination: step.link) {
            VStack(alignment: .leading, spacing: 5) {
                Text(step.kind.title)
                    .font(step.kind == .contribution ? Folio.serif(23) : .subheadline.weight(.medium))
                    .foregroundStyle(step.kind == .contribution ? Folio.ink : Folio.secondary)
                Text(verbatim: text)
                    .font(prose ? .body : .system(.body, design: .monospaced).weight(.medium))
                    .foregroundStyle(Folio.ink)
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Text(step.citationLabel).font(.caption.weight(.medium))
                    Image(systemName: "arrow.up.right").font(.caption2.bold())
                }.foregroundStyle(Folio.accentText)
            }.padding(.vertical, 9).fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                .multilineTextAlignment(.leading).contentShape(Rectangle())
        }
        .buttonStyle(PressFeedbackStyle())
        .accessibilityLabel("\(step.kind.title), \(text), \(step.citationLabel)")
        .accessibilityHint("Opens the cited lines on GitHub")
        .accessibilityIdentifier("setup.\(step.id)")
    }
}
