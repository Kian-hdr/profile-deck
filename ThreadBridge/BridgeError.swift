import Foundation

enum BridgeError: LocalizedError {
    case invalidLink, invalidRange, unavailable, notFound, ambiguous, tooLarge, unsupported
    case unregisteredCaller, unknownProfile, invalidThreadQuery
    var errorDescription: String? {
        switch self {
        case .invalidLink: "Use a codex://threads/<thread-id> link from a local Codex task."
        case .invalidRange: "Use a nonnegative offset and a limit from 1 to 80000 characters."
        case .unavailable: "The local Profile Deck registry or source Codex reader is unavailable."
        case .notFound: "This thread was not found in a registered local Profile Deck instance. Cloud-only and ChatGPT conversation links are not supported."
        case .ambiguous: "More than one registered profile has this thread ID. Open the original thread in its own profile."
        case .tooLarge: "The thread exceeds the local text transfer limit. Prepare a reviewed handoff or a shorter source excerpt."
        case .unsupported: "This Codex version did not return readable user and assistant messages."
        case .unregisteredCaller: "Connect from a registered Profile Deck Codex home with local thread links enabled."
        case .unknownProfile: "Use a profile ID returned by list_profile_deck_instances."
        case .invalidThreadQuery: "Choose a thread limit from 1 to 50 and use only a cursor returned for this profile."
        }
    }
}
