import Foundation

/// A set of proposed actions the user reviews before anything runs.
///
/// Built from the sender assessments; nothing in it is executed until
/// `PlanExecutor.apply` is called with it. See docs/DECISIONS.md ADR-0003.
public struct CleanupPlan: Sendable {
    public struct Item: Identifiable, Sendable, Hashable {
        public var id: String { cluster.id }
        public var cluster: SenderCluster
        public var isEnabled: Bool
        public var archive: Bool
        public var markRead: Bool
        /// True when the user already approved this sender once; it needs no review.
        public var isFromRule: Bool
        /// What happens to this sender's mail, from the policy. Per item so
        /// promotions can be trashed while newsletters are filed.
        public var disposition: CleanupPolicy.Disposition
        /// Set when the policy says this sender qualifies for an automatic
        /// one-click unsubscribe as part of the sweep.
        public var unsubscribe: Bool
        /// How many of this sender's messages the guard will actually take,
        /// and how many it will hold back, under the current policy. Nil until
        /// `previewGuard` has run — the plan alone cannot know, because the
        /// reasons live on individual messages.
        public var guardedCount: Int?
        public var heldCount: Int = 0

        /// What a sweep will really touch: the guard's answer where it is
        /// known, the sender's pending mail otherwise.
        public var messageCount: Int { guardedCount ?? cluster.pendingUIDs.count }

        /// Where the swept mail goes — the sender's custom folder if one is
        /// set (see `RuleStore.setCustomFolder`), else the user's own category
        /// folder, else the built-in category's folder. Plans pass
        /// `approvedFolder` for a sender with a sweep rule, so only a new
        /// suggestion takes the user's category folder.
        public var folder: String

        public init(cluster: SenderCluster, isEnabled: Bool = true, archive: Bool = true, markRead: Bool = true,
                    isFromRule: Bool = false, disposition: CleanupPolicy.Disposition = .fileIntoFolders, unsubscribe: Bool = false,
                    folder: String? = nil) {
            self.cluster = cluster
            self.isEnabled = isEnabled
            self.archive = archive
            self.markRead = markRead
            self.isFromRule = isFromRule
            self.disposition = disposition
            self.unsubscribe = unsubscribe
            self.folder = folder ?? cluster.userCategory.map(CleanupPlan.folder(for:)) ?? cluster.category.folderName
        }
    }

    /// The folder a user category files into.
    public static func folder(for category: UserCategory) -> String { "Grokbox/\(category.label)" }

    /// Where an approved sweep rule files: the rule's custom folder, else the
    /// built-in category's. Never the user's category: a model answer that
    /// arrives after approval must not move mail the user already approved
    /// (ADR-0007). A user-category folder the user did approve is pinned on
    /// the rule as its custom folder when the approval is recorded:
    /// `RuleStore.approveSweep`, called from Sweep and Senders, and from
    /// `PlanExecutor` when it records a rule.
    public static func approvedFolder(for cluster: SenderCluster, override: SenderOverride?) -> String {
        override?.customFolder ?? cluster.category.folderName
    }

    /// The `Grokbox/<label>` folder that approving this sender keeps on its
    /// rule, or nil. Only for a sender with no sweep rule yet and no custom
    /// folder, whose mail is filed (not archived or binned), in one of the
    /// user's categories: the one case where the user is shown that folder.
    /// A sender that already has a sweep rule keeps the folder it has.
    public static func folderToPin(for cluster: SenderCluster, override: SenderOverride?, policy: CleanupPolicy) -> String? {
        guard override?.decision != .sweep, override?.customFolder == nil, let category = cluster.userCategory,
              (override?.disposition ?? policy.disposition(for: cluster.category)) == .fileIntoFolders else { return nil }
        return folder(for: category)
    }

    /// Where this sender's mail files once the user approves "always sweep".
    public static func folderAfterApproval(for cluster: SenderCluster, override: SenderOverride?, policy: CleanupPolicy) -> String {
        folderToPin(for: cluster, override: override, policy: policy) ?? approvedFolder(for: cluster, override: override)
    }

    public var items: [Item]

    /// Legacy single label; kept so old actions can still be undone.
    public static let sweptLabel = "Grokbox/Swept"

    /// Items grouped by folder, largest first — how Sweep presents them.
    ///
    /// Grouped by the resolved folder string, not category: a custom folder
    /// (`RuleStore.setCustomFolder`) can put senders of different categories
    /// in the same group. `category` is then the group's largest sender's
    /// category — a representative for the icon/label, not a claim that
    /// every item in the group shares it.
    public var byFolder: [(folder: String, category: SenderCategory, items: [Item])] {
        let groups = Dictionary(grouping: items, by: \.folder)
        return groups
            .map { folder, items in
                let sorted = items.sorted { $0.messageCount > $1.messageCount }
                let category = sorted.first?.cluster.category ?? .unknown
                return (folder: folder, category: category, items: sorted)
            }
            .sorted { $0.items.reduce(0) { $0 + $1.messageCount } > $1.items.reduce(0) { $0 + $1.messageCount } }
    }

    public init(items: [Item]) {
        self.items = items
    }

    /// Everything the heuristics called bulk, plus anything the user has a
    /// `sweep` rule for, minus anything they have a `keep` rule for, and
    /// minus bulk senders in a category the user keeps in the inbox.
    /// Largest senders first.
    public static func suggested(from assessments: [SenderAssessment], rules: [String: RuleDecision] = [:],
                                 policy: CleanupPolicy = .current,
                                 overrides: [String: SenderOverride] = [:]) -> CleanupPlan {
        let items = assessments
            .filter { !$0.cluster.pendingUIDs.isEmpty }
            .filter { rules[$0.cluster.address] != .keep }
            // A sender you have written to is a correspondent, whatever their
            // mail looks like — unless you explicitly ruled otherwise.
            .filter { !(policy.guardContacted && $0.cluster.everContacted) || rules[$0.cluster.address] == .sweep }
            .filter { $0.verdict == .bulk || rules[$0.cluster.address] == .sweep }
            .filter { !isKeptInInboxByCategory($0.cluster.userCategory, rule: rules[$0.cluster.address]) }
            .sorted { $0.cluster.messageCount > $1.cluster.messageCount }
            .map { assessment in
                let override = overrides[assessment.cluster.address]
                let isFromRule = rules[assessment.cluster.address] == .sweep
                return Item(cluster: assessment.cluster,
                            markRead: policy.markRead,
                            isFromRule: isFromRule,
                            disposition: override?.disposition ?? policy.disposition(for: assessment.cluster.category),
                            unsubscribe: unsubscribeDecision(assessment.cluster, policy: policy, override: override),
                            folder: isFromRule ? approvedFolder(for: assessment.cluster, override: override) : override?.customFolder)
            }
        return CleanupPlan(items: items)
    }

    /// A sender in one of the user's keep-in-inbox categories is not suggested
    /// for Sweep, unless the user already has a sweep rule for it.
    public static func isKeptInInboxByCategory(_ category: UserCategory?, rule: RuleDecision?) -> Bool {
        category?.fileOutOfInbox == false && rule != .sweep
    }

    /// Whether the policy allows pressing this sender's one-click link without
    /// asking. Deliberately conservative: a real one-click endpoint, enough
    /// history to judge, mail you demonstrably do not read, and (by default)
    /// no evidence you ever wrote back.
    /// A per-sender rule beats the policy in both directions: "never
    /// unsubscribe from this one" holds even under Thorough, and "yes, this
    /// one" works under Gentle. Anything else follows the policy.
    static func unsubscribeDecision(_ cluster: SenderCluster, policy: CleanupPolicy, override: SenderOverride?) -> Bool {
        if let explicit = override?.autoUnsubscribe {
            return explicit && cluster.supportsOneClickUnsubscribe && cluster.unsubscribeURL != nil
        }
        return qualifiesForAutoUnsubscribe(cluster, policy: policy)
    }

    public static func qualifiesForAutoUnsubscribe(_ cluster: SenderCluster, policy: CleanupPolicy) -> Bool {
        guard policy.unsubscribe == .automaticOneClick else { return false }
        guard cluster.supportsOneClickUnsubscribe, cluster.unsubscribeURL != nil else { return false }
        guard cluster.messageCount >= policy.autoUnsubscribeMinimumMessages else { return false }
        guard cluster.category == .promotion || cluster.category == .newsletter || cluster.category == .notification else { return false }
        if policy.autoUnsubscribeRequiresNeverContacted && cluster.everContacted { return false }
        let unreadRatio = cluster.messageCount > 0 ? Double(cluster.unreadCount) / Double(cluster.messageCount) : 0
        return unreadRatio >= policy.autoUnsubscribeMinimumUnreadRatio
    }

    /// Only senders the user has already approved. This is what maintenance
    /// applies unattended — new suggestions always wait for a human.
    public static func fromRules(_ assessments: [SenderAssessment], rules: [String: RuleDecision],
                                 policy: CleanupPolicy = .current,
                                 overrides: [String: SenderOverride] = [:]) -> CleanupPlan {
        let items = assessments
            .filter { !$0.cluster.pendingUIDs.isEmpty && rules[$0.cluster.address] == .sweep }
            .map { assessment in
                let override = overrides[assessment.cluster.address]
                return Item(cluster: assessment.cluster, markRead: policy.markRead, isFromRule: true,
                            disposition: override?.disposition ?? policy.disposition(for: assessment.cluster.category),
                            unsubscribe: unsubscribeDecision(assessment.cluster, policy: policy, override: override),
                            folder: approvedFolder(for: assessment.cluster, override: override))
            }
        return CleanupPlan(items: items)
    }

    /// Runs the message-level guard over the plan so the count shown to the
    /// user is the count that will happen. The executor checks again at run
    /// time against live data; this is the honest preview, not the authority.
    public mutating func previewGuard(policy: CleanupPolicy, now: Date = Date(),
                                      facts: (SenderCluster) -> [SweepGuard.MessageFacts]) {
        items = items.map { item in
            var item = item
            let verdict = SweepGuard.check(facts(item.cluster), policy: policy, now: now)
            item.guardedCount = verdict.allowed.count
            item.heldCount = verdict.held.count
            return item
        }
        // A sender whose every message is held has nothing left to propose.
        items.removeAll { $0.guardedCount == 0 }
    }

    /// How many messages the guard is holding back across the plan.
    public var heldMessageCount: Int { enabledItems.reduce(0) { $0 + $1.heldCount } }

    public var enabledItems: [Item] { items.filter(\.isEnabled) }
    /// Senders this plan will unsubscribe from without asking.
    public var autoUnsubscribeItems: [Item] { enabledItems.filter(\.unsubscribe) }
    public var enabledMessageCount: Int { enabledItems.reduce(0) { $0 + $1.messageCount } }
    public var isEmpty: Bool { enabledItems.isEmpty }
}
