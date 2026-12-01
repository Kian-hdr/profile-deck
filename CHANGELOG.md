# Changelog

## 0.3.0 (build 46, local)

A compact profile switcher with one-click activation, nickname and color editing across the manager and switchers, usage meters and Settings in the same window, and Dock presence while the manager is open. Shared capability setup runs in the background, with per-profile provider status available through the local CLI.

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
