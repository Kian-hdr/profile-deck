<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="docs/assets/README_Wordmark_Dark.svg">
    <img src="docs/assets/README_Wordmark_Light.svg" width="300" alt="Profile Deck">
  </picture>
</p>

<p align="center">A native macOS companion for separate ChatGPT and Codex profiles.</p>

<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="Design/ProfileDeckIconPreviewDark.png">
    <img src="Design/ProfileDeckIconPreview.png" width="96" alt="Profile Deck app icon">
  </picture>
</p>

<p align="center">
  <a href="https://github.com/Kian-hdr/profile-deck/releases/download/v0.3.0/Profile-Deck-0.3.0-arm64.dmg"><img src="docs/assets/downloads/Download_macOS_Single.svg" width="240" height="48" alt="Download for macOS"></a>
</p>

<p align="center">
  <a href="https://github.com/Kian-hdr/profile-deck/releases/download/v0.3.0/Profile-Deck-0.3.0-arm64.dmg">DMG for Apple silicon</a> · macOS 26+ · 0.3.0 preview (build 59)
</p>

<p align="center">
  <a href="#install">Homebrew</a> · <a href="https://github.com/Kian-hdr/profile-deck/releases/tag/v0.3.0">Release notes</a>
</p>

Profile Deck manages separately installed official ChatGPT and Codex clients. Each profile keeps its own sign-in and runtime data. Use the manager, menu bar or floating tabs to switch profiles and see available usage.

![Profile Deck manager with three demo profiles](docs/assets/screenshots/profile-manager.png)

<details>
<summary>Settings screenshot</summary>

![Profile Deck Settings showing startup, appearance and floating-tab controls](docs/assets/screenshots/settings.png)

</details>

## Install

Open the Developer ID-signed, notarized DMG and move **Profile Deck.app** to Applications. The [Homebrew tap](https://github.com/Kian-hdr/homebrew-apps) uses the same installer.

```sh
brew install --cask kian-hdr/apps/profile-deck
```

The current source is v1.0.0. The public download above is the previously released 0.3.0 preview. That preview has verified core manager, keyboard, switching and local MCP workflows. Dedicated Apps and Spotlight search, full-screen window arrival, physical hover and drag animation, and hosted Gmail authorization are still under evaluation.

For an agent-guided installation, copy the [setup prompt](SETUP-PROMPT.md) into
an agent with access to your Mac. The official ChatGPT/Codex client is installed
separately; Profile Deck does not bundle it or anyone's account credentials.

## Current capabilities

Thin, color-coded subscription usage bars show remaining allowance, including weekly and 5-hour limits where present. Provider-reported subscription credits and earned usage-reset entitlements are distinct. Model-specific limits retain their own labels and reset times. API profiles can connect directly to OpenAI’s official organization Costs API using a per-profile Admin API key stored in Keychain. Today and month-to-date are UTC and shown only when fresh. A credit wallet is separate and unavailable without a verified direct observation.

Native task observation and direct cross-profile task submission still require a verified per-instance transport. The adapter displays task status as unavailable and offers copy-and-open handoffs. It never resumes another task to manufacture monitoring data.

## Requirements and build

- Apple silicon Mac running macOS 26 or later.
- The official ChatGPT/Codex macOS client, installed separately. Runtime
  compatibility is checked before Profile Deck acts on a native instance.
- To build from source: Xcode 26 or newer, the macOS SDK, and XcodeGen
  (`brew install xcodegen`).

```sh
./script/test.sh
./script/build_and_run.sh --build
```

The build-only command leaves any installed Profile Deck process running.
After quitting that process normally, the script can launch a development
build. `--demo` opens synthetic profiles for screenshots, and `--demo-scale`
opens 50 synthetic profiles with 1,000 metadata records. Runtime dependencies
are Apple frameworks, system SQLite, and the bundled Sparkle update framework;
no Python or Node runtime is shipped.

## Profile manager

Open Profile Deck from Applications, Spotlight, the menu-bar switcher, or the floating tabs. Click to select a profile. Double-click anywhere in the row or press Return to open it. The labeled **Open** or **Switch To** button does the same thing. **Add Profile** creates isolated folders and automatically connects eligible shared resources. Choose existing folders or turn off automatic connections when needed. Choose how to sign in from the native ChatGPT/Codex client. Use **Edit** to change a nickname or color and **Quit** to close a running profile. Profile colors are visible in the manager, menu bar, and floating tabs. Drag a profile row to reorder it. Right-click a profile to remove its registration. Profiles and Settings share one window. Command–Comma selects the Settings tab.

The manager checks for already-running registered profiles when Profile Deck starts or its window reopens. It identifies each instance by its separate profile folders. To connect an API profile, enter an organization Admin API key in Edit; Profile Deck validates costs access and stores the credential in its own Keychain, independent of native client login. Daily and monthly costs are organization totals, not per-profile task spend. Unavailable readings remain explicitly unavailable.

Profile Deck stays available from the menu bar when the manager window closes. Its Dock icon is visible while the manager is open or while the floating tabs are parked in the Dock.

### Desktop versions

Open **Add Profile** or **Edit Profile** and choose a **Version**. Latest follows the normal system installation. Type a version or choose from recent OpenAI releases; Profile Deck recommends the closest listed versions, automatically downloads a missing desktop bundle and checks its signature. A version change to an existing profile is queued until the client normally closes and the profile next opens. Profile Deck checks for remaining provider processes and creates a verified same-account recovery copy before applying an override. It never copies account logins between profiles.

**Versions** is an inventory of retained releases, their bundled Codex versions, and the profiles using them. Open an assigned profile from its row. Use the options menu to assign that version to another profile, create a separate profile, verify its signature or run a read-only CLI execution probe. Click the qualification label to give a build a personal name and record its dated status and notes. A successful signature check or launch alone does not prove authenticated tool execution.

The official recent-release feed is `https://persistent.oaistatic.com/codex-app-prod/appcast.xml`.

### Local MCP management

In **Settings → MCP connection**, choose **Copy JSON** for a ready-to-paste configuration, or **View Configuration** to preview and copy JSON or Codex TOML. The bundled stdio bridge automatically uses the canonical enabled profile, falling back to the oldest enabled registration. Merge the configuration into a trusted local agent’s MCP settings on the same Mac and reconnect that agent.

The signed local MCP bridge exposes the same profile and version operations used by the manager. It validates the originating registered profile and returns structured results. Use `tools/list` on a fresh connection for the current schema.

| Area | MCP operations |
| --- | --- |
| Profiles | List registered profiles and status, create a separate profile, adopt existing folders, edit settings, reorder, and remove registration while preserving account files. Open, activate, normally quit, and apply a pending version through a normal restart. |
| Versions | List installed and recent releases, import, download, verify, qualify and name, assign a release, reorder, and run an isolated execution probe. |
| Usage and billing | Read dated usage observations, request a cost refresh, inspect provider connection status, disconnect an existing local billing credential, and open the secure native profile editor. |
| App settings | Read and update preference settings, floating tabs, profile startup behavior, native menu icons, and login-item state through supported macOS APIs. |
| Coordination | Discover registered instances, list and read authorized local threads, register agents, send and acknowledge local coordination messages. |

For manager-backed changes, pass a unique `request_id` and poll `profile_deck_version_request_status` until it returns a terminal receipt. Reusing the same ID for the same request is safe; a conflicting request is rejected. Existing ChatGPT sessions and account data are preserved. Native provider sign-in, secure key entry, permission grants and any required system confirmation stay in their supported UI. MCP arguments and receipts never carry billing/API key values. The bridge has no force-quit or data-deletion operation. If a Codex session predates an updated signed bridge, a new session or normal reconnect is needed to discover new tools.

### Background capability setup

New profiles default to **Sync automatically** in Add/Edit. Profile Deck takes portable project roots, order, project display metadata, supported appearance themes and user preference fields from the registered canonical source. It reconciles closed targets before opening and in the background, retains independent target-only projects and applies supported native operations. Account sign-in, chat histories, credentials, remote-backed project associations and account-specific settings remain isolated. If a retained client does not support a setting, synchronization reports the pending field rather than blocking the native open.

Profile Deck checks the registered shared source at startup and after profile or source changes. It links missing shared skills, installs enabled packages from their provider marketplace for each eligible profile, and reconciles eligible HTTPS MCP definitions plus explicitly shared local definitions. Existing profile-specific settings and explicit disables take precedence. Changes that require a closed native client wait until it closes normally.

Each account uses its own existing authorization. A provider may require an account sign-in to connect a server for the first time. Run `./script/capability_status.sh` to see installation, tool discovery, and authorization evidence separately. A receipt or a reported OAuth token does not prove a tool works in an active task.

## Full-screen switching

Tabs follow the profile's focused/main window, preserving its full-screen state. In Settings → Full-screen switching, choose **Enable window access** and allow Profile Deck in macOS Accessibility settings for window targeting. With one unambiguous native window, ordinary app activation can still work without this access. With several windows, missing permission or ambiguous window identity is reported instead of claiming the requested Space arrived.

Profile Deck stays in the menu bar after the manager window closes. Minimizing the strip temporarily shows a Profile Deck Dock icon; click it or choose **Restore tabs** from the menu bar to return to the same strip. Open the manager from the menu bar or the strip's green control. Floating tabs remain optional and can join other applications' full-screen Spaces. The global Mission Control Space-switching preference is never modified.

Settings → General offers high contrast for the floating tab bar only. The manager and menu-bar popover retain their normal native appearance. Existing high-contrast choices carry over to the tab bar.

Settings → General also controls each native ChatGPT instance's menu bar icon, with an all-instances switch. Profile Deck's own menu bar icon stays available. A running instance shows **Pending close** after a change; close it normally and Profile Deck saves the choice before its next launch. The setting lives in that instance's isolated Codex home and is loaded by the native client on launch. These controls are for the installed macOS client version tested with this build; a future native update may require compatibility work.

The floating strip uses one fixed-height row. Tab widths adapt within the display bounds; an explicit overflow menu keeps very large sets reachable. A closed tab is muted but remains enabled to open its verified instance; a running tab stays normal and focuses that instance. Opening, unknown and unresponsive states are labelled separately and never presented as closed. Red hides the strip, yellow parks it in the Dock, and green opens the manager. The yellow action uses a temporary app Dock icon because macOS does not miniaturize this borderless panel as a normal window. Right-click for tab visibility, ordering and strip options. Hiding or closing the strip updates the menu's Show tabs control immediately.

Double-click a running profile tab to choose **Quit instance**, or use the same action in its right-click menu. Profile Deck requests a normal quit from that exact verified native process; the native app handles unsaved-work prompts. When it exits, the tab and menu profile heading dim. Native launch and quit events trigger quick status checks with bounded retries, and a lightweight check runs every 10 seconds if an event is missed.

A single tab click selects immediately. Keyboard focus no longer draws a second selection-looking outline around another tab.

### Local agent coordination

Profile Deck prepares its MCP server for newly registered Codex homes. A fresh Codex session can discover enabled profiles with `list_profile_deck_instances`, find local tasks with `list_profile_deck_threads`, and read an exact link with `read_local_thread`. Detected native clients and participating agents have separate status. An already-running client can pick up configuration changes after its normal close and reopen.

For joint work, participating agents register with `register_profile_deck_agent`, find peers with `list_profile_deck_agents`, and address a message to the selected agent ID. A recipient reads its inbox and acknowledges receipt. A sender can repeat the same request ID to check receipt without duplicating the message. Keep the per-agent key private and refresh the 15-minute lease while participating. Queued messages remain local and are available when the recipient checks its inbox.

Profile Deck opens the installed official client directly by default, avoiding per-account application copies. Settings → Storage offers **Show profile names in the Dock** when distinct Dock labels are useful. This opt-in creates unchanged, OpenAI-signed APFS clones under Profile Deck's Application Support folder. Copies are verified against the installed client; obsolete versions are pruned after a validated cache hit or a new copy. Existing running instances retain their current Dock labels until normally closed and reopened. Turning the option off avoids future copies; existing copies remain until separately cleaned while closed. Account authentication and histories stay isolated in either mode.

Manual order is stored once and is shared by the manager, menu and floating strip. Drag rows in the manager to set their order. Other sorts are temporary views and cannot silently rewrite the saved order; filtered drags reorder only the visible slots.

The real two-profile full-screen visual acceptance check remains pending; see the verification record.

## Daily use

Settings is a tab in the manager. General, Notifications and Privacy share that window; Command-comma and the menu-bar Settings action open the same page. Opening Profile Deck presents its manager window, with menu-bar access retained.

Open Profile Deck at login is enabled by default on a new installation. The Startup section shows the actual macOS status and a Login Items link when approval is needed. Existing preferences are preserved during updates, and disabling startup remains respected on subsequent launches. Native profile startup is a separate opt-in below it.

Each profile's menu-bar card shows a prominent earned reset-credit badge only when the signed-in provider reports one or more currently available credits. Zero, missing and stale counts leave the badge hidden. The badge is separate from the scheduled quota-window reset above the usage bar, and Profile Deck never redeems credits automatically. Profiles using the same verified sign-in are marked as shared.

- Control–Option–Space is the default global shortcut; change it in Settings if occupied. Command–K or the menu also opens quick switch. Global hardware-shortcut delivery still needs a physical keyboard check.
- Closing a floating tab hides its shortcut, not its native instance.
- Quitting Profile Deck leaves native instances running and stops companion monitoring.
- Use **Quit Profile Deck** from the app menu to quit the companion.
- Shared package/configuration changes defer when an affected instance is running.
- For a local Codex task, give another enabled Profile Deck instance its `codex://threads/<thread-id>` link and ask it to use the `read_local_thread` tool. The tool reads user and assistant text from the registered source home, in pages for long threads. It omits reasoning, tool output, attachments and live task state. Profile Deck installs the tool when each native instance is closed; running instances retain their current tool set until a normal close and reopen, and an existing task may need to be recreated to discover it. Cloud-only tasks and private `chatgpt.com/c/...` links are not supported by this reader.

## Data and recovery

Manager state lives in `~/Library/Application Support/Profile Deck`. Existing native roots stay where they are. The local database stores manager metadata, not account credentials or full conversation histories. See [privacy](PRIVACY.md) and [recovery](docs/RECOVERY.md).

Portable export includes profile labels and desired integration identifiers, not authentication, runtime state, shared document contents or source paths. Import remaps new directories and never imports logins.

Settings → About shows the installed version, creator, app icon and license. Settings → Software updates uses Sparkle for automatic update discovery in configured signed distribution builds. The release pipeline prepares signed update metadata using the app-specific Keychain identity; publish the first signed feed only with a qualified matching release and an actual upgrade test. Local candidate builds omit the feed until that qualification.

## License and distribution

Profile Deck is GPL-3.0-only. Original work is copyrighted by Kian Konrad. See [LICENSE](LICENSE), [third-party notices](THIRD_PARTY_NOTICES),
and the [dependency inventory](docs/DEPENDENCIES.md). Provider applications
and independently installed plugins retain their own licenses. No provider
endorsement is implied. Report security issues through
[private vulnerability reporting](https://github.com/Kian-hdr/profile-deck/security/advisories/new).
Review any diagnostic report locally before sharing it.

### Choose menu-bar usage previews

Right-click an account in the menu card, or use Profiles → Details → Menu-bar usage. Turn Show usage preview off to hide that account's usage, or choose individual limits such as Codex Weekly and Spark 5-hour. Choices persist across restarts; turning the preview off retains individual selections. These controls only change the menu display, not usage monitoring or alerts. The menu footer offers Open manager and a direct Show tabs / Hide tabs button. Settings remain in the manager; quit the companion through its normal application menu or Command-Q.

### Profile-switching repair (0.1.8)

Activation now prepares window targeting before acquiring focus, verifies the foreground process, and permits one bounded retry. An already-active profile is left alone. If macOS rejects both AppKit requests, an isolated public Process Manager compatibility bridge can address the exact process; that legacy path is deprecated and requires continued compatibility testing. Identity checks and cancellation apply before each request. Automatic startup is not marked as a direct user gesture.

Full-screen window identification still requires Accessibility when multiple native windows are present. Enable Profile Deck in System Settings → Privacy & Security → Accessibility to complete that setup. Process activation alone is not reported as verified arrival at a particular full-screen window. Existing account instances are never restarted as a switching repair.
