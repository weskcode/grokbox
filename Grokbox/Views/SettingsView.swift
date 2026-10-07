import SwiftUI
import UniformTypeIdentifiers
import SwiftData
import GrokboxCore

struct SettingsView: View {
    let state: AppState
    let accounts: [MailAccount]
    /// What "Sort my senders again" runs over: the selected account, or every account.
    var sortAccounts: [MailAccount] = []

    @Environment(\.modelContext) private var modelContext
    @Query(sort: \SenderRule.createdAt, order: .reverse) private var rules: [SenderRule]

    @AppStorage("grokbox.preferredModel") private var preferredModel = ""
    @AppStorage("grokbox.ollamaModel") private var ollamaModel = OllamaProvider.defaultModel
    @AppStorage("grokbox.autoMaintain") private var autoMaintain = false
    @AppStorage("grokbox.autoIntervalMinutes") private var intervalMinutes = 30
    @AppStorage("grokbox.autoOnNewMail") private var runsOnNewMail = true
    @AppStorage("grokbox.readLimit") private var readLimit = 25
    @AppStorage("grokbox.indexDepth") private var indexDepth = 1_000
    @AppStorage("grokbox.notify") private var notify = false

    @State private var confirmingErase = false
    private var orphanedRules: [SenderRule] { RuleStore.orphaned(in: modelContext) }
    @State private var exportDocument: ExportFile?
    @State private var showingExporter = false
    @State private var showingImporter = false
    @State private var transferMessage: String?

    @State private var jevAPIKeyField = ""
    @State private var hasJevKey = false

    var body: some View {
        // The failure banner sits above the categories, and Sort my senders again below them. Without
        // this the banner appears off screen, where the person who pressed the button cannot see it.
        ScrollViewReader { proxy in
            form
                .onChange(of: state.categories.resortState) { _, new in
                    if case .failed = new { withAnimation { proxy.scrollTo(CategoriesSections.bannerID, anchor: .top) } }
                }
        }
    }

    private var form: some View {
        Form {
            Section("Reading model") {
                // A real radio group: the whole label is the hit target, with
                // group semantics and arrow keys (GB-091). Selection shows the
                // model actually in use, which is the preference unless that
                // one is unavailable.
                Picker("Reading model", selection: Binding(
                    get: { state.model?.name ?? "" },
                    set: { name in
                        preferredModel = name
                        Task { await state.refreshModels() }
                    }
                )) {
                    ForEach(state.modelStatuses, id: \.name) { status in
                        VStack(alignment: .leading, spacing: 2) {
                            Text(status.name)
                            switch status.availability {
                            case .available:
                                Text("Available").font(.caption).foregroundStyle(.green)
                            case .unavailable(let reason):
                                Text(reason).font(.caption).foregroundStyle(.secondary)
                            }
                        }
                        .tag(status.name)
                        .disabled(!status.availability.isAvailable)
                    }
                }
                .pickerStyle(.radioGroup)
                .labelsHidden()
                TextField("Ollama model", text: $ollamaModel, prompt: Text(OllamaProvider.defaultModel))
                    .onSubmit { Task { await state.refreshModels() } }
                Button("Check again") { Task { await state.refreshModels() } }

                Text("Both options run entirely on this Mac. Apple's model needs no setup. Ollama is the open-source route: `brew install ollama`, then `ollama pull \(ollamaModel)`.")
                    .font(.caption).foregroundStyle(.secondary)
            }

            Section("Keep it clean") {
                Toggle("Show Grokbox in the menu bar", isOn: Bindable(state).showMenuBar)
                Toggle("Tidy up automatically while Grokbox is open", isOn: $autoMaintain)
                Picker("Every", selection: $intervalMinutes) {
                    Text("15 minutes").tag(15)
                    Text("30 minutes").tag(30)
                    Text("1 hour").tag(60)
                    Text("3 hours").tag(180)
                }
                .disabled(!autoMaintain)
                Toggle("Also when new mail arrives", isOn: $runsOnNewMail)
                    .disabled(!autoMaintain)
                    .help("Keeps one read-only connection per account listening to its inbox (IMAP IDLE). A tidy-up then runs shortly after mail arrives, but never within five minutes of the last one.")

                Toggle("Notify me when a tidy-up finds something that needs me", isOn: $notify)
                    .onChange(of: notify) { _, on in if on { NotificationService.requestPermission() } }

                LabeledContent("Status") {
                    VStack(alignment: .trailing, spacing: 2) {
                        Text(state.maintainer.phase.label)
                        if let last = state.maintainer.lastRunAt {
                            Text("Last run \(last, format: .relative(presentation: .named))").font(.caption).foregroundStyle(.secondary)
                        }
                        if let next = state.maintainer.nextRunAt, autoMaintain {
                            Text("Next \(next, format: .relative(presentation: .named))").font(.caption).foregroundStyle(.secondary)
                        }
                    }
                }

                Button("Tidy up all accounts now") {
                    Task { await state.maintainer.run(accounts: accounts, model: state.model, settings: .load()) }
                }
                .disabled(state.isBusy || accounts.isEmpty)

                Text("A tidy-up indexes new mail, applies the rules you have already approved, and reads what matters. It never sweeps a sender you have not approved — new suggestions wait for you in Sweep.")
                    .font(.caption).foregroundStyle(.secondary)
            }

            CleanupPolicyEditor(policy: Bindable(state).policy)

            CategoriesSections(state: state, sortAccounts: sortAccounts.isEmpty ? accounts : sortAccounts)

            Section("Budgets") {
                Stepper("Read up to \(readLimit) messages per pass", value: $readLimit, in: 10...500, step: 10)
                Picker("Index depth on first tidy-up", selection: $indexDepth) {
                    Text("Last 500").tag(500)
                    Text("Last 1,000").tag(1_000)
                    Text("Last 5,000").tag(5_000)
                }
                Text("The model is the slow part — roughly ten seconds per message on-device. Reading is capped so a pass finishes in minutes, not hours. After the first pass, tidy-ups only fetch what is new.")
                    .font(.caption).foregroundStyle(.secondary)
            }

            Section("Rules (\(rules.count))") {
                if !orphanedRules.isEmpty {
                    HStack {
                        Label("\(orphanedRules.count) rule\(orphanedRules.count == 1 ? "" : "s") for senders no account receives from", systemImage: "questionmark.folder")
                            .font(.callout).foregroundStyle(.secondary)
                        Spacer()
                        Button("Remove them") { RuleStore.clearOrphaned(in: modelContext) }.controlSize(.small)
                    }
                }
                if rules.isEmpty {
                    Text("No rules yet. Approving a sender in Sweep, or choosing Always sweep / Always keep in Senders, adds one.")
                        .font(.caption).foregroundStyle(.secondary)
                } else {
                    ForEach(rules) { rule in
                        HStack {
                            Image(systemName: rule.decision == .sweep ? "wind" : "pin.fill").foregroundStyle(.secondary).frame(width: 16)
                            VStack(alignment: .leading, spacing: 1) {
                                Text(rule.address)
                                Text("\(rule.decision.label) · applied \(rule.timesApplied)×").font(.caption).foregroundStyle(.secondary)
                            }
                            Spacer()
                            Button("Remove") { RuleStore.clear(for: rule.address, in: modelContext) }.controlSize(.small)
                        }
                    }
                }
            }

            Section("Your data") {
                Text("Accounts (never passwords), rules, the action log and saved digests, as one JSON file. Message headers are a cache of your mail server and are not included.")
                    .font(.callout).foregroundStyle(.secondary)
                HStack {
                    Button("Export…") {
                        do {
                            exportDocument = ExportFile(data: try DataExport.encode(DataExport.document(from: modelContext)))
                            showingExporter = true
                        } catch { transferMessage = error.localizedDescription }
                    }
                    Button("Import rules…") { showingImporter = true }
                    if let transferMessage { Text(transferMessage).font(.callout).foregroundStyle(.secondary) }
                }
                .fileExporter(isPresented: $showingExporter, document: exportDocument, contentType: .json,
                              defaultFilename: "grokbox-export") { result in
                    if case .failure(let error) = result { transferMessage = error.localizedDescription }
                    else { transferMessage = "Exported." }
                }
                .fileImporter(isPresented: $showingImporter, allowedContentTypes: [.json]) { result in
                    do {
                        let url = try result.get()
                        guard url.startAccessingSecurityScopedResource() else { throw CocoaError(.fileReadNoPermission) }
                        defer { url.stopAccessingSecurityScopedResource() }
                        let document = try DataExport.decode(try Data(contentsOf: url))
                        let count = try DataExport.importRules(from: document, into: modelContext)
                        transferMessage = "Imported \(count) rule\(count == 1 ? "" : "s")."
                    } catch { transferMessage = error.localizedDescription }
                }
            }

            Section("Jev cloud fallback (optional)") {
                Toggle("Ask Jev about senders the local model still can't place", isOn: Bindable(state).jevSettings.enabled)
                    .disabled(!hasJevKey)

                SecureField("Jev API key", text: $jevAPIKeyField)
                    .onSubmit { saveJevKey() }
                HStack {
                    Button("Save key") { saveJevKey() }.disabled(jevAPIKeyField.isEmpty)
                    if hasJevKey {
                        Text("Key saved").font(.caption).foregroundStyle(.secondary)
                        Button("Remove key", role: .destructive) { removeJevKey() }.controlSize(.small)
                    }
                }

                Text("Off by default, and disabled here until a key is saved. When on, only a sender's address and a few of their subject lines — never a message body — go to TypeSafe AI's Jev API, and only for senders Grokbox's local model still could not categorize. Requires your own API key from typesafe.ai. This is the one exception to \"nothing leaves this Mac\" — see docs/PRIVACY.md and ADR-0023.")
                    .font(.caption).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .task { loadJevKey() }

            Section("App lock") {
                Toggle("Require Face ID or Touch ID to open Grokbox", isOn: Bindable(state).biometricLockSettings.enabled)
                Text("Asked when Grokbox opens, and again after it has been hidden, the screen locks, or the Mac sleeps. Falls back to your device password if biometrics are not enrolled. Covers the window and the menu-bar summary; it does not encrypt anything further.")
                    .font(.caption).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            Section("Privacy") {
                Text("Grokbox makes exactly three kinds of network connection by default: IMAP to your own mail server, a loopback call to Ollama if you use it, and — only when you click Unsubscribe — an HTTPS request to the address a sender put in their own headers. The one opt-in exception is the Jev cloud fallback above. See docs/PRIVACY.md in the source for the full inventory.")
                    .font(.caption).foregroundStyle(.secondary)

                Button("Erase everything Grokbox knows…", role: .destructive) { confirmingErase = true }
                    .confirmationDialog("Erase all local data?", isPresented: $confirmingErase) {
                        Button("Erase", role: .destructive) { state.eraseEverything() }
                        Button("Cancel", role: .cancel) { }
                    } message: {
                        Text("Removes every account, password, index, rule, and log from this Mac. Your mailboxes on the server are not touched.")
                    }
            }
        }
        .formStyle(.grouped)
        .navigationTitle("Settings")
    }

    private func loadJevKey() {
        let key = (try? JevKeyStore.apiKey()) ?? nil
        hasJevKey = !(key ?? "").isEmpty
    }

    private func saveJevKey() {
        guard !jevAPIKeyField.isEmpty else { return }
        try? JevKeyStore.save(apiKey: jevAPIKeyField)
        jevAPIKeyField = ""
        loadJevKey()
    }

    private func removeJevKey() {
        try? JevKeyStore.delete()
        state.jevSettings.enabled = false
        loadJevKey()
    }
}


/// A plain JSON file for `fileExporter`.
struct ExportFile: FileDocument {
    static let readableContentTypes: [UTType] = [.json]
    var data: Data
    init(data: Data) { self.data = data }
    init(configuration: ReadConfiguration) throws { data = configuration.file.regularFileContents ?? Data() }
    func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper { FileWrapper(regularFileWithContents: data) }
}
