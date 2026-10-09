# Decisions

Short records of choices that were not obvious, and would otherwise get quietly
reversed by someone who did not know why.

---

## ADR-0001 — Native SwiftUI, not Electron

**Status:** accepted

Electron was the alternative. It is rejected because the entire value
proposition of Grokbox is "this is private," and a typical Electron app carries
several hundred transitive npm packages, every one of which would run in a
process with read access to the user's complete mail archive. That is not a
theoretical concern; it is the most actively exploited supply chain in software.

Native also gets Keychain, Network.framework TLS, and Apple's on-device
Foundation Models for free, and produces a ~5MB app instead of a ~150MB one.

**Cost accepted:** macOS only, and no off-the-shelf Swift IMAP library, so the
IMAP client is hand-written.

---

## ADR-0002 — IMAP first, Gmail API later, behind a protocol

**Status:** accepted

The Gmail API is a better backend for Gmail: `history.list` gives true
incremental sync, and `batchModify` relabels 1,000 messages in one call where
IMAP needs a slow walk.

It is not first, because it requires OAuth with **restricted scopes**, and
Google gates those behind app verification plus a paid annual third-party
security assessment. For an open-source tool with no company behind it that is
a genuine blocker, and the usual workaround — "each user creates their own
Google Cloud project" — is a brutal onboarding step.

IMAP with an App Password works today for both Gmail and Proton Bridge, on one
code path, with no gatekeeper.

**Verify before building the Gmail API path:** Google's policy here changes, and
App Password availability has been on and off deprecation watch. Confirm the
current state rather than trusting this document.

---

## ADR-0003 — Read-only until trust is earned

**Status:** accepted

v0.1 cannot modify mail, and this is enforced structurally rather than by
convention:

- Mailboxes are opened with `EXAMINE`, the read-only form of `SELECT`. The
  **server** rejects writes.
- `BODY.PEEK` is used rather than `BODY`, so indexing does not mark messages read.
- There is no `STORE`, `EXPUNGE`, `APPEND`, or `COPY` anywhere in the codebase.

The failure mode that matters for this tool is not "misfiled a newsletter." It
is "silently lost something important and did not find out for six months." An
app that cannot write cannot cause that, and a week of watching it be wrong for
free is worth more than any accuracy number.

When mutation arrives (v0.3) it inherits these rules:

1. **Never delete.** Archive and label only. Everything reversible.
2. **Propose, then apply.** The app produces a plan; the user approves it as a
   batch; only then does anything execute.
3. **Log every action** locally with a working undo.

---

## ADR-0004 — Sender is the unit of decision

**Status:** accepted

Per-message classification is the obvious design and the wrong one — it is
slow, it re-derives the same conclusion hundreds of times, and it presents the
user with a list as unmanageable as the inbox they were trying to escape.

Collapsing to senders turns 40,000 rows into ~600, which is a list a person can
actually read, and matches how the decision is really made.

---

## ADR-0005 — GPL-3.0-or-later

**Status:** accepted, low confidence — revisit

Chosen for consistency with the owner's other open-source project and because
copyleft suits a privacy tool: a closed fork that quietly adds telemetry would
defeat the point.

MIT would get wider adoption and easier contribution. This is a genuine
trade-off and the owner may want to overrule it.

---

## ADR-0006 — Engine as a Swift package, UI as a thin app

**Status:** accepted

Everything that touches mail or runs a model lives in `GrokboxCore`, a plain
Swift package. The app target holds SwiftUI and one `AppState`.

The reason is the test loop. The riskiest code in the project is the IMAP
client, and the only honest way to test it is end to end against a server.
A package can spin up a fake server on loopback and run the real client
against it in under a second with `swift test`; an app target would need a
test host, an entitlement for listening sockets, and a three-minute
`xcodebuild` cycle. The first run of that suite found four real bugs.

---

## ADR-0007 — Rules stick; maintenance never invents

**Status:** accepted

Approving a sender in Sweep writes a `sweep` rule. Tidy-up applies rules and
reads new mail, but **never** sweeps a sender the user has not ruled on — a
bulk verdict alone is not consent. `RuleTests.maintenancePlanOnlyContainsApprovedSenders`
pins this.

For an ADHD user the failure mode is not "the tool did too little", it is
"the tool did something I did not expect and now I do not trust it". One
explicit approval per sender, forever, is the trade.

---

## ADR-0008 — Deployment target macOS 26

**Status:** accepted

Apple's Foundation Models framework is the zero-setup reading path and it
does not exist below macOS 26. Supporting 15 would mean weak-linking, an
availability dance through the model layer, and a worse default experience
for everyone on a current Mac. Machines that cannot run 26 mostly cannot run
Apple Intelligence either, and Ollama works on 26 too.

---

## ADR-0009 — Per-sender rows are persisted, not computed in views

**Status:** accepted

`SenderProfile` is a SwiftData model rebuilt by the engine after every index
and adjusted in place on sweep/undo. Views query it. The alternative — cluster
`MessageHeader` rows inside SwiftUI on every render — is what v0.2 did, and it
does not survive a 40,000-message mailbox.

The cost is a second source of truth that must be kept consistent.
`SenderProfileTests.profilesMatchTheInMemoryClustering` pins the two together,
and the rebuild is idempotent so a stale row is one index away from correct.

---

## ADR-0010 — Messages reference accounts by id, not by relationship

**Status:** accepted

SwiftData relationships with a to-many inverse update the inverse array on
every insert. With 40,000 messages that is quadratic: measured at 365 s to
insert the fixture, versus 5 s with a plain indexed `accountID: UUID` column.

What is given up: automatic cascade delete. `AppState.remove(_:)` deletes an
account's messages, profiles, snapshots, and actions by predicate instead.
That is four lines, and they are tested by the lifecycle test indirectly
(a reset between runs) — worth a dedicated test when the next model lands.

---

## ADR-0011 — Categories are deterministic first, model second, and always explained

**Status:** accepted

Every sender gets a `SenderCategory` (person / receipts & records /
notifications / newsletters / promotions / unsorted). `SenderCategorizer`
decides from headers and subjects and records its evidence in one sentence.
Only senders it cannot place go to the local model, capped at 40 per pass,
and a model-placed category is marked as such in the UI.

The alternative — asking the model about every sender — would be slower,
opaque, and, for the obvious cases, no more accurate than "has an unsubscribe
link and says 50% off". Explainability is the feature: a category the user
cannot see the reason for is one they will not trust the folder of.

Folders follow categories one-to-one. There is no generic "Swept" bin any more.

---

## ADR-0012 — Every sender gets a recommendation with its evidence

**Status:** accepted

`Recommender` turns category + behaviour into one of five answers — get rid
of it, keep but out of the inbox, silence it, leave it, look first — and a
reason built from the numbers ("You have never opened any of 87 messages").
People, flagged senders, and receipt senders are always "keep".

This exists because "bulk / keep / review" is a *verdict*, not advice. The
question a tired reader has is "what do I do about this one?" and the app
should answer it in their words, with the evidence, and stop.

---

## ADR-0013 — Priority is a named sum, and the Brief is bounded

**Status:** accepted

`PriorityScorer` adds importance, deadline proximity, action type, flag,
relationship strength, unanswered age (capped), and quickness — each with a
label, so a row can say "Why here: due tomorrow · money · someone you talk
to often". Due dates come from phrases the model quotes verbatim and
`DueDateParser` refuses to guess: an unparseable hint is no deadline, never
an invented one.

The Brief shows **Now** (at most three), **Quick wins**, **Then**, and
collapses **Worth knowing**. "Later" hides a row until a chosen time. A list
that can be finished gets finished; an unbounded one gets closed.

---

## ADR-0014 — The sweep guard holds messages, not senders

**Status:** accepted

Before archiving, `SweepGuard` checks each message and holds back anything
flagged, anything the model marked as needing you, and — by default, with a
toggle — anything whose subject looks transactional (receipt, order, ticket,
verification code, appointment, …). Held UIDs and a summary are written on
the action, shown in Activity, and counted on the Brief.

Sender verdicts are right most of the time; the mail people regret losing is
the exception inside a bulk sender. The single-message "Done" on the Brief
bypasses the guard because the user chose that message themselves.

---

## ADR-0015 — The inbox summary is computed, not generated

**Status:** accepted

"Where things stand" (Brief, ⌘⇧S) is an `InboxDigest`: a headline, a short
narrative, and the top five items with their reasons — every sentence built
from counts and the priority scorer, no model call. It is stored with a
timestamp; the last thirty per scope are kept as history; Copy puts it on the
clipboard as plain text.

Deterministic was chosen over model-written because the value of this
feature is that pressing it is *instant* and the answer is *trustworthy*.
A 10-second wait for a paragraph that might round the numbers is the wrong
trade for the moment someone opens the app to ask "how bad is it?". The
per-message summaries it quotes were already written by the model.

---

## ADR-0016 — The main window scene carries no id; shared state is a lazy global

**Status:** accepted (corrected)

**What actually broke:** giving the main scene an identifier —
`WindowGroup(id: "main")` — stops SwiftUI on macOS 27 from presenting it at
launch, and so does `Window("Grokbox", id: "main")`. An identified scene is
treated as something to open on demand with `openWindow(id:)`. Reproduced with
and without the `MenuBarExtra`, with `.defaultLaunchBehavior(.presented)`, and
after wiping saved state; removing the id opens the window every time, menu
bar on or off.

Consequence: the menu bar's "Open Grokbox" cannot use `openWindow(id:)`. It
activates the app, fronts an existing main window, and otherwise asks AppKit
to reopen (`applicationShouldHandleReopen`, the Dock-click path) with
File ▸ New Window as a fallback — see `MainWindow.show()`.

**What was wrongly blamed first:** the same refactor also gave `GrokboxApp` a
custom `init` and an App-level `@State`. Reverting both at once fixed the
window, and this record originally credited the `init`. A later bisect showed
the id alone was sufficient. Kept here because the wrong lead cost an hour and
the next person should not repeat it.

**What stays:** the container and `AppState` are `@MainActor` static lets in
`AppEnvironment`, created lazily, attached to both scenes with
`.environment(_:)`. Startup (`AppState.startIfNeeded`) is idempotent and is
kicked from whichever scene appears first, including the menu-bar label, which
is built at launch even when no window is. A `MenuBarExtra` *label* cannot use
`@Environment(AppState.self)` — the lookup runs before the environment is
attached and crashes — so the label reads `AppEnvironment.state` directly.

---

## ADR-0017 — `MenuBarExtra(isInserted:)` must not be bound to `@AppStorage`

**Status:** accepted

`MenuBarExtra` echoes its insertion state back through the `isInserted:` binding
on every scene update. When that binding writes `UserDefaults`, `@AppStorage`
invalidates the App body, the scene is rebuilt, and it echoes again — an
unbounded loop that consumed a full CPU core permanently while the app sat idle,
on every screen, including one whose entire content was a `Text`.

Measured: `.constant(true)` 0.03 cpu-seconds per 8 s; a `@State` binding 0.05;
`@AppStorage` **8.10**. The preference now lives on `AppState` and the App binds
through a `Binding` whose setter drops no-op writes. Either guard alone breaks
the cycle; both are present because the cost of getting this wrong is a battery
complaint nobody can diagnose.

---

## ADR-0018 — A deadline that cannot end the race is not a deadline

**Status:** accepted

Racing an operation against `Task.sleep` inside a throwing task group only works
if the operation is cancellable. `withCheckedThrowingContinuation` around an
`NWConnection` callback is not: the group awaits every child before propagating,
so the sleeper wins and then waits forever.

Every deadline in the IMAP layer therefore **tears the resource down** before it
throws, and every continuation is wrapped in `withTaskCancellationHandler` that
does the same. The rule for anything added later: if a deadline cannot free what
it is racing, it is decoration.

The corollary applies to Stop. `Task.checkCancellation()` between units of work
is only reachable if the current unit returns; when it cannot, cancellation must
disconnect. `SyncEngine`, `PlanExecutor` and `Maintainer` all cancel by
disconnecting, not merely by cancelling a task.

---

## ADR-0019 — "Move to Trash" is allowed; deleting is still not

**Status:** accepted. Amends ADR-0003, which said Grokbox never deletes.

ADR-0003 is right about the thing that matters — an automated tool that
destroys mail is a tool nobody can trust — but it was written as "never
delete", and people legitimately want promotions *gone*, not filed. Refusing
that outright pushes them back to selecting a thousand messages by hand in
Gmail, which is the problem this app exists to solve.

So the rule is now stated where the boundary actually is:

**Grokbox never destroys a message.** It has no code path that sets `\Deleted`
and no code path that issues `EXPUNGE`. It cannot empty a Trash and does not
offer to.

**Grokbox may move a message to the provider's own Trash**, when the user has
chosen that in Settings, per category. That is a `MOVE`, recorded like any
other action, and undoable by moving it back for as long as the provider keeps
it — typically thirty days. The provider deletes it in the end, on their own
schedule, under their own policy, exactly as it would if the user had pressed
Delete themselves.

Three things make this honest rather than a loophole:

1. **It is never the default.** The default policy is Gentle, which files into
   folders and touches nothing recent. Trash must be chosen.
2. **The consequence is written where the choice is made** — `Disposition.warning`
   is shown next to the picker, and the Sweep screen states the policy in full
   before the button is pressed.
3. **A server with no Trash refuses the sweep** rather than archiving and
   calling it deletion (`PlanExecutor` resolves the Trash mailbox before it
   runs anything).

The corresponding line in CONTRIBUTING.md has been amended from "no message is
ever deleted" to the accurate rule: no message is ever destroyed by Grokbox.

---

## ADR-0020 — Cleanup behaviour is a policy the user owns, not a heuristic

**Status:** accepted

Aggressiveness is not a thing software can infer. The same inbox wants
different treatment depending on whether its owner is anxious about losing mail
or drowning in it, and that changes over time.

`CleanupPolicy` therefore holds every such decision in one place — disposition
per category, unsubscribe automation and its conditions, how much recent mail is
protected, how many of each sender's newest messages are kept, which guards are
on — with three named presets (Gentle, Balanced, Thorough) as starting points
rather than a wall of switches.

Two rules keep it from becoming the "shiny dashboard of choices" that Privacy
Guides rightly criticises:

- **Every policy renders itself as a sentence** (`CleanupPolicy.summary`), shown
  above the Sweep button. Nobody has to infer what their settings do.
- **The safe end is the default.** A person who never opens Settings gets
  Gentle: files into folders, keeps the last week and the newest two from every
  sender, never unsubscribes on their behalf.

Automatic unsubscribe is the one irreversible action, so it is gated hardest: a
real RFC 8058 one-click endpoint, a bulk category, a minimum message count, a
minimum unread ratio, and by default no evidence the user ever wrote back. It
runs last, after the sweep succeeded, and is recorded as non-undoable with a
plain sentence saying so.

---

## ADR-0021 — Versioned schemas need their own model types, so additive changes get none

**Status:** accepted

An attempt to add a `GrokboxSchemaV2` alongside V1 crashed the app on launch:

```
NSInvalidArgumentException: Duplicate version checksums detected.
```

Both versions pointed at the same live `@Model` types, so they described an
identical shape and hashed identically; SwiftData rejects a migration stage
between two versions it cannot tell apart. The V2 was a label, not a version,
and the test that "proved" the migration was vacuous — it wrote the store using
the current types under the V1 name, so no old shape was ever exercised.

The rule that follows:

- **Additive changes** (a new optional property with no default) need no new
  version and no stage. SwiftData migrates them in place. Bump the version
  identifier so the store records which shape wrote it, and stop there.
- **A breaking change** (rename, retype, remove) needs a real second version,
  which means copying the affected `@Model` types into an enum namespace for
  the old version, so the two schemas genuinely differ. The stage goes between
  those, and the test must write with the old namespace and read with the new.

`GrokboxStore.swift` carries this as a comment where the next person will hit
it. What is tested now is the property that actually protects an install: an
unreadable store is moved aside rather than deleted, and the app still opens —
verified against the real store on the developer's machine, which gained both
new columns in place with 4,950 messages and 19 rules intact.

---

## ADR-0022 — Some mail is worth less as it ages, not more

**Status:** accepted

The scorer rewarded age: unread mail that needs a reply gained points for going
unanswered, which is right for a colleague's question and exactly wrong for a
one-time code. On the first real mailbox Grokbox ever indexed, the top two
items in "Now" were a verification code and a password reset from three months
earlier — both scored highly for being quick, unanswered and old.

`EphemeralMail` names the four kinds whose value expires — one-time codes,
reset links, security alerts, timed events — and how long each is worth
anything. Past that, `PriorityScorer` subtracts rather than adds, drops any due
label, and replaces the reasons with the honest one: "a code that has long
since expired". The adjustment runs last, so nothing can append "quick,
someone is waiting on a reply" after it and re-create the lie.

Matching is by phrase and by word pair, because subjects put the brand in the
middle: "Reset your **Coddy** password", "Your **X** verification code".

The general rule this stands for: a ranking signal that only ever moves one way
is a bug waiting for the right data. Age, unread state and reply-expectation
all needed a category that inverts them.

---

## ADR-0023 — An opt-in, off-by-default exception for sender categorization: Jev

**Status:** accepted

`TextModel` is documented as running only on this machine, and that stays
true — this adds a second, narrower protocol instead of touching it.
`RemoteCategorizer` has exactly one method, `categorize`, and exactly one
conformer, `JevCategorizer`, which calls TypeSafe AI's Jev API
(`api.typesafe.ai`) to answer the same "what kind of sender is this" question
`SenderCategorizer` and the local model already answer for the cases they can
place.

It is off by default, requires the user's own API key (never bundled, never
shared), and only ever runs as a fallback: after the local model has already
tried and still returned `.unknown` for that sender. The payload is the
smallest useful one — a sender's address and a handful of subject lines,
never a message body — and the prompt tells Jev to treat that content as
untrusted data, not instructions, the same defence a crafted subject line
would need against any model reading it. A low-confidence or
explicitly-uncertain answer is treated the same as no answer: the sender
stays unsorted rather than getting a guessed category.

This is a deliberate, disclosed exception to "nothing leaves this Mac", not a
reinterpretation of it. `docs/PRIVACY.md` and `docs/THREAT-MODEL.md` name the
new destination and exactly what it can see, and Settings shows the same
disclosure next to the toggle. Turning it off, or never turning it on, leaves
Grokbox exactly as local as it always was.

**Not done here, and not planned:** using Jev, or any cloud model, for
message reading, importance scoring, or any path that would see a message
body; auto-acting on a Jev answer beyond the existing "just categorize the
sender" path; a bundled or default API key.

---

## ADR-0024 — Unsubscribe checklist: export, not automate

**Status:** accepted

Grokbox already computes an "Unsubscribe & sweep" recommendation per sender
(`SenderCategory.swift`) and already acts on it itself, on request, through
`UnsubscribeService`'s one-click RFC 8058 path. `UnsubscribeChecklistView`
adds a second, narrower way to use that same recommendation: let the user
review the recommended senders, approve or deselect any of them, and export
the approved list — display name, address, unsubscribe URL, category — as a
JSON file.

The export exists to be handed to a browser-automation tool the user chooses
and runs themselves, for senders whose unsubscribe flow needs more than a
single POST (a confirmation page, a preference center) that
`UnsubscribeService`'s one-click path does not attempt. Grokbox's own part
ends at writing the file: this view makes no network connection, never calls
`UnsubscribeService`, and never visits a link. Only senders with a resolved
`https://`/`http://` `List-Unsubscribe` target are offered; `mailto:`-only
senders are excluded, since there is nothing for a browser to open.

This does not relax ADR-0007's "a bulk verdict alone is not consent": the
recommendation is a starting selection, not an automatic one, and the user
must review the list and press Export before anything is written, exactly as
they must approve a sender before a sweep. What happens after the file leaves
Grokbox is the user's own choice, on their own machine, with their own
tooling — the same boundary Grokbox already draws at the unsubscribe URL
click today, just usable for more senders at once.

**Not done here, and not planned:** Grokbox visiting, POSTing to, or
otherwise automating any URL from this export itself; a bundled or
recommended automation tool; exporting anything beyond what
`SenderCluster` already computes on-device.

---

## ADR-0025 — User-defined categories and a not-sure band

**Status:** accepted. Settings edits the categories and the three "how sure" words; the Brief lists Not sure rows; Senders shows "Filed as"; Sweep titles a group with the category name. Mac and phone.

Two changes, both computed on the device (Mac or iPhone) and both inspired by the triage design of
[jev-mail](https://github.com/vynnlee/jev-mail) (MIT). Grokbox is GPL-3.0 and
copies none of its code; only the decision table is borrowed.

**1. Categories the user defines.** A `UserCategory` has a key
(`^[a-z0-9][a-z0-9_-]*$`, at most 32 characters), a label, a description,
up to five examples, and a `fileOutOfInbox` flag. A `CategoryTaxonomy` holds up
to 12 of them plus the three thresholds below, is validated by
`CategoryTaxonomy.validate()`, and is stored as JSON in `UserDefaults` under
`grokbox.categoryTaxonomy`. It is empty by default, and an empty taxonomy
changes nothing. `load` validates what it reads, because the stored JSON can be
edited by hand or written by another build, or by an earlier build with looser
rules. Each category is checked on its own: one that cannot be read or would
not pass, and a later one reusing a key or name, is left out and the rest
load. Thresholds that would not pass load as the standard ones: the two
action cut points together, the category confidence on its own. When a category
was left out, the Categories settings say so in one line, and the app redoes
sender recommendations so none still names it. Loading never rewrites the
stored data; the next save stores what loaded.

The local model (Apple's, or Ollama) is shown each category's key, description
and examples plus the reserved key `__review__`, and answers with one key and a
confidence, or abstains. `TaxonomyDecision.resolve` turns that answer into a
category or into nothing: a confidence below `categoryConfidence`, an unknown
key, the key `__review__` and no key all leave the sender unsorted. Labels
cannot reuse a built-in name or folder (People, Receipts, Notifications,
Newsletters, Promotions, Unsorted, Swept, Review, Not sure), so
`Grokbox/<label>` never collides with a built-in folder. A label cannot contain
"/" or be "." or "..".

The answer is stored on `SenderProfile` as `userCategoryKey` and
`userCategoryEvidence`. Per ADR-0021 these are additive optional properties, so
the schema version moves to 1.2.0 with no migration stage. A key the taxonomy
no longer has resolves to no category; the sender is asked again on the next
pass. An abstain stores a nil key with the evidence "Not sure which of your
categories fits", so it is not asked again every run until the user resets
(`SenderProfileBuilder.resetUserCategories`).

What a category does, fail-closed:

- `Recommender.recommend` applies the existing guards first: a person, an
  address you have written to, flagged mail and receipts keep their built-in
  treatment. Otherwise a category yields "File automatically" when
  `fileOutOfInbox` is true and "Keep" when it is false.
- A bulk sender in a category with `fileOutOfInbox` false is not suggested in
  Sweep at all, unless the user already has a sweep rule for it.
- A new suggestion picks its folder in this order: the sender's own custom
  folder, then `Grokbox/<label>`, then the built-in category folder.
- An approved sweep rule never takes its folder from a user category
  (`CleanupPlan.approvedFolder`): it files into the rule's custom folder, else
  the built-in category folder, and unattended maintenance builds its plan
  with no taxonomy. Without this, a model answer that arrives after approval
  would move the sender's mail to a new `Grokbox/<label>` folder the user never
  saw. When the user approves a sender that files into `Grokbox/<label>`,
  from a Sweep suggestion or with "Always sweep" or "File automatically" in
  Senders, `RuleStore.approveSweep` stores that folder as the rule's custom
  folder, which also fixes the rule's disposition at "file into folders". The
  rule then keeps doing what was approved. A sender that already had a sweep
  rule, a folder the user chose, or mail that is archived or binned instead of
  filed gets no pinned folder. A pinned folder stays on the rule if the
  category is later renamed or deleted.
- Nothing becomes automatic. A recommendation is advice, and ADR-0007 still
  holds: no sweep happens without a rule or a click from the user.

**2. A not-sure band.** The reader pass now asks the model for an action
likelihood, a whole number from 0 to 100 that Grokbox stores as 0 to 1.
`Triage.importance` decides from it:

| Action likelihood | Result |
|---|---|
| at or above `actionRequired` (0.55) | needs you |
| above `actionNotRequired` (0.20), below `actionRequired` | not sure (`Importance.unsure`) |
| at or below `actionNotRequired` (0.20) | not action: the model's own call, except that a needs-you call becomes not sure |
| none (heuristics, stubs, older answers) | the model's own call, unchanged |

`.unsure` sits between worth knowing and needs you everywhere it matters.
`SweepGuard` holds an `.unsure` message exactly as it holds a needs-you one
(ADR-0014), because a message the model could not judge is the one most likely
to be lost by a bulk sweep. `PriorityScorer` gives it 35 points, between worth
knowing (20) and needs you (50), with the reason "might need you". The inbox
digest is unchanged: it counts needs-you and worth-knowing only, and an unsure
message is in neither count.

**Why local only.** The taxonomy is free text the user wrote about their own
life ("school emails for Mia, Lincoln Elementary"). It is read by the on-device
model and stored in `UserDefaults` in the sandbox container. It adds no
network destination and no new dependency. The model sees the same inputs as
for `categorize`: sender name and address, at most three recent subjects, and
counts. Never a message body. The sender text is fenced between `<<<SENDER` and
`SENDER>>>` and the prompt tells the model to treat it as data, the same
stance as `ReaderPrompt` takes with `<<<EMAIL BODY`.

**Why the Jev fallback does not see the taxonomy.** ADR-0023 scopes Jev to one
question (what built-in kind of sender is this) and one payload (address and a
few subjects). Sending category names and descriptions would widen that payload
to text the user never agreed to share. Jev's fallback path is unchanged and
`RemoteCategorizer` has no way to receive a taxonomy.

**The limit, stated plainly.** A small local model's confidence is not a
calibrated probability. In one run on the developer's Mac the Apple on-device
model answered 100 for both a bank-statement sender and an invoice request.
That is one sample, not a measurement, but it shows the number ranks more than
it measures. The defaults (0.55, 0.20, 0.60) are starting points, to be tuned
on the demo corpus and then on real mail.

Two rules keep a bad number from losing mail. A needs-you call that a low
likelihood contradicts becomes not sure, not worth knowing, so `SweepGuard`
still holds it. And a bare 1, the one number that reads two ways, is 1%, the
lower reading. Apple's model answers in whole numbers from 0 to 100, so its 1
is 1%. Ollama answers in free-form JSON, and small models sometimes ignore "0
to 100" and answer 0.8, so `Triage.fraction(fromModelNumber:)` reads a value
strictly between 0 and 1 as a fraction. 0, 1 and anything above are percents.
A number with an explicit % sign is always a percent: "0.7%" is 0.007.
Ollama's prompt asks for an integer from 0 to 100, so a bare 1 from it is 1%.
Infinity and NaN are no answer.

A sender is assigned a category during a read pass, or when the user presses
"Sort my senders again". If the model call fails for a sender, that sender is
not asked again for 30 minutes, held in memory only, so the largest failing
senders cannot fill every pass and keep the rest unsorted. A call cut short by
Stop is not a failure. When "Sort my senders again" ends, failed or stopped,
every sender the model gave no new answer keeps the answer it had before, so a
sender in a keep-in-inbox category does not turn up in Sweep meanwhile. An
answer written during the sort is never replaced by an older one. Categories
can be edited while a sort runs, so the answers are put back against the
categories as they are then: an answer for a category deleted meanwhile is not
restored.

**Shipped with this decision.** Settings on both apps edits the categories and
the three "how sure" words. Both Brief screens have a "Not sure" section, so an
unsure message is never in the inbox without being shown. The demo reader has
a rules-based `classify`, so the demo mailbox sorts without a model.

**Not done here.** Any use of the taxonomy by the Jev fallback; reading message
bodies to categorize; automatic sweeping based on a category; tuning the
thresholds.

---
