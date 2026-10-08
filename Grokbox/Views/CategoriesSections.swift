import SwiftUI
import SwiftData
import GrokboxCore

/// Settings → the user's own sender categories, how sure Grokbox needs to be,
/// and sorting again. Plain Form, as designed: rows that open in place, pop-up
/// menus with words, no sliders and no percentages.
struct CategoriesSections: View {
    let state: AppState
    /// The accounts "Sort my senders again" runs over: the selected account, or all of them.
    let sortAccounts: [MailAccount]

    @Environment(\.modelContext) private var modelContext
    @State private var expanded: String?
    @State private var addingNew = false
    @State private var deletionNote: String?
    @State private var sortTask: Task<Void, Never>?

    static let bannerID = "resortFailedBanner"

    private var editor: CategoryEditor { state.categories }

    var body: some View {
        if case .failed(let message) = editor.resortState {
            Section {
                resortBanner(message)
            }
        }

        Section {
            if editor.categories.isEmpty && !addingNew {
                emptyState
            }
            ForEach(editor.categories) { category in
                CategoryRow(editor: editor, category: category, expanded: $expanded) { deleted in
                    deletionNote = "Senders filed under “\(deleted.label)” are unsorted now. Sort my senders again to place them in your other categories."
                }
            }
            if addingNew {
                NewCategoryRow(editor: editor) { addingNew = false }
            } else if editor.canAddMore && !editor.categories.isEmpty {
                Button { addingNew = true; expanded = nil } label: { Label("Add a category…", systemImage: "plus") }
                    .accessibilityIdentifier("addCategory")
            }
        } header: {
            HStack {
                Text("Your categories")
                Spacer()
                Text("\(editor.count) of \(editor.limit)").foregroundStyle(.secondary).monospacedDigit()
                    .accessibilityLabel("\(editor.count) of \(editor.limit) categories")
            }
        } footer: {
            VStack(alignment: .leading, spacing: 6) {
                if editor.leftOutSavedCategories { Text(CategoryEditor.leftOutNote).accessibilityIdentifier("leftOutNote") }
                if let deletionNote { Text(deletionNote).accessibilityIdentifier("deletionNote") }
                Text("Each category becomes a folder named Grokbox/<name>. Up to \(editor.limit).")
                Text(CategoryEditor.privacyNote)
            }
        }

        if !editor.starters.isEmpty {
            Section {
                ForEach(editor.starters, id: \.label) { starter in
                    HStack(spacing: 12) {
                        Image(systemName: "folder").foregroundStyle(.secondary).accessibilityHidden(true)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(starter.label).font(.headline)
                            Text(starter.description).font(.caption).foregroundStyle(.secondary)
                        }
                        Spacer()
                        Button("Add") { editor.commit(starter) }
                            .accessibilityLabel("Add \(starter.label)")
                        Button("Skip") { editor.skipStarter(starter) }
                            .accessibilityLabel("Skip \(starter.label)")
                    }
                    .controlSize(.small)
                    .accessibilityElement(children: .contain)
                }
            } header: {
                Text("Suggested starters")
            } footer: {
                Text("Add the ones you want and skip the rest. Nothing changes until you add one.")
            }
        }

        Section {
            sensitivityMenu(.needsYou, title: "Says “needs you” when", caption: "Lower means more things reach Now.")
            sensitivityMenu(.notAction, title: "Says “not action” when", caption: "Higher means more mail is set aside as nothing to do.")
            sensitivityMenu(.categoryFit, title: "Files a sender in one of your categories when",
                            caption: "Otherwise the sender shows as “Not sure which category”.")
        } header: {
            Text("How sure Grokbox needs to be")
        } footer: {
            Text("Anything between “needs you” and “not action” goes to Not sure. Grokbox never sweeps or files those by itself. The model's percentages are rough guesses, so these settings nudge it. They are not promises.")
        }

        Section {
            sortRow
        } header: {
            Text("Sorting")
        } footer: {
            Text("Runs the model over every sender again. It can take a while. It does not move any mail, and Sweep still asks first.")
        }
    }

    // MARK: - Pieces

    private var emptyState: some View {
        VStack(spacing: 8) {
            Image(systemName: "folder.badge.plus").font(.largeTitle).foregroundStyle(.secondary).accessibilityHidden(true)
            Text("No categories yet").font(.headline)
            Text("Grokbox already files mail into People, Receipts, Notifications, Newsletters and Promotions. Add your own for the senders you care about.")
                .font(.callout).foregroundStyle(.secondary).multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
            Button { addingNew = true } label: { Label("Add a category…", systemImage: "plus") }
                .accessibilityIdentifier("addCategory")
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 8)
        .accessibilityElement(children: .contain)
    }

    private func sensitivityMenu(_ setting: SensitivitySetting, title: String, caption: String) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Picker(title, selection: Binding(get: { editor.level(for: setting) }, set: { editor.setLevel($0, for: setting) })) {
                ForEach(Sensitivity.allCases) { level in Text(SensitivityTable.label(level, for: setting)).tag(level) }
            }
            .pickerStyle(.menu)
            Text(caption).font(.caption).foregroundStyle(.secondary)
        }
    }

    private var sortRow: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Button { sort() } label: { Label("Sort my senders again", systemImage: "arrow.clockwise") }
                    .disabled(editor.resortState.isRunning || editor.categories.isEmpty || state.isBusy || sortAccounts.isEmpty)
                    .accessibilityIdentifier("sortAgain")
                if editor.resortState.isRunning {
                    Button("Stop") { sortTask?.cancel() }.controlSize(.small)
                }
            }
            switch editor.resortState {
            case .running(let done, let total):
                HStack(spacing: 10) {
                    ProgressView(value: Double(done), total: Double(max(total, 1))).frame(width: 160)
                        .accessibilityLabel("Sorting senders")
                        .accessibilityValue("\(done) of \(total)")
                    Text(total == 0 ? "Sorting…" : "Sorting \(done) of \(total) senders").font(.callout).foregroundStyle(.secondary)
                }
            case .finished(let summary):
                Text(summary).font(.callout).foregroundStyle(.secondary).accessibilityIdentifier("sortSummary")
            case .idle, .failed:
                if editor.categories.isEmpty {
                    Text("Add a category first.").font(.callout).foregroundStyle(.secondary)
                }
            }
        }
    }

    private func resortBanner(_ message: String) -> some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(CategoryEditor.resortFailureTitle).font(.headline)
                Text(message).font(.callout)
            }
            Spacer()
            Button("Try again") { sort() }.controlSize(.small)
                .disabled(state.isBusy)
        }
        .accessibilityElement(children: .contain)
        .id(Self.bannerID)
        .accessibilityIdentifier(Self.bannerID)
        .listRowBackground(Color.orange.opacity(0.14))
    }

    private func sort() {
        guard !editor.resortState.isRunning else { return }
        let accounts = sortAccounts
        sortTask = Task {
            await editor.sortAgain(accounts: accounts, model: state.model, engine: state.engine, in: modelContext)
            if case .finished(let summary) = editor.resortState { AccessibilityNotification.Announcement(summary).post() }
            if case .failed(let message) = editor.resortState {
                AccessibilityNotification.Announcement("\(CategoryEditor.resortFailureTitle). \(message)").post()
            }
        }
    }
}

// MARK: - Rows

private struct CategoryRow: View {
    let editor: CategoryEditor
    let category: UserCategory
    @Binding var expanded: String?
    let onDeleted: (UserCategory) -> Void

    @State private var draft: CategoryDraft
    @State private var confirmingDelete = false

    init(editor: CategoryEditor, category: UserCategory, expanded: Binding<String?>, onDeleted: @escaping (UserCategory) -> Void) {
        self.editor = editor
        self.category = category
        self._expanded = expanded
        self.onDeleted = onDeleted
        self._draft = State(initialValue: CategoryDraft(category))
    }

    private var isExpanded: Bool { expanded == category.key }

    /// A button, not a `DisclosureGroup`: pressing a disclosure triangle through the
    /// accessibility API did nothing, so VoiceOver and Switch Control could not open the row.
    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Button {
                expanded = isExpanded ? nil : category.key
            } label: {
                HStack(spacing: 10) {
                    Image(systemName: "chevron.right").font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                        .rotationEffect(.degrees(isExpanded ? 90 : 0)).frame(width: 12)
                        .accessibilityHidden(true)
                    Image(systemName: "folder").foregroundStyle(.secondary).accessibilityHidden(true)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(category.label).font(.headline)
                        Text(category.description).font(.caption).foregroundStyle(.secondary).lineLimit(2)
                    }
                    Spacer()
                    if category.fileOutOfInbox {
                        Text("Out of inbox").font(.caption2.weight(.medium))
                            .padding(.horizontal, 6).padding(.vertical, 2)
                            .background(.quaternary, in: Capsule())
                    }
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("\(category.label). \(category.description)\(category.fileOutOfInbox ? ". Kept out of the inbox" : "")")
            .accessibilityValue(isExpanded ? "Expanded" : "Collapsed")
            .accessibilityHint("Shows the name, description and examples")
            .accessibilityIdentifier("categoryRow-\(category.key)")

            if isExpanded {
                VStack(alignment: .leading, spacing: 12) {
                    CategoryFields(draft: $draft, problem: editor.problem(for: draft), showsAllProblems: true)
                    Button("Delete “\(category.label)”…", role: .destructive) { confirmingDelete = true }
                        .controlSize(.small)
                        .accessibilityIdentifier("deleteCategory")
                }
                .padding(.top, 10).padding(.bottom, 6)
            }
        }
        // Saves when the draft is valid, a moment after typing stops, and once more when the
        // row goes away so the last edit is not lost. An invalid draft is never saved: the
        // error under the field says why, and the saved category stays.
        .task(id: draft) {
            try? await Task.sleep(for: .milliseconds(600))
            guard !Task.isCancelled else { return }
            editor.commitEdit(draft)
        }
        .onDisappear { editor.commitEdit(draft) }
        .confirmationDialog("Delete “\(category.label)”?", isPresented: $confirmingDelete, titleVisibility: .visible) {
            Button("Delete “\(category.label)”", role: .destructive) {
                editor.delete(key: category.key)
                onDeleted(category)
            }
            Button("Cancel", role: .cancel) { }
        } message: {
            Text("Senders filed under it become unsorted. No mail is moved or deleted.")
        }
    }
}

private struct NewCategoryRow: View {
    let editor: CategoryEditor
    let onFinish: () -> Void

    @State private var draft = CategoryDraft()
    @State private var attempted = false

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("New category").font(.headline)
            CategoryFields(draft: $draft, problem: editor.problem(for: draft), showsAllProblems: attempted)
            HStack {
                Spacer()
                Button("Cancel", role: .cancel) { onFinish() }
                    .keyboardShortcut(.cancelAction)
                    .accessibilityIdentifier("cancelNewCategory")
                Button("Add category") {
                    attempted = true
                    if editor.commit(draft) == nil { onFinish() }
                }
                .buttonStyle(.borderedProminent)
                .accessibilityIdentifier("confirmNewCategory")
            }
        }
        .padding(.vertical, 6)
        .accessibilityElement(children: .contain)
    }
}

/// The fields of one category. The name's error shows as soon as a name is typed;
/// the others wait until `showsAllProblems`, so a blank form is not red.
private struct CategoryFields: View {
    @Binding var draft: CategoryDraft
    let problem: CategoryProblem?
    let showsAllProblems: Bool

    private static let maxExamples = CategoryTaxonomy.Limits.maxExamples

    private func message(for field: CategoryField) -> String? {
        guard let problem, problem.field == field else { return nil }
        if field == .name, draft.label.trimmingCharacters(in: .whitespaces).isEmpty, !showsAllProblems { return nil }
        if field != .name, !showsAllProblems { return nil }
        return problem.message
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            FieldRow("Name") {
                VStack(alignment: .leading, spacing: 4) {
                    TextField("Name", text: $draft.label, prompt: Text("Finance"))
                        .labelsHidden().multilineTextAlignment(.leading)
                        .textFieldStyle(.roundedBorder)
                        .accessibilityIdentifier("categoryName")
                    Text("Folder: Grokbox/\(draft.label.trimmingCharacters(in: .whitespaces))").font(.caption).foregroundStyle(.secondary)
                    errorText(message(for: .name))
                }
            }
            FieldRow("What it covers") {
                VStack(alignment: .leading, spacing: 4) {
                    TextField("What it covers", text: $draft.description, prompt: Text("Hotels and flights for work trips"), axis: .vertical)
                        .labelsHidden().multilineTextAlignment(.leading)
                        .textFieldStyle(.roundedBorder)
                        .lineLimit(1...3)
                        .accessibilityIdentifier("categoryCovers")
                    Text("One sentence. This is what the model reads.").font(.caption).foregroundStyle(.secondary)
                    errorText(message(for: .covers))
                }
            }
            FieldRow("Examples (\(draft.examples.count) of \(Self.maxExamples))") {
                VStack(alignment: .leading, spacing: 6) {
                    ForEach(draft.examples.indices, id: \.self) { index in
                        HStack {
                            TextField("Example \(index + 1)", text: $draft.examples[index])
                                .labelsHidden().multilineTextAlignment(.leading)
                                .textFieldStyle(.roundedBorder)
                            Button { draft.examples.remove(at: index) } label: { Image(systemName: "minus.circle.fill") }
                                .buttonStyle(.borderless).foregroundStyle(.secondary)
                                .accessibilityLabel("Remove example \(index + 1)")
                        }
                    }
                    Button { draft.examples.append("") } label: { Label("Add an example", systemImage: "plus") }
                        .buttonStyle(.borderless)
                        .disabled(draft.examples.count >= Self.maxExamples)
                        .accessibilityIdentifier("addExample")
                    if draft.examples.count >= Self.maxExamples {
                        Text("\(Self.maxExamples) is the most. Remove one to add another.").font(.caption).foregroundStyle(.secondary)
                    }
                    errorText(message(for: .examples))
                }
            }
            FieldRow("") {
                VStack(alignment: .leading, spacing: 2) {
                    Toggle("Keep these out of the inbox", isOn: $draft.fileOutOfInbox)
                        .accessibilityIdentifier("categoryOutOfInbox")
                    Text("Only a suggestion. You still approve it in Sweep.").font(.caption).foregroundStyle(.secondary)
                    errorText(message(for: .form))
                }
            }
        }
    }

    @ViewBuilder
    private func errorText(_ text: String?) -> some View {
        if let text {
            HStack(alignment: .firstTextBaseline, spacing: 4) {
                Image(systemName: "exclamationmark.triangle.fill").accessibilityHidden(true)
                Text(text)
            }
            .font(.caption).foregroundStyle(.red)
            .fixedSize(horizontal: false, vertical: true)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("Problem: \(text)")
            .accessibilityAddTraits(.isStaticText)
        }
    }
}

/// A label column and a content column of fixed proportions. `LabeledContent` sizes its content to the
/// widest line in it, so a long error message under the name made the name field itself jump wider.
private struct FieldRow<Content: View>: View {
    let label: String
    @ViewBuilder let content: Content

    init(_ label: String, @ViewBuilder content: () -> Content) {
        self.label = label
        self.content = content()
    }

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 12) {
            Text(label).frame(width: 160, alignment: .leading).accessibilityHidden(label.isEmpty)
            content.frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}
