// From Mobile Dive (Apache-2.0), FlightSupport.swift. Changed: reads only, no installing.
import Foundation

/// No filesystem heuristic or connection error can establish that the developer
/// image is missing. Only an authenticated inventory can offer installation.
enum FlightSupport: Int32, Sendable {
    case unknown = 0, ready, missing, alreadyInstalled
    case inventory, noMounter, legacyInventory, partial, developerDisabled, developerUnknown
}

extension FlightSupport {
    var stage: String {
        switch self {
        case .unknown: return "image-unknown"
        case .ready: return "services-ready"
        case .missing: return "image-missing"
        case .alreadyInstalled: return "image-existing"
        case .inventory: return "cryptex-unavailable"
        case .noMounter: return "mounter-missing"
        case .legacyInventory: return "legacy-unavailable"
        case .partial: return "partial-services"
        case .developerDisabled: return "developer-disabled"
        case .developerUnknown: return "developer-unknown"
        }
    }
    /// Nil when there is nothing to explain.
    var fault: FlightFault? {
        switch self {
        case .ready: return nil
        case .missing: return .missing
        case .developerDisabled: return .developerMode
        case .alreadyInstalled, .partial: return .existing
        case .unknown, .inventory, .noMounter, .legacyInventory, .developerUnknown: return .inventory
        }
    }
}
