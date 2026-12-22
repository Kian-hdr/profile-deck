import Foundation

/// Configuration previews and ownership decisions derived from versioned provider snapshots.
enum SharingConfigurationPlanner {
    struct PreparedConfiguration {
        var desired: [String: JSONValue] = [:]
        var requiresReview: Set<String> = []
        var resources: [SharedResource] = []
        var previousLedger: ManagedMCPLedger?
        var nextLedger: ManagedMCPLedger?
    }

    static func prepare(profile: Profile, world: SharedWorld, sourceProfile: Profile, source: SharingService.ConfigurationSnapshot?, target: SharingService.ConfigurationSnapshot, previousLedger: ManagedMCPLedger?, capabilitiesOnly: Bool = false) throws -> PreparedConfiguration {
        var plan = PreparedConfiguration()
        plan.previousLedger = previousLedger
        if let ledger = plan.previousLedger, ledger.sourceHome != sourceProfile.canonicalHome { throw DeckError.message("Managed MCP ownership belongs to a different canonical source. Resolve ownership before applying changes.") }
        let canonicalTarget = profile.canonicalHome == sourceProfile.canonicalHome
        plan.nextLedger = canonicalTarget ? nil : plan.previousLedger ?? ManagedMCPLedger(canonicalHome: profile.canonicalHome, sourceHome: sourceProfile.canonicalHome)
        if let source, !capabilitiesOnly {
            for key in world.managedPreferenceKeys {
                guard SharingService.preferenceAllowlist.contains(key) else { throw DeckError.message("The requested preference is outside the approved sharing allowlist: \(key)") }
                plan.desired[key] = source.values[key] ?? .null
            }
            for (identifier, entry) in source.values["plugins"]?.object ?? [:] {
                guard let enabled = entry.object?["enabled"]?.bool else { continue }
                try SharingService.validatePluginIdentifier(identifier)
                plan.desired["plugins.\"\(identifier)\".enabled"] = .bool(enabled)
            }
        }
        for key in plan.desired.keys {
            let existing = SharingService.value(in: target.values, key: key)
            if existing != .null && !SharingService.equal(existing, plan.desired[key] ?? .null) { plan.requiresReview.insert(key) }
        }
        if !canonicalTarget {
            var desiredNames = Set(world.managedMCPNames)
            if capabilitiesOnly, let source {
                let configured = source.values["mcp_servers"]?.object ?? [:]
                desiredNames.formUnion(configured.compactMap { name, value in
                    guard (try? SharingService.validateComponent(name)) != nil,
                          SharingService.qualifiesForAutomaticMCPSharing(value) else { return nil }
                    return name
                })
            }
            for name in desiredNames { try SharingService.validateComponent(name) }
            let allNames = desiredNames.union(plan.previousLedger?.entries.keys.map { $0 } ?? [])
            for name in allNames.sorted() {
                let key = "mcp_servers.\(name)"
                let current = SharingService.value(in: target.values, key: key)
                let owned = plan.previousLedger?.entries[name]
                let sourceValue = source?.values["mcp_servers"]?.object?[name] ?? .null
                if capabilitiesOnly {
                    guard desiredNames.contains(name), sourceValue != .null,
                          sourceValue.object?["enabled"]?.bool != false,
                          current.object?["enabled"]?.bool != false,
                          (try? SharingService.validateMCP(sourceValue)) != nil else { continue }
                    // The unattended path leaves preexisting definitions and explicit
                    // removals alone. Only an unchanged managed definition may advance.
                    if owned == nil && current != .null { continue }
                }
                let unsharing = !desiredNames.contains(name) || (source != nil && sourceValue == .null)
                if unsharing {
                    if let owned {
                        if try valueHash(current) == owned.lastAppliedHash {
                            plan.desired[key] = owned.originalValue
                        } else {
                            plan.resources.append(SharedResource(id: "config:" + key, name: "Preserve changed MCP: " + name, sourcePath: sourceProfile.canonicalHome, targetPath: profile.canonicalHome, state: .conflict, detail: "This definition changed outside Profile Deck. Its current value is withheld and preserved; manager ownership will be released."))
                        }
                        plan.nextLedger?.entries.removeValue(forKey: name)
                    }
                    if desiredNames.contains(name), source != nil, sourceValue == .null {
                        plan.resources.append(SharedResource(id: "missing-source:" + name, name: "Missing source MCP: " + name, sourcePath: sourceProfile.canonicalHome, targetPath: profile.canonicalHome, state: .unavailable, detail: owned == nil ? "The source has no definition. Any profile-owned definition will be retained." : "The source has no definition. Only unchanged manager-applied content will be removed or restored to its original baseline."))
                    }
                    continue
                }
                guard source != nil else { continue }
                try SharingService.validateMCP(sourceValue)
                if let owned, try valueHash(current) != owned.lastAppliedHash {
                    plan.resources.append(SharedResource(id: "config:" + key, name: "Preserve changed MCP: " + name, sourcePath: sourceProfile.canonicalHome, targetPath: profile.canonicalHome, state: .conflict, detail: "This managed definition changed outside Profile Deck. It will not be overwritten; inspect its native configuration before resuming management."))
                    continue
                }
                try SharingService.validateMCP(current)
                plan.desired[key] = sourceValue
                plan.nextLedger?.entries[name] = ManagedMCPEntry(originalValue: owned?.originalValue ?? current, lastAppliedHash: try valueHash(sourceValue))
                if owned == nil, current != .null, !SharingService.equal(current, sourceValue) { plan.requiresReview.insert(key) }
            }
        }
        if !canonicalTarget {
            let preservesMemoryOverrides = world.memoryOwnerID == sourceProfile.id
                && SharingService.value(in: target.values, key: "memories.generate_memories") != .bool(true)
                && SharingService.value(in: target.values, key: "memories.use_memories") != .bool(false)
            if capabilitiesOnly ? preservesMemoryOverrides : profile.id != world.memoryOwnerID {
                plan.desired["memories.generate_memories"] = .bool(false)
                plan.desired["memories.use_memories"] = .bool(true)
            }
        }
        for (key, value) in plan.desired.sorted(by: { $0.key < $1.key }) {
            let previous = SharingService.value(in: target.values, key: key)
            plan.resources.append(SharedResource(id: "config:" + key, name: key, sourcePath: sourceProfile.canonicalHome + "/config.toml", targetPath: profile.canonicalHome + "/config.toml", state: SharingService.equal(previous, value) ? .shared : .pending, detail: "Before:\n\(try displayValue(previous))\n\nAfter:\n\(try displayValue(value))"))
        }
        return plan
    }

    static func previewToken(profile: Profile, world: SharedWorld, source: SharingService.ConfigurationSnapshot, target: SharingService.ConfigurationSnapshot, inspection: SharedInspection, plan: PreparedConfiguration) throws -> String {
        let encoder = JSONEncoder(); encoder.outputFormatting = .sortedKeys
        let parts = JSONValue.object([
            "profile": .string(profile.id.uuidString), "home": .string(profile.canonicalHome),
            "world": .string(SharingService.hash(try encoder.encode(world))),
            "sourceVersion": .string(source.version), "targetVersion": .string(target.version),
            "ledger": .string(try ledgerHash(plan.previousLedger)),
            "changes": .object(plan.desired),
            "paths": .array(inspection.resources.filter { $0.id != "effective-config" }.map { .string("\($0.id)|\($0.sourcePath)|\($0.targetPath)|\($0.state.rawValue)") })
        ])
        return SharingService.hash(try encoder.encode(parts))
    }
    private static func displayValue(_ value: JSONValue) throws -> String {
        if value == .null { return "Not configured (remove this user override)" }
        let encoder = JSONEncoder(); encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        return String(decoding: try encoder.encode(value), as: UTF8.self)
    }
    private static func valueHash(_ value: JSONValue) throws -> String {
        let encoder = JSONEncoder(); encoder.outputFormatting = .sortedKeys
        return SharingService.hash(try encoder.encode(value))
    }
    static func ledgerHash(_ ledger: ManagedMCPLedger?) throws -> String {
        let encoder = JSONEncoder(); encoder.outputFormatting = .sortedKeys
        return SharingService.hash(try encoder.encode(ledger))
    }
}
