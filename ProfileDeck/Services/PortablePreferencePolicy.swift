import Foundation

enum PortablePreferencePolicy {
    struct Plan {
        let changes: [String: JSONValue]
        let previous: [String: JSONValue]
        let deferredDetail: String
    }

    // Automatic preferences deliberately exclude instructions and service tier.
    // Instruction content retains its existing shared-file/review workflow, and
    // service tier can change provider billing rather than just presentation.
    private static let automaticPortablePreferences: Set<String> = [
        "model", "model_reasoning_effort", "model_verbosity", "model_reasoning_summary", "personality",
    ]
    // Build 42895 (Codex 0.178.0-alpha.5) passed an isolated, empty user-layer
    // batch write and readback of all supported preference and appearance leaves.
    // The provider independently verifies the signed bundle identity before RPC.
    static let qualifiedRetainedPreferenceBuilds: Set<String> = [
        "7d1b2a23126e08e0f0519839aa061f8010164c5cc761da4cf28eb258e0853ac1",
    ]
    private static let appearanceScalars: [String] = [
        "desktop.appearanceTheme", "desktop.appearanceLightCodeThemeId",
        "desktop.appearanceDarkCodeThemeId", "desktop.appearanceDiffMarkerStyle",
    ]
    private static let portableDesktopBooleans: Set<String> = [
        "desktop.appshotSoundEnabled", "desktop.composerPlainTextMode", "desktop.default-workspace-full-view",
        "desktop.dictationPlaybackDuckingEnabled", "desktop.show-context-window-usage",
        "desktop.toys-audio-visualizer-enabled", "desktop.toys-confetti-enabled", "desktop.usePointerCursors",
    ]
    private static let portableDesktopTokens: Set<String> = [
        "desktop.conversationDetailMode", "desktop.notifications-turn-mode", "desktop.open-link-in-target-preference",
    ]
    private static let chromeLeaves: [String] = [
        "accent", "accentSource", "contrast", "ink", "opaqueWindows", "surface",
        "fonts.code", "fonts.ui", "semanticColors.diffAdded", "semanticColors.diffRemoved", "semanticColors.skill",
    ]

    static func plan(profile: Profile, world: SharedWorld, sourceValues: [String: JSONValue], targetValues: [String: JSONValue]) -> Plan {
        let selected = Set(world.managedPreferenceKeys).intersection(automaticPortablePreferences)
        let chromePaths = ["desktop.appearanceLightChromeTheme", "desktop.appearanceDarkChromeTheme"].flatMap { group in
            chromeLeaves.map { "\(group).\($0)" }
        }
        let desktopPreferences = portableDesktopBooleans.union(portableDesktopTokens).union(["desktop.followUpQueueMode"])
        let paths = selected.sorted() + appearanceScalars + desktopPreferences.sorted() + chromePaths
        let canCreateAbsentLeaves = profile.clientVersionID.map { qualifiedRetainedPreferenceBuilds.contains($0) } ?? true
        var changes: [String: JSONValue] = [:]
        var previous: [String: JSONValue] = [:]
        var deferred: [String] = []
        for path in paths {
            let sourceValue = SharingService.value(in: sourceValues, key: path)
            // Never delete target values merely because the source lacks a key.
            guard sourceValue != .null else { continue }
            guard validPortablePreference(sourceValue, path: path) else {
                deferred.append(path); continue
            }
            let targetValue = SharingService.value(in: targetValues, key: path)
            if SharingService.equal(sourceValue, targetValue) { continue }
            // Older retained clients may not support settings their native user
            // layer does not expose. A known existing leaf is compatibility
            // evidence; do not fabricate absent settings in a retained client.
            if !canCreateAbsentLeaves && targetValue == .null {
                deferred.append(path); continue
            }
            // Never overwrite an unknown parent representation or capture its
            // contents in a recovery record. Unknown target-only leaves stay.
            guard portableParentObjectsCompatible(targetValues, path: path),
                  targetValue == .null || validPortablePreference(targetValue, path: path) else {
                deferred.append(path); continue
            }
            changes[path] = sourceValue
            previous[path] = targetValue
        }
        let deferredDetail = deferred.isEmpty ? "" : " Deferred settings lacking valid source or target compatibility evidence: \(deferred.sorted().joined(separator: ", "))."
        return Plan(changes: changes, previous: previous, deferredDetail: deferredDetail)
    }

    private static func portableParentObjectsCompatible(_ values: [String: JSONValue], path: String) -> Bool {
        let parts = path.split(separator: ".")
        for depth in 1..<parts.count {
            let parent = SharingService.value(in: values, key: parts.prefix(depth).joined(separator: "."))
            if parent != .null && parent.object == nil { return false }
        }
        return true
    }

    private static func validPortablePreference(_ value: JSONValue, path: String) -> Bool {
        func token(_ text: String?) -> Bool {
            guard let text, text.range(of: #"^[A-Za-z0-9][A-Za-z0-9._-]{0,99}$"#, options: .regularExpression) != nil else { return false }
            let lower = text.lowercased()
            return !lower.hasPrefix("sk-") && !lower.hasPrefix("sk_") && !lower.hasPrefix("bearer")
        }
        func color(_ text: String?) -> Bool {
            guard let text else { return false }
            return text.range(of: #"^#(?:[0-9A-Fa-f]{3}|[0-9A-Fa-f]{4}|[0-9A-Fa-f]{6}|[0-9A-Fa-f]{8})$"#, options: .regularExpression) != nil
        }
        if portableDesktopBooleans.contains(path) { return value.bool != nil }
        if portableDesktopTokens.contains(path) { return token(value.string) }
        switch path {
        case "desktop.followUpQueueMode": return ["queue", "steer"].contains(value.string ?? "")
        case "model": return token(value.string)
        case "model_reasoning_effort": return ["none", "minimal", "low", "medium", "high", "xhigh"].contains(value.string ?? "")
        case "model_verbosity": return ["low", "medium", "high"].contains(value.string ?? "")
        case "model_reasoning_summary": return ["none", "auto", "concise", "detailed"].contains(value.string ?? "")
        case "personality": return ["none", "friendly", "pragmatic"].contains(value.string ?? "")
        case "desktop.appearanceTheme": return ["system", "light", "dark"].contains(value.string ?? "")
        case "desktop.appearanceLightCodeThemeId", "desktop.appearanceDarkCodeThemeId", "desktop.appearanceDiffMarkerStyle":
            return token(value.string)
        default:
            guard let group = ["desktop.appearanceLightChromeTheme.", "desktop.appearanceDarkChromeTheme."].first(where: { path.hasPrefix($0) }) else { return false }
            switch String(path.dropFirst(group.count)) {
            case "accent", "ink", "surface", "semanticColors.diffAdded", "semanticColors.diffRemoved", "semanticColors.skill": return color(value.string)
            case "accentSource": return ["custom", "system", "default", "theme"].contains(value.string ?? "")
            case "contrast":
                guard case .number(let number) = value else { return false }
                return number.isFinite && number.rounded() == number && (0...100).contains(number)
            case "opaqueWindows": return value.bool != nil
            case "fonts.code", "fonts.ui": return validPortableFontStack(value.string)
            default: return false
            }
        }
    }

    private static func validPortableFontStack(_ value: String?) -> Bool {
        guard let value, !value.isEmpty, value.utf8.count <= 192,
              !value.unicodeScalars.contains(where: CharacterSet.controlCharacters.contains) else { return false }
        let families = value.split(separator: ",", omittingEmptySubsequences: false)
        guard families.count <= 8 else { return false }
        for family in families {
            var name = family.trimmingCharacters(in: .whitespaces)
            if let quote = name.first, quote == "\"" || quote == "'" {
                guard name.count > 2, name.last == quote else { return false }
                name = String(name.dropFirst().dropLast())
            }
            guard name.range(of: #"^[A-Za-z0-9-][A-Za-z0-9 ._-]{0,79}$"#, options: .regularExpression) != nil else { return false }
            let forbiddenPrefixes = ["sk-", "sk_", "bearer", "ghp_", "github_pat_", "xoxb-", "xoxp-"]
            guard !name.lowercased().split(separator: " ").contains(where: { token in
                forbiddenPrefixes.contains(where: token.hasPrefix)
            }) else { return false }
        }
        return true
    }

}
