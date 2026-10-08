import SwiftUI
import SwiftData
import GrokboxCore

struct SendersView: View {
    let account: MailAccount
    let state: AppState

    @Environment(\.modelContext) private var modelContext
    @Environment(\.openURL) private var openURL
    @Query private var profiles: [SenderProfile]
    @Query private var rules: [SenderRule]

    @State private var verdictFilter: Verdict?
    @State private var searchText = ""
    @State private var messageLimit = 5_000
    @State private var sortOrder = [KeyPathComparator(\SenderAssessment.score, order: .reverse)]
    @State private var drillDown: SenderProfile?
    @State private var categoryFilter: SenderFilter?
    @State private var unsubscribeOutcome: (sender: String, outcome: UnsubscribeService.Outcome)?
    @State private var showingOutcome = false
    @State private var showingUnsubscribeChecklist = false
    @State private var showingContacts = false
    @State private var folderPickerAddress: String?

    init(account: MailAccount, state: AppState) {
        self.account = account
        self.state = state
        let id = account.id
        _profiles = Query(filter: #Predicate<SenderProfile> { $0.accountID == id })
    }

    private var ruleMap: [String: RuleDecision] {
        Dictionary(rules.map { ($0.address, $0.decision) }, uniquingKeysWith: { a, _ in a })
    }

    /// Precomputed by the engine at index time; a few hundred rows, not 40,000 messages.
    private var assessments: [SenderAssessment] { profiles.map { $0.assessment(taxonomy: taxonomy) } }

    private var taxonomy: CategoryTaxonomy { state.categories.taxonomy }

    private var profileByAddress: [String: SenderProfile] {
        Dictionary(profiles.map { ($0.address, $0) }, uniquingKeysWith: { a, _ in a })
    }

    /// `byAddress` is passed in so it is built once per render, not once per sender.
    private func visible(_ byAddress: [String: SenderProfile]) -> [SenderAssessment] {
        let taxonomy = self.taxonomy
        return assessments.filter { assessment in
            if let verdictFilter, assessment.verdict != verdictFilter { return false }
            if let categoryFilter, let profile = byAddress[assessment.cluster.address],
               !categoryFilter.matches(profile, taxonomy: taxonomy) { return false }
            guard !searchText.isEmpty else { return true }
            return assessment.cluster.address.localizedCaseInsensitiveContains(searchText)
                || assessment.cluster.displayName.localizedCaseInsensitiveContains(searchText)
        }
        .sorted(using: sortOrder)
    }

    var body: some View {
        VStack(spacing: 0) {
            indexBar
            Divider()
            if assessments.isEmpty {
                ContentUnavailableView("Nothing indexed yet", systemImage: "envelope.badge.person.crop",
                                       description: Text("Press Index to see who is actually filling this mailbox."))
            } else {
                summaryStrip
                Divider()
                categoryStrip
                Divider()
                table(profileByAddress)
            }
        }
        .navigationTitle(account.displayName)
        .searchable(text: $searchText, prompt: "Filter senders")
        .toolbar {
            ToolbarItem {
                Button("Contacts…") { showingContacts = true }
                    .help("Who you have actually written to, ranked by how often")
            }
            ToolbarItem {
                Button("Unsubscribe list…") { showingUnsubscribeChecklist = true }
                    .help("Review and export senders recommended for unsubscribe & sweep")
            }
        }
        .sheet(item: $drillDown) { profile in
            SenderMessagesSheet(profile: profile, account: account, state: state)
        }
        .sheet(isPresented: $showingUnsubscribeChecklist) {
            UnsubscribeChecklistView(account: account)
        }
        .sheet(isPresented: $showingContacts) {
            ContactsView()
        }
        .sheet(isPresented: Binding(get: { folderPickerAddress != nil }, set: { if !$0 { folderPickerAddress = nil } })) {
            if let folderPickerAddress {
                FolderPickerSheet(address: folderPickerAddress, account: account)
            }
        }
        .alert("Unsubscribe", isPresented: $showingOutcome, presenting: unsubscribeOutcome) { item in
            if case .openInBrowser(let url) = item.outcome {
                Button("Open link") { openURL(url) }
            }
            Button("OK", role: .cancel) { }
        } message: { item in
            Text(describe(item.outcome, sender: item.sender))
        }
    }

    private var indexBar: some View {
        HStack(spacing: 12) {
            // Index and Depth stay mounted and disabled while indexing, so
            // VoiceOver focus survives pressing Index (GB-037).
            Group {
                Button {
                    state.engine.index(account: account, messageLimit: messageLimit)
                } label: {
                    Label("Index", systemImage: "arrow.clockwise")
                }
                .disabled(state.isBusy)
                .accessibilityIdentifier("indexButton")

                Picker("Depth", selection: $messageLimit) {
                    Text("Last 1,000").tag(1_000)
                    Text("Last 5,000").tag(5_000)
                    Text("Last 25,000").tag(25_000)
                    Text("Everything").tag(1_000_000)
                }
                .labelsHidden().frame(width: 130)
                .disabled(state.isBusy)
            }

            EngineStatusBar(label: state.engine.phase.label, fraction: state.engine.phase.fraction,
                            isRunning: state.engine.phase.isRunning,
                            isFailed: { if case .failed = state.engine.phase { true } else { false } }(),
                            onStop: { state.stop() })
            Label("Index is read-only", systemImage: "lock")
                .font(.caption).foregroundStyle(.secondary)
                .help("Indexing opens mailboxes with IMAP EXAMINE, which the server enforces as read-only.")
        }
        .padding(.horizontal, 16).padding(.vertical, 10)
    }

    private var summaryStrip: some View {
        HStack(spacing: 0) {
            ForEach(Verdict.allCases, id: \.self) { verdict in
                let matching = assessments.filter { $0.verdict == verdict }
                let count = matching.reduce(0) { $0 + $1.cluster.messageCount }
                Button {
                    verdictFilter = (verdictFilter == verdict) ? nil : verdict
                } label: {
                    VStack(alignment: .leading, spacing: 3) {
                        // Uppercased on screen only; VoiceOver spells out an
                        // all-caps string letter by letter (GB-041).
                        Text(verdict.label).textCase(.uppercase).font(.caption2.weight(.semibold)).foregroundStyle(.secondary)
                        Text(count.formatted()).font(.title2.monospacedDigit())
                        Text("\(matching.count) senders").font(.caption).foregroundStyle(.secondary)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(12)
                    .background(verdictFilter == verdict ? Color.accentColor.opacity(0.12) : .clear)
                    .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(Color.accentColor, lineWidth: verdictFilter == verdict ? 2 : 0))
                }
                .buttonStyle(.plain)
                .help(verdict.explanation)
                .accessibilityElement(children: .ignore)
                .accessibilityLabel("\(verdict.label), \(count.formatted()) messages from \(matching.count) senders")
                .accessibilityValue(verdictFilter == verdict ? "Filter on" : "Filter off")
                .accessibilityAddTraits(verdictFilter == verdict ? [.isButton, .isSelected] : .isButton)
                .accessibilityHint("Filters the sender list")
            }
        }
    }

    /// What kinds of mail fill this mailbox, and where each kind goes. Not sure comes first,
    /// then the user's own categories, then the built-in kinds.
    private var categoryStrip: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 6) {
                ForEach(SenderFilter.chips(for: profiles, taxonomy: taxonomy), id: \.filter) { chip in
                    let name = chipName(chip.filter)
                    let isOn = categoryFilter == chip.filter
                    Button {
                        categoryFilter = isOn ? nil : chip.filter
                    } label: {
                        HStack(spacing: 5) {
                            Image(systemName: chipIcon(chip.filter)).font(.caption).accessibilityHidden(true)
                            Text(name).font(.caption.weight(.medium))
                            Text("\(chip.senders) · \(chip.messages.formatted())").font(.caption).foregroundStyle(.secondary)
                        }
                        .padding(.horizontal, 9).padding(.vertical, 5)
                        .background(isOn ? Color.accentColor.opacity(0.15) : Color.secondary.opacity(0.08), in: Capsule())
                        .overlay {
                            if chip.filter == .notSureWhichCategory {
                                Capsule().strokeBorder(Color.secondary.opacity(0.6), style: StrokeStyle(lineWidth: 1, dash: [4, 3]))
                            }
                        }
                    }
                    .buttonStyle(.plain)
                    .help(chipHelp(chip.filter, senders: chip.senders, messages: chip.messages))
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel("\(name), \(chip.senders) senders, \(chip.messages.formatted()) messages")
                    .accessibilityValue(isOn ? "Filter on" : "Filter off")
                    .accessibilityAddTraits(isOn ? [.isButton, .isSelected] : .isButton)
                    .accessibilityIdentifier("senderChip-\(name)")
                }
            }
            .padding(.horizontal, 16).padding(.vertical, 8)
        }
    }

    private func chipName(_ filter: SenderFilter) -> String {
        switch filter {
        case .notSureWhichCategory: "Not sure"
        case .userCategory(let key): taxonomy.category(for: key)?.label ?? key
        case .builtIn(let category): category.label
        }
    }

    private func chipIcon(_ filter: SenderFilter) -> String {
        switch filter {
        case .notSureWhichCategory: "questionmark.circle"
        case .userCategory: "folder"
        case .builtIn(let category): category.icon
        }
    }

    private func chipHelp(_ filter: SenderFilter, senders: Int, messages: Int) -> String {
        switch filter {
        case .notSureWhichCategory: "\(senders) senders the model could not place in one of your categories"
        case .userCategory(let key): "\(senders) senders, \(messages) messages → Grokbox/\(taxonomy.category(for: key)?.label ?? key)"
        case .builtIn(let category): "\(senders) senders, \(messages) messages → \(category.folderName)"
        }
    }

    private func table(_ profileByAddress: [String: SenderProfile]) -> some View {
        Table(visible(profileByAddress), sortOrder: $sortOrder) {
            TableColumn("Sender", value: \.cluster.displayName) { a in
                Button {
                    drillDown = profileByAddress[a.cluster.address]
                } label: {
                    VStack(alignment: .leading, spacing: 1) {
                        Text(a.cluster.displayName).lineLimit(1)
                        Text(a.cluster.address).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help("Show this sender's messages")
            }
            .width(min: 200, ideal: 260)

            TableColumn("Msgs", value: \.cluster.messageCount) { a in
                Text(a.cluster.messageCount.formatted()).monospacedDigit()
            }
            .width(60)

            TableColumn("Inbox", value: \.cluster.uids.count) { a in
                Text(a.cluster.pendingUIDs.count.formatted()).monospacedDigit().foregroundStyle(.secondary)
            }
            .width(55)

            TableColumn("Unread", value: \.cluster.unreadRatio) { a in
                Text("\(Int(a.cluster.unreadRatio * 100))%").monospacedDigit()
            }
            .width(60)

            TableColumn("Type", value: \.cluster.category.rawValue) { a in
                let profile = profileByAddress[a.cluster.address]
                HStack(spacing: 4) {
                    Image(systemName: a.cluster.category.icon).font(.caption).foregroundStyle(.secondary).accessibilityHidden(true)
                    Text(a.cluster.category.label).font(.caption)
                    if profile?.categoryFromModel == true {
                        Image(systemName: "sparkle").font(.caption2).foregroundStyle(.secondary).help("Placed by the local model")
                            .accessibilityLabel("Placed by the local model")
                    }
                }
                .help(profile?.categoryEvidence ?? "")
            }
            .width(120)

            TableColumn("Filed as", value: \.cluster.filedAsSortKey) { a in
                filedAs(profileByAddress[a.cluster.address])
            }
            .width(min: 110, ideal: 150)

            TableColumn("What to do", value: \.cluster.address) { a in
                if let profile = profileByAddress[a.cluster.address] {
                    VStack(alignment: .leading, spacing: 1) {
                        Text(profile.recommendation.label).font(.caption.weight(.semibold))
                            .foregroundStyle(color(for: profile.recommendation))
                        Text(profile.recommendationReason).font(.caption2).foregroundStyle(.secondary).lineLimit(1)
                    }
                    .help(profile.recommendationReason)
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel("\(profile.recommendation.label). \(profile.recommendationReason)")
                }
            }
            .width(min: 150, ideal: 190)

            TableColumn("Verdict", value: \.score) { a in
                HStack(spacing: 4) {
                    Text(a.verdict.label)
                    if let rule = ruleMap[a.cluster.address] {
                        Image(systemName: rule == .sweep ? "wind" : "pin.fill")
                            .font(.caption2)
                            .help(rule.label)
                            .accessibilityLabel("Rule: \(rule.label)")
                    }
                }
                .font(.caption.weight(.medium))
                .padding(.horizontal, 7).padding(.vertical, 2)
                .background(.quaternary, in: Capsule())
            }
            .width(90)

            TableColumn("Why") { a in
                Text(a.reasons.joined(separator: " · ")).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                    .help(a.reasons.joined(separator: "\n"))
            }
            .width(min: 160, ideal: 240)

            TableColumn("") { a in
                HStack(spacing: 6) {
                    Menu {
                        Button("Always sweep") { RuleStore.approveSweep(a.cluster, policy: state.policy, in: modelContext) }
                        Button("Always keep") { RuleStore.set(.keep, for: a.cluster.address, in: modelContext) }
                        Divider()
                        Section("Where this sender's mail goes") {
                            Button("Follow my policy") { RuleStore.setDisposition(nil, for: a.cluster.address, in: modelContext) }
                            ForEach(CleanupPolicy.Disposition.allCases) { d in
                                Button("Always \(d.label.lowercased())") { RuleStore.setDisposition(d, for: a.cluster.address, in: modelContext) }
                            }
                            Button("Choose folder…") { folderPickerAddress = a.cluster.address }
                        }
                        if a.cluster.hasUnsubscribeLink {
                            Section("Unsubscribing") {
                                Button("Never unsubscribe from this sender") { RuleStore.setAutoUnsubscribe(false, for: a.cluster.address, in: modelContext) }
                                Button("Unsubscribe when sweeping") { RuleStore.setAutoUnsubscribe(true, for: a.cluster.address, in: modelContext) }
                            }
                        }
                        if ruleMap[a.cluster.address] != nil {
                            Divider()
                            Button("Clear rule") { RuleStore.clear(for: a.cluster.address, in: modelContext) }
                        }
                    } label: {
                        Image(systemName: "slider.horizontal.3")
                    }
                    .menuStyle(.borderlessButton).frame(width: 28)
                    .help("Rules for this sender")
                    .accessibilityLabel("Rules for \(a.cluster.displayName)")

                    if a.cluster.hasUnsubscribeLink {
                        Button(a.cluster.supportsOneClickUnsubscribe ? "Unsubscribe" : "Unsub link") {
                            Task {
                                let outcome = await UnsubscribeService.unsubscribe(from: a.cluster)
                                unsubscribeOutcome = (a.cluster.displayName, outcome)
                                showingOutcome = true
                            }
                        }
                        .controlSize(.small)
                        .help(a.cluster.supportsOneClickUnsubscribe
                              ? "Sends a one-click unsubscribe (RFC 8058) to this sender's server."
                              : "Opens the sender's unsubscribe page in your browser.")
                    }
                }
            }
            .width(170)
        }
        .tableStyle(.inset)
        .accessibilityIdentifier("sendersTable")
    }

    /// "Filed as Finance (82%)", "Not sure which category", or nothing when no category applies.
    @ViewBuilder
    private func filedAs(_ profile: SenderProfile?) -> some View {
        if let profile, let own = taxonomy.category(for: profile.userCategoryKey) {
            let percent = profile.userCategoryPercent.map { " (\($0)%)" } ?? ""
            HStack(spacing: 4) {
                Image(systemName: "folder").font(.caption).foregroundStyle(.secondary).accessibilityHidden(true)
                Text("\(own.label)\(percent)").font(.caption).lineLimit(1)
            }
            .help(UserCategoryEvidence.reason(in: profile.userCategoryEvidence).map { "\($0). Filed as \(own.label)." } ?? "Filed as \(own.label).")
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("Filed as \(own.label)\(percent)")
        } else if let profile, profile.isUnsureWhichCategory(taxonomy: taxonomy) {
            HStack(spacing: 4) {
                Image(systemName: "questionmark.circle").font(.caption).accessibilityHidden(true)
                Text("Not sure which category").font(.caption).lineLimit(1)
            }
            .foregroundStyle(.secondary)
            .help("Grokbox isn't sure which category fits.")
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("Not sure which category")
        } else {
            Text("—").font(.caption).foregroundStyle(.tertiary).accessibilityLabel("Not filed in one of your categories")
        }
    }

    private func color(for recommendation: Recommendation) -> Color {
        switch recommendation {
        case .unsubscribeAndSweep: .red
        case .muteNotifications: .orange
        case .fileAutomatically: .blue
        case .keep: .green
        case .review: .secondary
        }
    }

    private func describe(_ outcome: UnsubscribeService.Outcome, sender: String) -> String {
        switch outcome {
        case .unsubscribed: "\(sender) acknowledged the unsubscribe. Their mail may take a few days to stop."
        case .openInBrowser: "\(sender) does not support one-click unsubscribe. Open their page to finish."
        case .requiresEmail(let mailto): "\(sender) only offers unsubscribe by email (\(mailto)). Grokbox does not send mail — do it from your mail app."
        case .failed(let message): "Could not unsubscribe from \(sender): \(message)"
        }
    }
}

private extension SenderCluster {
    /// Sorts the "Filed as" column by the user's category name; unsorted senders last-ish (empty sorts first ascending).
    var filedAsSortKey: String { userCategory?.label ?? "" }
}
