import CoreFoundation
import Foundation

func safeBool(_ value: Any?) -> Bool? {
    guard let number = value as? NSNumber, CFGetTypeID(number) == CFBooleanGetTypeID() else { return nil }
    return number.boolValue
}

func safeNumber(_ value: Any?) -> Double? {
    guard let number = value as? NSNumber, CFGetTypeID(number) != CFBooleanGetTypeID(), number.doubleValue.isFinite else { return nil }
    return number.doubleValue
}

let profileEditBooleanFields: [(input: String, parameter: String)] = [
    ("automatic_sharing", "automaticSharing"), ("start_at_login", "startAtLogin"),
    ("favorite", "favorite"), ("hidden", "hidden"), ("tab_visible", "tabVisible"),
    ("muted", "muted"), ("show_menu_usage", "showMenuUsage"), ("native_menu_bar_icon_visible", "nativeMenuBarIconVisible")
]
let settingsBooleanFields: [(input: String, parameter: String)] = [
    ("named_dock_copies", "namedDockCopies"), ("high_contrast_dark", "highContrastDark"),
    ("show_floating_tabs", "showFloatingTabs"), ("completion_alerts", "completionAlerts"),
    ("input_alerts", "inputAlerts"), ("failure_alerts", "failureAlerts"),
    ("usage_alerts", "usageAlerts"), ("sound", "sound")
]
let settingsNumberFields: [(input: String, parameter: String)] = [
    ("warning_threshold", "warningThreshold"), ("critical_threshold", "criticalThreshold"), ("refresh_seconds", "refreshSeconds"),
    ("shortcut_key_code", "shortcutKeyCode"), ("shortcut_modifiers", "shortcutModifiers")
]

enum VersionTool: String, CaseIterable {
    case list = "list_profile_deck_versions"
    case recent = "list_profile_deck_recent_versions"
    case retain = "import_profile_deck_version"
    case download = "download_profile_deck_version"
    case verify = "verify_profile_deck_version"
    case qualify = "qualify_profile_deck_version"
    case create = "create_profile_deck_versioned_instance"
    case select = "select_profile_deck_version"
    case open = "open_profile_deck_instance"
    case quit = "quit_profile_deck_instance"
    case probe = "test_profile_deck_version_execution"
    case status = "profile_deck_version_request_status"
    case listProfiles = "list_profile_deck_profiles"
    case profileStatus = "get_profile_deck_profile_status"
    case profileUsage = "get_profile_deck_profile_usage"
    case editProfile = "edit_profile_deck_profile"
    case reorderProfile = "reorder_profile_deck_profile"
    case reorderVersion = "reorder_profile_deck_version"
    case activate = "activate_profile_deck_instance"
    case restart = "restart_profile_deck_instance"
    case editInUI = "open_profile_deck_editor"
    case resetFloatingTabs = "reset_profile_deck_floating_tabs"
    case setLaunchAtLogin = "set_profile_deck_launch_at_login"
    case setAllNativeMenuBarIcons = "set_profile_deck_native_menu_bar_icons"
    case billingStatus = "get_profile_deck_billing_status"
    case showManager = "show_profile_deck_manager"
    case showSwitcher = "show_profile_deck_switcher"
    case removeProfile = "remove_profile_deck_registration"
    case refresh = "refresh_profile_deck"
    case getSettings = "get_profile_deck_settings"
    case updateSettings = "update_profile_deck_settings"
    case refreshBilling = "refresh_profile_deck_billing"
    case disconnectBilling = "disconnect_profile_deck_billing"

    private var schema: (description: String, properties: [String: Any], required: [String], readOnly: Bool) {
        let string = ["type": "string", "maxLength": 4096] as [String: Any]
        let uuid = ["type": "string", "format": "uuid"]
        let versionID = ["type": "string", "pattern": "^[a-f0-9]{64}$"]
        let latestOrID = ["type": "string", "pattern": "^(latest|Latest|[a-f0-9]{64})$"]
        let bool = ["type": "boolean"]
        let name = ["type": "string", "minLength": 1, "maxLength": 120] as [String: Any]
        let color = ["type": "string", "enum": ["blue", "green", "orange", "purple", "pink", "gray"]] as [String: Any]
        let target = ["request_id": uuid, "profile_id": uuid]
        switch self {
        case .list: return ("List retained signed ChatGPT builds, bundled Codex versions and dated qualification observations.", [:], [], true)
        case .recent: return ("Read the most recent desktop versions from the official OpenAI release feed.", [:], [], true)
        case .retain: return ("Import a local official signed ChatGPT app into the retained version library.", ["app_path": string], ["app_path"], false)
        case .download: return ("Download an exact ChatGPT desktop version from OpenAI and retain it after verifying its signature.", ["version": string], ["version"], false)
        case .verify: return ("Revalidate the signature and exact identity of a retained version. This is not a behavior probe.", ["version_id": versionID], ["version_id"], false)
        case .qualify: return ("Record a user-authorized qualification observation for the specified retained build.", ["version_id": versionID, "status": ["type": "string", "enum": ClientQualification.allCases.map(\.rawValue)], "note": string, "display_name": string], ["version_id", "status", "note"], false)
        case .create: return ("Ask the manager to create an isolated profile, or explicitly adopt existing folders with adopt_existing=true and exact absolute home_path and data_path. Adoption supports latest only; never provide paths for isolated creation. Omit version_id for latest. Poll the receipt. Sign-in remains provider-controlled.", ["request_id": uuid, "name": name, "version_id": latestOrID, "color": color, "automatic_sharing": bool, "start_at_login": bool, "auth_mode": ["type": "string", "enum": ["subscription", "apiKey"]], "adopt_existing": bool, "home_path": string, "data_path": string], ["request_id", "name"], false)
        case .select: return ("Automatically obtain a requested desktop version and save it for an existing profile. Use Latest for the system installation. The running client is preserved until a normal close and next open.", ["request_id": uuid, "profile_id": uuid, "version": string], ["request_id", "profile_id", "version"], false)
        case .open: return ("Ask the manager to open a registered instance with its saved client version.", target, Array(target.keys), false)
        case .quit: return ("Ask the manager to quit a registered instance normally. Never force quit.", target, Array(target.keys), false)
        case .probe: return ("Ask the manager to run a bounded read-only Codex CLI probe on a closed isolated retained-version profile. Poll for actual command-event evidence.", target, Array(target.keys), false)
        case .status: return ("Read the observed state and result of a manager request from this registered caller.", ["request_id": uuid], ["request_id"], true)
        case .listProfiles: return ("List enabled registered profiles, their ordering and selected versions, and nonsecret settings. Paths and account identifiers are not exposed.", [:], [], true)
        case .profileStatus: return ("Read a registered profile's saved settings and independently observed native client presence. Presence does not establish active task status.", ["profile_id": uuid], ["profile_id"], true)
        case .profileUsage: return ("Read the latest saved nonsecret usage observation for a registered profile. Values are omitted when not current or verified; refresh to request a new observation.", ["profile_id": uuid], ["profile_id"], true)
        case .editProfile:
            var fields: [String: Any] = ["request_id": uuid, "profile_id": uuid, "name": name, "color": color]
            for field in profileEditBooleanFields { fields[field.input] = bool }
            return ("Ask the manager to edit only supplied nonsecret profile settings. Does not change data paths, account identity or credentials.", fields, ["request_id", "profile_id"], false)
        case .reorderProfile: return ("Move a registered profile before another enabled profile, or to the end when before_profile_id is omitted. Other profile data is unchanged.", ["request_id": uuid, "profile_id": uuid, "before_profile_id": uuid], ["request_id", "profile_id"], false)
        case .reorderVersion: return ("Move a retained version before another retained version, or to the end when before_version_id is omitted. No builds are removed.", ["request_id": uuid, "version_id": versionID, "before_version_id": versionID], ["request_id", "version_id"], false)
        case .activate: return ("Ask the manager to activate or switch to a registered instance.", target, Array(target.keys), false)
        case .restart: return ("Ask the manager to normally close and reopen a registered instance to apply its saved pending desktop version. Never force quit.", target, Array(target.keys), false)
        case .editInUI: return ("Open the profile editor in the native manager, for supported user-controlled actions such as secure credential entry. No keys are accepted or returned.", target, Array(target.keys), false)
        case .resetFloatingTabs: return ("Reset the native floating tab position to its default through the manager.", ["request_id": uuid], ["request_id"], false)
        case .setLaunchAtLogin: return ("Request the manager's launch-at-login preference. macOS approval, if required, remains native and user-controlled.", ["request_id": uuid,"enabled": bool], ["request_id", "enabled"], false)
        case .setAllNativeMenuBarIcons: return ("Request native menu-bar icon visibility for enabled registered profiles only. Running clients may require normal close before the preference is applied.", ["request_id": uuid,"enabled": bool], ["request_id", "enabled"], false)
        case .billingStatus: return ("Ask the manager to check whether the registered profile has an existing private billing credential, without exporting key material. Read the receipt for the observed result.", target, Array(target.keys), true)
        case .showManager: return ("Ask the manager to show its native window.", ["request_id": uuid], ["request_id"], false)
        case .showSwitcher: return ("Ask the manager to show its native profile quick switcher.", ["request_id": uuid], ["request_id"], false)
        case .removeProfile: return ("Remove only a CLOSED profile's registration, preserving its chats, account folders and native app data. Requires confirmed=true and an enabled caller other than the target profile.", ["request_id": uuid, "profile_id": uuid, "confirmed": bool], ["request_id", "profile_id", "confirmed"], false)
        case .refresh: return ("Ask the running manager to refresh its observed state and usage; poll receipt before claiming a refresh completed.", ["request_id": uuid], ["request_id"], false)
        case .getSettings: return ("Read the nonsecret app settings supported for MCP editing.", [:], [], true)
        case .updateSettings:
            var fields: [String: Any] = ["request_id": uuid, "appearance": ["type": "string", "enum": ["System", "Light", "Dark"]]]
            for field in settingsBooleanFields { fields[field.input] = bool }
            for field in settingsNumberFields { fields[field.input] = ["type": "integer"] }
            return ("Update only supplied manager settings. Quick switcher uses shortcut_key_code (0–127, excluding Escape 53) and shortcut_modifiers bitmask (256 command, 512 shift, 2048 option, 4096 control; must include command, option, or control). OS approval remains user-controlled.", fields, ["request_id"], false)
        case .refreshBilling: return ("Refresh nonsecret API billing usage for an existing configured profile. No credential input or credential disclosure.", target, Array(target.keys), false)
        case .disconnectBilling: return ("Disconnect the profile's existing private billing connection. Does not revoke provider keys. No credential input.", target, Array(target.keys), false)
        }
    }

    var definition: [String: Any] {
        let spec = schema
        return ["name": rawValue, "description": spec.description, "annotations": ["readOnlyHint": spec.readOnly && self != .billingStatus,
            "destructiveHint": self == .quit || self == .restart || self == .removeProfile || self == .disconnectBilling,
            "idempotentHint": self != .qualify && self != .download, "openWorldHint": self == .download || self == .refreshBilling],
            "inputSchema": ["type": "object", "properties": spec.properties, "required": spec.required.sorted(), "additionalProperties": false]]
    }

    func validate(_ arguments: [String: Any]) throws {
        let spec = schema
        guard Set(arguments.keys).isSubset(of: Set(spec.properties.keys)), Set(spec.required).isSubset(of: Set(arguments.keys)) else {
            throw ClientLibraryError(message: "Supply only the supported tool fields.")
        }
        for (key, value) in arguments {
            guard let spec = spec.properties[key] as? [String: Any], let type = spec["type"] as? String else { continue }
            if type == "boolean" {
                guard safeBool(value) != nil else { throw ClientLibraryError(message: "Invalid \(key): expected a boolean.") }
            } else if type == "integer" {
                guard let number = safeNumber(value), number.rounded() == number, abs(number) <= Double(Int32.max) else {
                    throw ClientLibraryError(message: "Invalid \(key): expected an integer.")
                }
            } else if type == "string" {
                guard let string = value as? String, string.count <= (spec["maxLength"] as? Int ?? 4096),
                      string.count >= (spec["minLength"] as? Int ?? 0), !string.contains("\0") else { throw ClientLibraryError(message: "Invalid \(key).") }
                if let values = spec["enum"] as? [String], !values.contains(string) { throw ClientLibraryError(message: "Invalid \(key).") }
                if let pattern = spec["pattern"] as? String, string.range(of: pattern, options: .regularExpression) == nil { throw ClientLibraryError(message: "Invalid \(key).") }
                if spec["format"] as? String == "uuid", UUID(uuidString: string) == nil { throw ClientLibraryError(message: "Invalid \(key): expected a UUID.") }
            }
        }
    }
}
