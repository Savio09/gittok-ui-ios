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
    @State private var store: DetailStore
    @State private var evidence: EvidencePresentation?
    @State private var openedInitialEvidence = false
    @State private var showingCreateConfirmation = false
    private var walkthroughActive: Bool { isActive && evidence == nil && sourceCopies != nil && validSourceOrigin }
    @Environment(AccountSession.self) private var account
    @Environment(DiscoveryPreferences.self) private var preferences
    @Environment(\.dismiss) private var dismiss

    init(route: WalkthroughOwner.Route, api: any RepositoryAPI, walkthrough: WalkthroughOwner,
         sourceCopies: SourceCopyOwner?, savedSourceOrigin: SavedSourceOrigin?, validSourceOrigin: Bool, openEvidenceOnLoad: Bool = false, sourceContext: SourceReadingContext, sourceIsCurrent: @escaping @MainActor () -> Bool, isActive: Bool = true, onSkip: (() -> Void)? = nil) {
        self.sourceContext = sourceContext; self.sourceIsCurrent = sourceIsCurrent
        self.sourceCopies = sourceCopies; self.savedSourceOrigin = savedSourceOrigin; self.validSourceOrigin = validSourceOrigin
        self.address = route.address; self.openEvidenceOnLoad = openEvidenceOnLoad; self.isActive = isActive; self.onSkip = onSkip
        // SwiftUI can discard this initial value on a redraw. Bind sources only from
        // updateSourceBinding(), where the retained store owns the route's requests.
        _store = State(initialValue: walkthrough.makeDetailStore(api: api, route: route))
    }
    var body: some View {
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
                        let studying = (guide != nil || store.visibleSourceTrace?.indexedLesson == true || selection != nil)
                            && !repo.isWalkthrough && repo.media == nil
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
                        if store.refreshError == nil, let message = store.sourceCheckMessage, !studying || store.sourceCheck != .succeeded {
                            Text(message).font(.caption).foregroundStyle(Folio.secondary)
                                .accessibilityIdentifier("detail.source-check")
                        }
                        if repo.isRepositoryDescriptionMissing {
                            Text("No repository description was supplied in this preview. The available source facts may provide more context.")
                                .font(.caption).foregroundStyle(Folio.secondary)
                                .fixedSize(horizontal: false, vertical: true)
                                .accessibilityIdentifier("detail.missing-description")
                        }
                        if isActive, sourceContext.foreground, sourceContext.selected, validSourceOrigin,
                           let recording = store.visibleRecording, let scenario = recording.observedScenario {
                            RuntimeRecordingCard(recording: recording, scenario: scenario,
                                canOpen: { store.mayPresentEvidence(repo, admission: admission) },
                                load: { try await store.recordingData(recording, admission: admission) })
                                .id(recording.id)
                        }
                        if studying {
                            identity(repo)
                            if !repo.isRepositoryDescriptionMissing {
                                Text(repo.description).font(.body).lineSpacing(2).foregroundStyle(Folio.secondary)
                            }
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
                                Text("No connected Python walkthrough for this version.").font(.footnote).foregroundStyle(.secondary)
                            case .ready: EmptyView()
                            }
                        }
                        let player = PreviewPlayer(repo: repo, onEvidence: { presentEvidence(repo: repo, admission: admission, selectedID: $0) }, active: isActive && evidence == nil, onSourcePageChange: {
                            // Explicit reading navigation starts the next source page below the fixed header.
                            // https://developer.apple.com/documentation/swiftui/scrollviewproxy/scrollto(_:anchor:)
                            scroll.scrollTo("detail.preview-player", anchor: .top)
                        }, evidenceIdentity: store.previewIdentity).id("detail.preview-player")
                        if studying {
                            DisclosureGroup {
                                player
                            } label: {
                                Label("Project overview", systemImage: "rectangle.stack")
                                    .font(.subheadline.weight(.medium)).frame(minHeight: 44)
                            }
                        } else {
                            player
                            identity(repo)
                        }
                        interestContext(repo)
                        sourceContext(repo)
                        if let handoff = repo.sections?.first(where: { $0.kind == "handoff" }) {
                            nextInvestigation(repo, section: handoff)
                        }
                        beforeYouClone(repo)
                        Button("Refresh sources") { Task { await store.load(address) } }.font(.caption.weight(.semibold)).frame(minHeight: 44)
                            .disabled(store.isRefreshing).accessibilityIdentifier("detail.refresh")
                        decisionActions(repo)
                    }
                }.padding(.horizontal, 20).padding(.bottom, 28).frame(maxWidth: 600).frame(maxWidth: .infinity)
            }
        }.background(Folio.paper).foregroundStyle(Folio.ink).navigationTitle("Project preview")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar(.visible, for: .navigationBar)
            .toolbarBackground(Folio.paper, for: .navigationBar)
            .toolbar { ToolbarItem(placement: .topBarTrailing) { if let repo = store.preview { BookmarkButton(repo: repo) } } }
            .onChange(of: sourceContext, initial: true) { _, _ in updateSourceBinding() }
            .onChange(of: sourceCopies.map(ObjectIdentifier.init), initial: true) { _, _ in updateSourceBinding() }
            .onChange(of: validSourceOrigin) { _, _ in updateSourceBinding() }
            .onChange(of: walkthroughActive, initial: true) { _, active in store.setWalkthroughActive(active) }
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
    private func presentEvidence(repo: RepoPreview, admission: SourceEvidenceAdmission?, selectedID: String? = nil, metric: Metric? = nil, metricIndex: Int = 0) {
        guard store.mayPresentEvidence(repo, admission: admission) else { return }
        evidence = EvidencePresentation(repo: repo, selectedID: selectedID, metric: metric, metricIndex: metricIndex,
                                        paidPresentationToken: repo.isWalkthrough ? store.walkthroughPresentationToken : nil, sourceAdmission: admission)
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
                Text(repo.kindTitle).font(.caption2).foregroundStyle(Folio.secondary).padding(.horizontal, 9).padding(.vertical, 6).overlay(Capsule().stroke(Folio.rule))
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
    private func sourceContext(_ repo: RepoPreview) -> some View {
        let admission = store.evidenceAdmission
        return VStack(alignment: .leading, spacing: 14) {
            HStack {
                Text("Sources").font(Folio.serif(24))
                Spacer(minLength: 4)
                Button("View all") { presentEvidence(repo: repo, admission: admission) }.font(.caption).foregroundStyle(Folio.accentText).frame(minHeight: 44).accessibilityIdentifier("detail.sources")
            }
            if repo.evidenceEntries.isEmpty {
                Text("Only GitHub metadata is available for this preview.").font(.footnote).foregroundStyle(Folio.secondary)
            } else {
                VStack(spacing: 0) {
                    ForEach(Array(repo.evidenceEntries.prefix(4).enumerated()), id: \.element.id) { index, entry in
                        Button { presentEvidence(repo: repo, admission: admission, selectedID: entry.id) } label: {
                            HStack(alignment: .center, spacing: 10) {
                                Image(systemName: "link").foregroundStyle(Folio.accentText).frame(width: 30, height: 30).background(Folio.accentLight, in: RoundedRectangle(cornerRadius: 8))
                                VStack(alignment: .leading, spacing: 5) {
                                    Text(entry.claim.label).font(.caption.weight(.semibold)).foregroundStyle(Folio.ink)
                                    Text(entry.claim.source.ref).font(.system(.caption2, design: .monospaced)).foregroundStyle(Folio.secondary)
                                }.frame(maxWidth: .infinity, alignment: .leading)
                                Image(systemName: "arrow.right").font(.caption2).foregroundStyle(Folio.secondary)
                            }.padding(12).contentShape(Rectangle())
                        }.buttonStyle(.plain).accessibilityIdentifier("claim.\(entry.claim.label)")
                        if index < min(3, repo.evidenceEntries.count - 1) { Rectangle().fill(Folio.rule).frame(height: 0.5) }
                    }
                }.background(Folio.surface, in: RoundedRectangle(cornerRadius: 4)).overlay(RoundedRectangle(cornerRadius: 4).stroke(Folio.rule))
                if repo.evidenceEntries.count > 4 {
                    Button("Explore all \(repo.evidenceEntries.count) source claims →") { presentEvidence(repo: repo, admission: admission) }.font(.caption).foregroundStyle(Folio.accentText).frame(minHeight: 44)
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
        let notes = repo.coverageNotes
        return VStack(alignment: .leading, spacing: 14) {
            Text("Before you clone").font(.subheadline.weight(.semibold)).accessibilityIdentifier("detail.before-clone")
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
            VStack(alignment: .leading, spacing: 10) {
                setupFact("Declared setup", repo.setupSummary ?? "No setup information was found in the inspected sources.")
                    .accessibilityIdentifier("setup.summary")
                setupFact("Setup source", repo.setupSource?.ref ?? "No setup file was cited.")
            }
            if let setupEntry {
                Button("Inspect setup sources →") {
                    presentEvidence(repo: repo, admission: admission, selectedID: setupEntry.id)
                }.font(.caption).foregroundStyle(Folio.accentText).frame(minHeight: 44)
            }
            ForEach(Array(notes.enumerated()), id: \.offset) { _, note in
                Label { Text(note).font(.caption).fixedSize(horizontal: false, vertical: true) } icon: { Image(systemName: "info.circle") }.foregroundStyle(Folio.secondary).padding(12).frame(maxWidth: .infinity, alignment: .leading).background(Folio.surface, in: RoundedRectangle(cornerRadius: 8))
            }
            Label("Code inspection does not confirm that the project runs successfully. Check the current repository and its setup instructions.", systemImage: "info.circle").font(.caption2).foregroundStyle(Folio.secondary).fixedSize(horizontal: false, vertical: true)
            if !(repo.metrics ?? []).isEmpty {
                DisclosureGroup("Repository notes") {
                    ForEach(Array((repo.metrics ?? []).enumerated()), id: \.offset) { index, metric in
                        Button { presentEvidence(repo: repo, admission: admission, metric: metric, metricIndex: index) } label: {
                            HStack { Text(metric.label); Spacer(); Text(metric.value); Image(systemName: "info.circle") }.font(.caption).padding(.vertical, 9)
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
            Button { preferences.toggleSaved(repo) } label: { Label(preferences.isSaved(repo) ? "Saved for later" : "Save for later", systemImage: preferences.isSaved(repo) ? "bookmark.fill" : "bookmark").frame(maxWidth: .infinity) }.buttonStyle(FolioButtonStyle(secondary: true)).accessibilityIdentifier("detail.save")
            Button { if let onSkip { onSkip() } else { dismiss() } } label: {
                Label("Skip this project", systemImage: "arrow.right")
                    .frame(maxWidth: .infinity, minHeight: 44)
                    .contentShape(Rectangle())
            }.font(.caption).foregroundStyle(Folio.accentText).accessibilityIdentifier("detail.skip")
        }
    }
}
