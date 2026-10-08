import SwiftUI
import SwiftData
import GrokboxCore

/// Settings → your own sender categories, how sure Grokbox needs to be, and
/// sorting again. Rows push a detail screen to edit, as designed ("A · Plain Form").
struct PhoneCategoriesSections: View {
    let state: AppState
    /// What "Sort my senders again" runs over.
    let accounts: [MailAccount]

    @Environment(\.modelContext) private var modelContext
    @State private var deletionNote: String?
    @State private var sortTask: Task<Void, Never>?

    static let bannerID = "resortFailedBanner"

    private var editor: CategoryEditor { state.categories }

    var body: some View {
        if case .failed(let message) = editor.resortState {
            Section {
                VStack(alignment: .leading, spacing: 8) {
                    Label {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(CategoryEditor.resortFailureTitle).font(.headline)
                            Text(message).font(.subheadline)
                        }
                    } icon: {
                        Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
                    }
                    Button("Try again") { sort() }
                        .buttonStyle(.bordered).controlSize(.small)
                        .disabled(state.isBusy)
                }
                .accessibilityElement(children: .contain)
                .id(Self.bannerID)
                .accessibilityIdentifier(Self.bannerID)
                .listRowBackground(Color.orange.opacity(0.14))
            }
        }

        Section {
            if editor.categories.isEmpty {
                VStack(spacing: 8) {
                    Image(systemName: "folder.badge.plus").font(.largeTitle).foregroundStyle(.secondary).accessibilityHidden(true)
                    Text("No categories yet").font(.headline)
                    Text("Grokbox already files mail into People, Receipts, Notifications, Newsletters and Promotions. Add your own for the senders you care about.")
                        .font(.subheadline).foregroundStyle(.secondary).multilineTextAlignment(.center)
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 8)
                .accessibilityElement(children: .combine)
            }
            ForEach(editor.categories) { category in
                NavigationLink {
                    PhoneCategoryDetail(editor: editor, category: category) { deleted in
                        deletionNote = "Senders filed under “\(deleted.label)” are unsorted now. Sort my senders again to place them in your other categories."
                    }
                } label: {
                    HStack(spacing: 8) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(category.label).font(.headline)
                            Text(category.description).font(.footnote).foregroundStyle(.secondary).lineLimit(3)
                        }
                        Spacer(minLength: 8)
                        if category.fileOutOfInbox {
                            Text("Out of inbox").font(.footnote).foregroundStyle(.secondary).multilineTextAlignment(.trailing)
                        }
                    }
                }
                .accessibilityLabel("\(category.label). \(category.description)\(category.fileOutOfInbox ? ". Kept out of the inbox" : "")")
                .accessibilityIdentifier("categoryRow-\(category.key)")
            }
            if editor.canAddMore {
                NavigationLink {
                    PhoneCategoryDetail(editor: editor, category: nil) { _ in }
                } label: {
                    Label("Add a category…", systemImage: "plus").foregroundStyle(.tint)
                }
                .accessibilityIdentifier("addCategory")
            }
        } header: {
            Text("Your categories · \(editor.count) of \(editor.limit)")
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
                        VStack(alignment: .leading, spacing: 2) {
                            Text(starter.label).font(.headline)
                            Text(starter.description).font(.footnote).foregroundStyle(.secondary)
                        }
                        Spacer(minLength: 8)
                        Button("Add") { editor.commit(starter) }
                            .buttonStyle(.bordered).controlSize(.small)
                            .accessibilityLabel("Add \(starter.label)")
                        Button("Skip") { editor.skipStarter(starter) }
                            .buttonStyle(.bordered).controlSize(.small).tint(.secondary)
                            .accessibilityLabel("Skip \(starter.label)")
                    }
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
            Button { sort() } label: { Label("Sort my senders again", systemImage: "arrow.clockwise") }
                .disabled(editor.resortState.isRunning || editor.categories.isEmpty || state.isBusy || accounts.isEmpty)
                .accessibilityIdentifier("sortAgain")
            switch editor.resortState {
            case .running(let done, let total):
                VStack(alignment: .leading, spacing: 6) {
                    ProgressView(value: Double(done), total: Double(max(total, 1)))
                        .accessibilityLabel("Sorting senders")
                        .accessibilityValue("\(done) of \(total)")
                    HStack {
                        Text(total == 0 ? "Sorting…" : "Sorting \(done) of \(total) senders").font(.footnote).foregroundStyle(.secondary)
                        Spacer()
                        Button("Stop") { sortTask?.cancel() }.font(.footnote)
                    }
                }
            case .finished(let summary):
                Text(summary).font(.footnote).foregroundStyle(.secondary).accessibilityIdentifier("sortSummary")
            case .idle, .failed:
                if editor.categories.isEmpty {
                    Text("Add a category first.").font(.footnote).foregroundStyle(.secondary)
                }
            }
        } header: {
            Text("Sorting")
        } footer: {
            Text("Runs the model over every sender again. It can take a while. It does not move any mail, and Sweep still asks first.")
        }
    }

    private func sensitivityMenu(_ setting: SensitivitySetting, title: String, caption: String) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Picker(title, selection: Binding(get: { editor.level(for: setting) }, set: { editor.setLevel($0, for: setting) })) {
                ForEach(Sensitivity.allCases) { level in Text(SensitivityTable.label(level, for: setting)).tag(level) }
            }
            .pickerStyle(.menu)
            Text(caption).font(.footnote).foregroundStyle(.secondary)
        }
        .accessibilityElement(children: .contain)
    }

    private func sort() {
        guard !editor.resortState.isRunning else { return }
        let targets = accounts
        sortTask = Task {
            await editor.sortAgain(accounts: targets, model: state.model, engine: state.engine, in: modelContext)
            switch editor.resortState {
            case .finished(let summary): AccessibilityNotification.Announcement(summary).post()
            case .failed(let message): AccessibilityNotification.Announcement("\(CategoryEditor.resortFailureTitle). \(message)").post()
            default: break
            }
        }
    }
}

/// One category, pushed from Settings. A new category has an Add button; an existing one saves
/// itself a moment after typing stops, when it is valid.
struct PhoneCategoryDetail: View {
    let editor: CategoryEditor
    let category: UserCategory?
    let onDeleted: (UserCategory) -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var draft: CategoryDraft
    @State private var attempted = false
    @State private var confirmingDelete = false

    init(editor: CategoryEditor, category: UserCategory?, onDeleted: @escaping (UserCategory) -> Void) {
        self.editor = editor
        self.category = category
        self.onDeleted = onDeleted
        _draft = State(initialValue: category.map(CategoryDraft.init) ?? CategoryDraft())
    }

    private var isNew: Bool { category == nil }
    private var problem: CategoryProblem? { editor.problem(for: draft) }
    private let maxExamples = CategoryTaxonomy.Limits.maxExamples

    private func message(for field: CategoryField) -> String? {
        guard let problem, problem.field == field else { return nil }
        if field == .name, draft.label.trimmingCharacters(in: .whitespaces).isEmpty, !attempted, isNew { return nil }
        if isNew, field != .name, !attempted { return nil }
        return problem.message
    }

    var body: some View {
        Form {
            Section {
                TextField("Name", text: $draft.label, prompt: Text("Finance"))
                    .accessibilityIdentifier("categoryName")
                    .textInputAutocapitalization(.sentences)
            } header: { Text("Name") } footer: {
                VStack(alignment: .leading, spacing: 4) {
                    Text("Folder: Grokbox/\(draft.label.trimmingCharacters(in: .whitespaces))")
                    errorText(message(for: .name))
                }
            }

            Section {
                TextField("What it covers", text: $draft.description, prompt: Text("Hotels and flights for work trips"), axis: .vertical)
                    .lineLimit(1...4)
                    .accessibilityIdentifier("categoryCovers")
            } header: { Text("What it covers") } footer: {
                VStack(alignment: .leading, spacing: 4) {
                    Text("One sentence. This is what the model reads.")
                    errorText(message(for: .covers))
                }
            }

            Section {
                ForEach(draft.examples.indices, id: \.self) { index in
                    TextField("Example \(index + 1)", text: $draft.examples[index])
                }
                .onDelete { draft.examples.remove(atOffsets: $0) }
                Button { draft.examples.append("") } label: { Label("Add an example…", systemImage: "plus") }
                    .disabled(draft.examples.count >= maxExamples)
                    .accessibilityIdentifier("addExample")
            } header: { Text("Examples · \(draft.examples.count) of \(maxExamples)") } footer: {
                VStack(alignment: .leading, spacing: 4) {
                    if draft.examples.count >= maxExamples { Text("\(maxExamples) is the most. Remove one to add another.") }
                    errorText(message(for: .examples))
                }
            }

            Section {
                Toggle("Keep these out of the inbox", isOn: $draft.fileOutOfInbox)
                    .accessibilityIdentifier("categoryOutOfInbox")
            } footer: {
                VStack(alignment: .leading, spacing: 4) {
                    Text("Only a suggestion. You still approve it in Sweep.")
                    errorText(message(for: .form))
                }
            }

            if let category {
                Section {
                    Button("Delete “\(category.label)”…", role: .destructive) { confirmingDelete = true }
                        .accessibilityIdentifier("deleteCategory")
                }
            }
        }
        .navigationTitle(isNew ? "New category" : (category?.label ?? "Category"))
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            if isNew {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Add") {
                        attempted = true
                        if editor.commit(draft) == nil { dismiss() }
                    }
                    .accessibilityIdentifier("confirmNewCategory")
                }
            }
        }
        .task(id: draft) {
            guard !isNew else { return }
            try? await Task.sleep(for: .milliseconds(600))
            guard !Task.isCancelled else { return }
            editor.commitEdit(draft)
        }
        // Going back within the autosave's pause would otherwise drop the last edit.
        .onDisappear { if !isNew { editor.commitEdit(draft) } }
        .confirmationDialog("Delete “\(category?.label ?? "")”?", isPresented: $confirmingDelete, titleVisibility: .visible) {
            Button("Delete “\(category?.label ?? "")”", role: .destructive) {
                if let category {
                    editor.delete(key: category.key)
                    onDeleted(category)
                    dismiss()
                }
            }
            Button("Cancel", role: .cancel) { }
        } message: {
            Text("Senders filed under it become unsorted. No mail is moved or deleted.")
        }
    }

    @ViewBuilder
    private func errorText(_ text: String?) -> some View {
        if let text {
            HStack(alignment: .firstTextBaseline, spacing: 4) {
                Image(systemName: "exclamationmark.triangle.fill").accessibilityHidden(true)
                Text(text)
            }
            .foregroundStyle(.red)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("Problem: \(text)")
            .accessibilityAddTraits(.isStaticText)
        }
    }
}
