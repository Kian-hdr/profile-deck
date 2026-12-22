# Changelog

## 1.0.0 (build 78, local candidate)

- Organize app state orchestration by profile lifecycle, usage, synchronization, versions, manager requests, handoffs and preferences while preserving one registry owner.
- Separate configuration planning, recovery storage, native provider transport and portable project catalogue reconciliation into focused components.
- Split the local MCP server into protocol, scoped registry, thread reading, coordination, management schema, execution and safe response projection while preserving the 41 existing tools.
- Extract profile and version cards, menu presentation and native usage reading; organize persisted domain types by responsibility.
- Use installed bundle identity consistently in About and diagnostic exports.

## 0.4.0 (build 77, local candidate)

- Retain and verify multiple signed ChatGPT desktop builds, with bundled Codex version and editable qualification records.
- Select Latest or a recent/typed version in Add or Edit Profile; missing verified releases download automatically. Existing profiles queue version changes until the next safe open with a same-account recovery copy; Versions shows their assignments, names and qualification.
- Use a native editable version combo box, grouped profile account rows, system usage controls, and single-column version disclosures with associated profiles.
- Simplify drag reordering with a stable identity collection, remove drag grips, make full version headers clickable, and align profile editor fields.
- Persist version card ordering using the same in-place reorder interaction. Refine expanded profile rows, native glass actions, and reset countdowns.
- Replace the retired billing-cache integration with independent OpenAI organization Costs access, per-profile Keychain authorization and timestamped verified dashboard observations.
- Keep the version field unhighlighted on focus and after choosing a version while retaining autocomplete.
- Add a compact MCP connection row with direct JSON copy, a native readable JSON/TOML configuration sheet, and an automatically selected registered caller.
- Synchronize portable native project definitions, folder roots and order, themes and settings under the existing default-on synchronization switch; initialize new shared paths before provider startup.
- Show remaining subscription allowance, verified purchased credits and available reset credits separately.
- Restore MCP copy labels after two seconds, and add About and software update settings with light and dark icon renditions.
- Prepare product-specific Sparkle signing and the signed release update metadata pipeline.
- Extend the signed local MCP with profile management, version ordering, native lifecycle, preferences, usage and billing controls, using authenticated caller-bound receipts and the same manager operation paths.


## Unreleased

- Added open, switch, edit, and quit actions to the profile row context menu, with actions shown for the selected profile’s state.
- Reduced background profile inspection work by avoiding full argument-buffer copies and scanning native windows once per refresh.
- Build the Apple silicon release with size optimization.

## 0.3.0 preview (build 59)

- Reworked the profile manager with an integrated Settings tab, keyboard navigation, drag ordering, and explicit Open and Closed states.
- Added Closing feedback and exit verification for the selected client. A stalled normal quit can offer a separately confirmed Force Quit.
- Reduced foreground switching delay when the initial AppKit activation request is rejected.
- Separated observed API credit balance and check time from monthly spend.
- Expanded the local MCP bridge with profile and thread discovery, inbox-based agent messaging, and exact caller binding. New profiles automatically receive the bridge.
- Preserved per-profile sign-ins, isolated histories, and the optional floating tabs.

## Local repair (28 Sep 2026)

The installed ChatGPT client moved its Codex helper into `codex-cli/bin`.
Profile Deck now resolves both that location and the earlier bundle layout for
usage reads, profile setup, integrations, MCP login commands and local thread
reading. This repair was installed locally; it is not a public release.

## 0.2.6 (build 38, local candidate)

The floating strip's yellow control now parks it behind a temporary Profile
Deck Dock icon; clicking the icon or choosing Restore tabs returns the same
strip with its position and tab selection. A bundled read-only MCP tool lets a
new Codex task in one configured local profile read user and assistant text
from another registered profile's `codex://threads/...` link. Existing profiles
are enabled as they close normally; running native instances are not restarted.

## 0.2.5 (build 37, local candidate)

Floating tabs now select on the first click without an extra keyboard-focus
outline around another profile. Switching a running instance skips a redundant
process inspection before activation. Settings adds individual and all-instance
controls for the native ChatGPT menu bar icons. A running instance shows a
pending choice until it closes normally; the choice is saved through the
client's versioned configuration API before the instance next opens.

## 0.2.4 (build 34, local candidate)

Native instance launch and termination now refresh the manager, menu and
floating tabs promptly, with bounded retries and a lightweight periodic check.
Closed instances dim again without waiting for account usage polling. A running
floating tab offers a graceful Quit instance action on double-click or
right-click. Newly opened profiles use an unchanged, signed local copy of the
official client named for the profile, so its Dock tile is identifiable.
Already running instances gain the name when normally closed and reopened.

## 0.2.3 (build 33)

The dark app icon now uses Icon Composer's System Dark background in place of
the custom navy fill. The blue layered cards remain distinct against the
neutral dark surface. The light and monochrome appearances remain available.

## 0.2.2 (build 32)

Profile Deck now includes separately composed light and dark app icon
appearances. The light icon uses a pale blue background; the dark icon keeps
the navy background. The blue profile cards remain legible in both.

## 0.2.1 (build 31)

First public direct-download release. Profile Deck provides a native manager,
menu-bar switcher, optional floating tabs, profile-specific client launch and
usage previews, reviewed configuration actions, MCP sign-in routing and
copy-and-open handoffs. It preserves separate provider credentials and histories.
The editable Icon Composer artwork uses blue cards on a dark navy background,
with system-generated dark and monochrome appearances.

This release removes installation-specific profile discovery defaults from the
public source and disables the unpublished in-app update feed. Future releases
can be installed through GitHub or Homebrew. See the release notes for tested
versions and remaining UI and provider-compatibility limits.
