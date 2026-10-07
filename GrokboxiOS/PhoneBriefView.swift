import SwiftUI
import SwiftData
import GrokboxCore

struct PhoneBriefView: View {
    let accounts: [MailAccount]
    @Environment(AppState.self) private var state
    @Environment(\.modelContext) private var modelContext
    @Query private var classified: [MessageHeader]
    @Query private var contacts: [ContactedAddress]
    @State private var tick = Date()
    @State private var showWorthKnowing = false
    @State private var searchText = ""
    @State private var toast: Toast?
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    /// A line above the tab bar: what a Not sure answer did, with Undo; or why it did not save.
    private struct Toast: Identifiable {
        let id = UUID()
        let text: String
        var receipt: NotSureDecision.Receipt?
        var isError = false
    }

    init(accounts: [MailAccount]) {
        self.accounts = accounts
        _classified = Query(filter: #Predicate<MessageHeader> { $0.briefRank > 0 && $0.isSweptLocally == false && $0.isInInbox == true },
                            sort: \MessageHeader.receivedAt, order: .reverse)
    }

    private var accountIDs: Set<UUID> { Set(accounts.map(\.id)) }

    private var searched: [MessageHeader] {
        let scoped = classified.filter { accountIDs.contains($0.accountID) }
        guard !searchText.isEmpty else { return scoped }
        return scoped.filter { message in
            message.subject.localizedCaseInsensitiveContains(searchText)
                || message.senderName.localizedCaseInsensitiveContains(searchText)
                || message.senderAddress.localizedCaseInsensitiveContains(searchText)
                || (message.summary?.localizedCaseInsensitiveContains(searchText) ?? false)
        }
    }

    private var ranked: [BriefItem] {
        let counts = Dictionary(contacts.map { ($0.address, $0.timesContacted) }, uniquingKeysWith: { a, _ in a })
        return BriefRanking.rank(searched, contactCounts: counts, now: tick)
    }
    private var needsYou: [BriefItem] { ranked.filter { $0.message.importance == .needsYou } }
    private var worthKnowing: [BriefItem] { ranked.filter { $0.message.importance == .worthKnowing } }
    /// Messages the model could not judge. Their own section; they take no Now slot.
    private var notSure: [BriefItem] { ranked.notSure }
    private var digest: InboxDigest? { DigestBuilder.latest(scopeKey: accounts.count == 1 ? accounts[0].id.uuidString : "all", in: modelContext) }

    var body: some View {
        List {
            Section {
                if let digest {
                    VStack(alignment: .leading, spacing: 6) {
                        Text(digest.headline).font(.headline)
                        Text(digest.narrative).font(.subheadline).foregroundStyle(.secondary)
                        Text(digest.generatedAt, format: .relative(presentation: .named)).font(.caption2).foregroundStyle(.tertiary)
                    }
                } else {
                    Text("Press Refresh for a plain-language summary of where things stand.").foregroundStyle(.secondary)
                }
                HStack {
                    Button {
                        Task { await state.readAll(accounts) }
                    } label: { Label("Read new mail", systemImage: "text.magnifyingglass") }
                    .disabled(state.model == nil || state.isBusy)
                    Spacer()
                    Button { state.refreshDigest(accounts); tick = Date() } label: { Label("Refresh", systemImage: "arrow.clockwise") }
                        .disabled(state.isBusy)
                }
                .buttonStyle(.bordered).controlSize(.small)
                if state.engine.phase.isRunning || state.maintainer.phase.isRunning {
                    PhoneStatusRow(label: state.engine.phase.isRunning ? state.engine.phase.label : state.maintainer.phase.label,
                                   fraction: state.engine.phase.fraction, isRunning: true, isFailed: false,
                                   onStop: { state.stop() })
                } else if case .failed(let why) = state.engine.phase {
                    PhoneStatusRow(label: why, fraction: nil, isRunning: false, isFailed: true)
                }
            } header: {
                Text(Date.now, format: .dateTime.weekday(.wide).month(.wide).day()).font(.title3.weight(.semibold)).textCase(nil)
            }

            Section("Now · start here, three things, then stop") {
                if needsYou.isEmpty { Text("Nothing needs you right now.").foregroundStyle(.secondary) }
                ForEach(needsYou.prefix(3)) { row($0, accent: .orange) }
            }
            if needsYou.count > 3 {
                Section("Then · \(needsYou.count - 3) more") {
                    ForEach(needsYou.dropFirst(3)) { row($0, accent: .secondary) }
                }
            }
            if !notSure.isEmpty {
                Section {
                    ForEach(notSure) { notSureRow($0) }
                } header: {
                    Text("Not sure · \(notSure.count) — Grokbox couldn't decide").accessibilityIdentifier("notSureSection")
                } footer: {
                    Text("Nothing here is swept or filed.")
                }
            }
            if !worthKnowing.isEmpty {
                Section {
                    DisclosureGroup(isExpanded: $showWorthKnowing) {
                        ForEach(worthKnowing) { row($0, accent: .secondary) }
                    } label: {
                        Text("Worth knowing · \(worthKnowing.count) — nothing required of you")
                    }
                }
            }
        }
        .listStyle(.insetGrouped)
        .safeAreaInset(edge: .bottom) {
            if let toast { toastBar(toast) }
        }
        .animation(.default, value: toast?.id)
        .searchable(text: $searchText, prompt: "Search subject or sender")
        .navigationTitle("Brief")
        .navigationBarTitleDisplayMode(.inline)
        .refreshable { await state.readAll(accounts); state.refreshDigest(accounts); tick = Date() }
        .onChange(of: state.engine.phase) { tick = Date() }
        .onChange(of: state.executor.phase) { tick = Date() }
    }

    private func row(_ item: BriefItem, accent: Color) -> some View {
        let m = item.message
        return VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 6) {
                if m.isUnread { Circle().fill(accent).frame(width: 7, height: 7).accessibilityLabel("Unread") }
                Text(m.senderName.isEmpty ? m.senderAddress : m.senderName).font(.headline).lineLimit(1)
                Spacer()
                Text(m.receivedAt, format: .relative(presentation: .named)).font(.caption).foregroundStyle(.secondary)
            }
            Text(m.subject).font(.subheadline).lineLimit(1)
            if let summary = m.summary { Text(summary).font(.footnote).foregroundStyle(.secondary).lineLimit(3) }
            HStack(spacing: 6) {
                if let due = item.result.dueLabel { chip(due, item.result.isOverdue ? .red : .orange) }
                if m.actionType != .none { chip(m.actionType.label, .secondary) }
                if m.isQuick { chip("2 min", .green) }
                if !item.others.isEmpty { chip("\(item.thread.count) in thread", .secondary) }
                if accounts.count > 1, let a = accounts.first(where: { $0.id == m.accountID }) { chip(a.displayName, .secondary) }
            }
        }
        .padding(.vertical, 2)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(BriefRanking.spokenSummary(item))
        .accessibilityIdentifier("briefRow")
        .swipeActions(edge: .trailing) {
            Button {
                guard let account = accounts.first(where: { $0.id == m.accountID }) else { return }
                let thread = item.thread
                Task { await state.executor.sweep(thread, in: account) }
            } label: { Label("Done", systemImage: "archivebox") }
            .tint(.green)
        }
        .swipeActions(edge: .leading) {
            Button { snooze(item.thread, days: 1) } label: { Label("Tomorrow", systemImage: "clock") }.tint(.indigo)
            Button { snooze(item.thread, days: 7) } label: { Label("Next week", systemImage: "calendar") }.tint(.blue)
        }
    }

    /// Grey and dashed, never orange. The text is one VoiceOver element that reads the reason;
    /// the two answers are separate buttons after it.
    private func notSureRow(_ item: BriefItem) -> some View {
        let m = item.message
        let who = m.senderName.isEmpty ? m.senderAddress : m.senderName
        return VStack(alignment: .leading, spacing: 8) {
            VStack(alignment: .leading, spacing: 4) {
                // At the accessibility sizes the name and the time, and the chips, stack instead of squeezing each other.
                let stacked = dynamicTypeSize.isAccessibilitySize
                let when = Text(m.receivedAt, format: .relative(presentation: .named)).font(.caption).foregroundStyle(.secondary)
                if stacked {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(who).font(.headline).lineLimit(3)
                        when
                    }
                } else {
                    HStack(spacing: 6) {
                        if m.isUnread { Circle().fill(.secondary).frame(width: 7, height: 7).accessibilityHidden(true) }
                        Text(who).font(.headline).lineLimit(2)
                        Spacer()
                        when
                    }
                }
                Text(m.subject).font(.subheadline).lineLimit(2)
                if let summary = m.summary { Text(summary).font(.footnote).foregroundStyle(.secondary).lineLimit(3) }
                let chips = Group {
                    Label("Not sure", systemImage: "questionmark.circle").font(.caption2.weight(.medium))
                        .padding(.horizontal, 6).padding(.vertical, 2)
                        .overlay(Capsule().strokeBorder(Color.secondary.opacity(0.6), style: StrokeStyle(lineWidth: 1, dash: [3, 2])))
                        .foregroundStyle(.secondary)
                    if !item.others.isEmpty { chip("\(item.thread.count) in thread", .secondary) }
                    if accounts.count > 1, let a = accounts.first(where: { $0.id == m.accountID }) { chip(a.displayName, .secondary) }
                }
                if stacked {
                    VStack(alignment: .leading, spacing: 4) { chips }
                } else {
                    HStack(spacing: 6) { chips }
                }
                Text("Why here: " + NotSureReason.line(for: item)).font(.caption).foregroundStyle(.secondary)
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(BriefRanking.spokenSummary(item))
            .accessibilityIdentifier("notSureRow")

            // Stacked at the accessibility sizes: side by side, "Needs me" would wrap letter by letter.
            if dynamicTypeSize.isAccessibilitySize {
                VStack(spacing: 8) { answerButtons(item, who: who) }
            } else {
                HStack(spacing: 10) { answerButtons(item, who: who) }
            }
        }
        .padding(.vertical, 4)
        .padding(.leading, 10)
        .overlay(alignment: .leading) {
            VerticalLine().stroke(Color.secondary.opacity(0.7), style: StrokeStyle(lineWidth: 3, dash: [4, 3])).frame(width: 3)
                .accessibilityHidden(true)
        }
    }

    @ViewBuilder
    private func answerButtons(_ item: BriefItem, who: String) -> some View {
        Button { decide(.needsMe, item) } label: {
            answerLabel("Needs me", symbol: "checkmark")
        }
        .buttonStyle(.bordered).buttonBorderShape(dynamicTypeSize.isAccessibilitySize ? .roundedRectangle(radius: 16) : .capsule).tint(.orange)
        .accessibilityLabel("Needs me: \(item.message.subject) from \(who)")
        .accessibilityIdentifier("needsMe")
        Button { decide(.notForMe, item) } label: {
            answerLabel("Not for me", symbol: "xmark")
        }
        .buttonStyle(.bordered).buttonBorderShape(dynamicTypeSize.isAccessibilitySize ? .roundedRectangle(radius: 16) : .capsule).tint(.secondary)
        .accessibilityLabel("Not for me: \(item.message.subject) from \(who)")
        .accessibilityIdentifier("notForMe")
    }

    /// The icon goes at the accessibility sizes: with it, the title no longer fits the button.
    @ViewBuilder
    private func answerLabel(_ title: String, symbol: String) -> some View {
        if dynamicTypeSize.isAccessibilitySize {
            Text(title).multilineTextAlignment(.center).frame(maxWidth: .infinity)
        } else {
            Label(title, systemImage: symbol).frame(maxWidth: .infinity)
        }
    }

    private func decide(_ choice: NotSureChoice, _ item: BriefItem) {
        let who = item.message.senderName.isEmpty ? item.message.senderAddress : item.message.senderName
        do {
            guard let receipt = try NotSureDecision.apply(choice, to: item.thread, in: modelContext) else { return }
            tick = Date()
            let inNow = needsYou.prefix(3).contains { shown in shown.thread.contains { m in item.thread.contains { $0 === m } } }
            let text = NotSureDecision.confirmation(choice, who: who, movedToNow: inNow)
            toast = Toast(text: text, receipt: receipt)
            UIAccessibility.post(notification: .announcement, argument: text)
        } catch {
            toast = Toast(text: NotSureDecision.saveFailure, isError: true)
            UIAccessibility.post(notification: .announcement, argument: NotSureDecision.saveFailure)
        }
    }

    private func toastBar(_ toast: Toast) -> some View {
        HStack(spacing: 12) {
            Image(systemName: toast.isError ? "exclamationmark.triangle.fill" : "checkmark.circle")
                .foregroundStyle(toast.isError ? .orange : .secondary).accessibilityHidden(true)
            Text(toast.text).font(.subheadline).accessibilityIdentifier("briefToast")
            Spacer(minLength: 4)
            if let receipt = toast.receipt {
                Button("Undo") {
                    do { try receipt.undo(in: modelContext); tick = Date(); self.toast = nil }
                    catch { self.toast = Toast(text: NotSureDecision.undoFailure, isError: true) }
                }
                .fontWeight(.semibold)
                .accessibilityLabel("Undo: \(toast.text)")
                .accessibilityIdentifier("briefUndo")
            }
        }
        .padding(.horizontal, 14).padding(.vertical, 12)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 12))
        .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(Color.secondary.opacity(0.25)))
        .padding(.horizontal, 12).padding(.bottom, 8)
        .task(id: toast.id) {
            // Long enough to read and to reach Undo.
            try? await Task.sleep(for: .seconds(12))
            if self.toast?.id == toast.id { self.toast = nil }
        }
    }

    private func chip(_ text: String, _ color: Color) -> some View {
        Text(text).font(.caption2.weight(.medium)).padding(.horizontal, 6).padding(.vertical, 2)
            .background(color.opacity(0.15), in: Capsule()).foregroundStyle(color == .secondary ? .secondary : color)
    }

    private func snooze(_ messages: [MessageHeader], days: Int) {
        var until = Calendar.current.date(byAdding: .day, value: days, to: .now) ?? .now
        var parts = Calendar.current.dateComponents([.year, .month, .day], from: until); parts.hour = 9
        until = Calendar.current.date(from: parts) ?? until
        for m in messages { m.snoozedUntil = until }
        try? modelContext.save(); tick = Date()
    }
}

/// One dashed line. A border stroked around a thin rectangle draws both long edges, and on a tall row
/// their dashes line up into what looks like a solid bar.
private struct VerticalLine: Shape {
    func path(in rect: CGRect) -> Path {
        Path { path in
            path.move(to: CGPoint(x: rect.midX, y: rect.minY))
            path.addLine(to: CGPoint(x: rect.midX, y: rect.maxY))
        }
    }
}
