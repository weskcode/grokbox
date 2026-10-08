# Changelog

All notable changes to Grokbox are recorded here. The format follows
[Keep a Changelog](https://keepachangelog.com/en/1.1.0/); versions follow
[Semantic Versioning](https://semver.org/).

## [Unreleased]

### Added
- Your own sender categories, in Settings after the cleanup policy. Give a
  category a name, a one-sentence description and up to five examples, and
  choose whether its senders are suggested for filing out of the inbox. The
  on-device model files each sender into one of them or says it is not sure,
  from the sender and a few subjects only. Your categories stay on this
  device and the Jev fallback never sees them. Nothing is swept without your
  approval: senders in a category you keep in the inbox are not suggested in
  Sweep, and a sender you approved keeps filing into the folder you approved.
  Three menus in words ("Only a little sure", "Fairly sure", "Very sure") set
  how sure the model has to be, and "Sort my senders again" asks it again for
  every sender. Senders shows "Filed as Finance (82%)", and on the
  Mac a strip with Not sure first. Sweep titles a group with your category
  name. Phone and Mac. See ADR-0025.
- A "Not sure" section in the Brief, under Now and Then and above Worth
  knowing. The model rates how clearly a message asks something of you. A
  middle score, or a low one that contradicts its own "needs you", marks the
  message "Not sure" instead of guessing. Each row says why, and has "Needs
  me" (counts it as needing you, so it joins Now or Then)
  and "Not for me" (moves it to Worth knowing; it is never hidden), with Undo.
  Not sure messages take no Now slot. Sweep holds them back like ones that
  need you and says how many.
- STARTTLS, which Proton Mail Bridge uses by default and many servers offer
  on port 143. The upgrade is required: if a server does not offer it,
  refuses it, sends data before encryption starts, or presents a certificate
  that does not verify, Grokbox disconnects before sending the password. New
  Bridge accounts now default to it.
- New mail can start a tidy-up. With automatic tidy-up on, "Also when new mail
  arrives" keeps one read-only connection per account listening to its inbox
  (IMAP IDLE). A pass runs about 20 seconds after mail arrives, never within
  five minutes of the last one. Mail leaving the inbox does not count.
- The message reader warns about suspicious links above the text, using
  Thunderbird's checks: link text naming one site but going to another,
  lookalike (punycode) hosts, IP addresses in any disguise (decimal, hex,
  octal, IPv6), and forms that post what you type.

### Changed
- "Erase everything Grokbox knows" also forgets your categories and how sure
  you asked Grokbox to be.
- The app lock locks again when Grokbox is hidden, the screen locks, or the
  Mac sleeps, and on iPhone whenever it goes to the background. It used to
  lock once per launch. The menu-bar summary is hidden while locked.
- Message bodies are decoded properly: nested multiparts, attachments
  skipped, and each part read in its own charset (ISO-8859-1, Windows-1252,
  Shift_JIS and the rest) instead of always as UTF-8. The reader and the
  model both see the difference.
- Accessibility: the Sweep checkbox names its sender; Brief, Sweep and
  Activity buttons say which message or sender they act on; section titles
  are headings; controls stay in place (disabled) while work runs, and its
  end is announced; the Senders filters report whether they are on; Add
  Mailbox reads out errors; the reading-model choice is a real radio group.
- Setup runs the moment an account is added: it confirms the password was
  accepted, says what it found on the server, asks how much mail to look at
  and how tidy you want things, then indexes and reads while showing progress
  — and ends with what it found. Re-runnable from the account's context menu.
- An account that has never synced now says so in the sidebar and offers to
  get started, instead of showing an empty screen.
- In-app instructions for every provider's app password, with a button that
  opens the right page. Gmail, iCloud, Yahoo, Fastmail, Outlook and Proton,
  matched by provider or by server name.
- Per-sender overrides: tell Grokbox where one sender's mail goes regardless of
  your policy ("always bin this shop"), and whether it may ever be
  unsubscribed from automatically — in both directions, so a sender can be
  exempt under Thorough or opted in under Gentle.
- Cleanup settings: three named approaches (Gentle, Balanced, Thorough) plus
  individual dials. Choose where swept mail goes — filed into folders,
  archived, or moved to the provider's Trash — separately for promotions;
  protect recent mail and the newest few from each sender; and let Grokbox
  unsubscribe automatically from senders that clearly qualify. Every policy
  states in a sentence what it will do, above the Sweep button.
- UI tests for the phone app (tabs, swipe to Done, Undo, search, Sweep,
  Settings), run in CI on a simulator.
- A rules-only demo reader (`--stub-model`) so demos, screenshots and tests
  behave identically on machines where the on-device model cannot run.
- An iPhone and iPad app, sharing the same engine and store layout: the Brief
  with swipe-to-Done and swipe-to-Later, Senders with rules and unsubscribe,
  Sweep with per-sender toggles, Activity with Undo, Settings with export.
  Reads with Apple's on-device model; Ollama is a Mac-only option.
- Mailbox menu with keyboard shortcuts: Add Account ⌘N, Read New Mail ⌘R,
  Index ⌘I, Tidy Up Now ⌘T, Where Things Stand ⌘⇧S, Stop ⌘., Settings ⌘,.
  Help menu links to the privacy inventory, threat model and issue tracker.
- Update Password on an account (sidebar context menu, or the button that
  appears when a sync fails on sign-in) — no need to remove the account and
  lose its history.
- The Brief shows one row per conversation; Done and Later act on the whole
  thread.
- VoiceOver: rows in the Brief, Senders and Activity read as sentences; every
  icon-only control has a label; the "why here" line meets contrast.
- Plain IMAP servers are first-class: folders are created with the server's
  own hierarchy delimiter and namespace prefix, mailbox names in modified
  UTF-7 are decoded and encoded, the Sent folder is found by special-use flag
  or by its name in twenty languages, and archives done by MOVE are undoable
  when the server reports the new message IDs (COPYUID).
- A generic-server flavour of the demo mailbox, and end-to-end tests of every
  feature against it and a Courier-style `INBOX.`-prefixed server.
- Transport handshake tests against Gmail, iCloud, Outlook, Yahoo and Fastmail.
- Settings → Your data: export accounts (without passwords), rules, the action
  log and saved digests as JSON; import rules from an export.
- Unsubscribe requests are refused unless the target is an HTTPS URL on a
  public host, and follow at most one redirect under the same rule.
- Versioned SwiftData schema with a migration plan; the store now recovers
  from an unreadable database instead of failing to launch.
- Threat model, security policy, contributing guide, and an audit against the
  Privacy Guides criteria.
- Continuous integration on GitHub Actions (macOS 26).

### Fixed
- Removing an account left its sweep rules behind. Rules are global on
  purpose, but a rule about a sender no remaining account receives from is
  dead weight, and sweep rules from a removed demo mailbox stayed live against
  a real one. They are dropped on removal, and Settings offers to clear any
  that are already stranded.
- The section switcher no longer draws a highlighted rectangle under the
  pointer. It was a segmented picker, whose segments light up individually on
  hover; it is now labelled buttons inside the toolbar's own glass capsule,
  so the only thing that moves under the pointer is the pointer.
- Mail whose value expires — verification codes, password resets, security
  alerts, delivery notices — no longer climbs the Brief as it ages. A
  three-month-old one-time code was ranking above a live question, because
  unanswered mail is scored as more pressing over time and nobody had told the
  scorer that some mail is worth nothing after a day. Found on a real mailbox.
- Removing an account left its sweep rules behind, so rules from a deleted
  demo mailbox could still apply to a real one.
- The Sweep button promised a message count that ignored the policy's own
  guards. It now previews them, so the number shown is the number that moves,
  and says how many are being held back.
- The phone's Sweep screen kept a plan built before indexing finished, so a
  full mailbox could read as "nothing to sweep".
- "Erase everything Grokbox knows" left the settings behind, including the
  cleanup policy.
- A model that failed on every message was reported as "nothing new to
  read". The tidy-up now says reading failed, and why, in plain words.
- IMAP deadlines now tear the connection down, so a silent server can no
  longer stall the engine for the rest of the session.
- Stop now cancels indexing, reading, sweeping and tidy-up, including a
  command parked on an unresponsive server.
- Undo compares the mailbox's UIDVALIDITY recorded at sweep time against the
  live value, so a renumbered mailbox can no longer be undone against the
  wrong messages.
- Idle CPU usage: a menu-bar binding loop that kept one core busy.
- Main window not appearing at launch on macOS 26.

## [0.4.0] — 2026-09-06

First public source release.
