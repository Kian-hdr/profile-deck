# Privacy

Profile Deck stores manager metadata locally. It has no analytics SDK, hosted backend or automatic diagnostic upload. It does not pool accounts or copy tokens between profiles.

Native profiles own their credentials. Profile Deck may pass an explicitly entered API key to the selected official provider login helper through standard input; the manager does not persist that key. Provider helpers may contact their service during user-requested authentication or configuration operations.

When you change a native menu bar icon choice, Profile Deck stores the desired Boolean in its manager database. While that exact native instance is closed, it uses the client's versioned configuration API to write `desktop.mac-menu-bar-enabled` in the isolated `config.toml`. An older copy of the same value in `.codex-global-state.json` is aligned only if it already exists, so the client's migration cannot undo your choice. Other settings remain in place. A running instance is never restarted or edited for this choice; Profile Deck applies a pending choice after a normal close or before its next Profile Deck launch.

The storage-efficient default opens the installed client directly. When Show profile names in the Dock is enabled, Profile Deck can make a local copy of the unchanged, signed official client under `~/Library/Application Support/Profile Deck/Named Clients`. These copies contain the provider application, not credentials, account folders or conversation histories. A copy is checked against the installed client's signature before launch. Profile Deck removes superseded manager-owned copies after their instance has closed. If copying fails, it opens the installed original with its standard Dock label.

Background capability setup uses the registered shared source and the selected profile’s provider configuration. Each profile owns its package installation and login. A read-only provider probe reports connector names, tool counts, and authorization states to an owner-only local status file. It does not record credential values or run discovered tools. Providers may require their own account sign-in or consent.

Automatic synchronization uses the registered canonical source to reconcile portable local project names, folder references and shared order, along with appearance and compatible user preferences. The manager verifies changes through scoped native operations on closed target profiles, preserves independent target-only projects and retains protected configuration recovery data. Account credentials, security trust and permission settings, remote-backed project memberships, local thread histories and usage entitlements remain isolated. Users can disable synchronization for an individual profile.

Shared instructions, skills and approved local memory documents remain at their canonical locations. They can contain private information. They are not included in the default portable export or screenshots.

Routine diagnostic events contain generic operation information, capped to seven days and 2,000 events. No prompts, conversation bodies, credentials, raw helper responses or runtime endpoints are logged. Diagnostic export strips profile names, account identity and filesystem paths.

Notifications are opt-in and can include profile labels. Sounds are off by default. Disable or mute notifications if those labels are sensitive on a shared screen.

The clipboard handoff action copies the exact reviewed work brief. When a user supplies an approved `https://chatgpt.com/share/...` link, the link is included as a reference snapshot; Profile Deck does not fetch or read it. Private Codex and ChatGPT thread links remain omitted from copied briefs. Other clipboard-accessing software may read copied content. No handoff is silently submitted.

For registered local Codex profiles, Profile Deck can install its local MCP in each isolated Codex home while that native instance is closed. When a destination agent calls the thread reader with a `codex://threads/...` link, the bundled local helper reads the manager registry, starts the source profile's official Codex reader with that profile's existing home, and returns user and assistant text to the requesting task. The reader uses credentials in place and leaves source tasks unchanged. The requesting Codex task and its provider may process the returned text as part of the user's request. Tool outputs, reasoning, attachments and live task state are excluded. The tool is unavailable to an already-running instance until it loads the new configuration after a normal close and reopen; previously opened tasks may need a new task to discover it.

The bridge's discovery tools show enabled profile labels, identifiers and observed native client presence. Local thread listings return links, titles and update times from the selected profile's official Codex reader. The local mailbox uses an owner-only SQLite file and records participating agent labels, optional reported thread links, lease times, addressed messages and receipts. Agent keys are hashed at rest and scoped to their original profiles. Messages expire after seven days and wait for the addressed agent's inbox poll. Provider account access remains scoped to the isolated clients.

## Window access

Optional macOS Accessibility access is used only for an explicit profile focus action to inspect the selected process's focused/main window, its geometry/full-screen/minimized state, and to restore/raise that window. It does not read conversation text or copy window titles. Public window metadata confirms onscreen arrival. Window references and geometry are not persisted. Permission is requested only from the Enable window access button; users grant or revoke it in System Settings.

## Account usage and organization billing

A temporary official-client account reader uses the selected profile’s existing login in place. Profile Deck requests account details without forcing token refresh and reads subscription rate limits only for a reported ChatGPT login. It never submits a task to obtain usage. The provider may perform its own normal authentication maintenance. Responses and credentials are not logged. Account identity and quota timestamps remain in the manager database. Subscription credits and earned reset entitlements are displayed only from provider observations and remain separate from API billing.

For API spending, a registered API profile can connect independently to OpenAI’s documented organization Costs API with an explicitly supplied organization Admin API key. Profile Deck validates read-only costs access before storing the credential in its own per-profile Keychain item. The app does not reuse credentials from other applications, infer a billing account from a profile name, or disclose keys in logs, exports, or the MCP. The read covers organization-level daily and month-to-date costs in UTC. Credit wallet balance is distinct from costs and remains unavailable without a separate verified current wallet observation. Cached data is not presented as current. Disconnect removes the Profile Deck credential, not the provider's key.

## Software updates

The bundled Sparkle framework supports automatic discovery for builds configured with a qualified app-specific HTTPS signed distribution feed. Installation requires user confirmation. It does not send profile contents, conversations, API keys or shared documents. Sparkle system profiling and JavaScript are disabled. Local candidates with no qualified feed configured keep network update checks disabled. The first feed must be qualified against exact signed distribution artifacts and a real preserved-data upgrade before publication.
