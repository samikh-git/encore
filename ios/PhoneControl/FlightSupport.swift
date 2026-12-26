// From Mobile Dive (Apache-2.0), FlightSupport.swift. Changed: shortened.
import Foundation

/// No filesystem heuristic or connection error can establish that the developer
/// image is missing. Only an authenticated inventory can offer installation.
enum FlightSupport: Int32, Sendable {
    case unknown = 0, ready, missing, alreadyInstalled
    case inventory, noMounter, legacyInventory, partial, developerDisabled, developerUnknown
}

/// Apple's control files are certainly absent, so the owner can choose to install them.
struct SupportOffer: Error {}

enum SupportStep: Equatable, Sendable {
    case downloading(Int), connecting, approving, installing, checking
    /// How full the bar is. The download is most of it.
    var progress: Double {
        switch self {
        case .downloading(let n): 0.04 + 0.66 * Double(min(100, max(0, n))) / 100
        case .connecting: 0.72
        case .approving: 0.78
        case .installing: 0.84
        case .checking: 0.92
        }
    }
    var words: String {
        switch self {
        case .downloading(let n): "Downloading, \(min(100, max(0, n)))%"
        case .connecting: "Connecting to this iPhone"
        case .approving: "Asking Apple to approve"
        case .installing: "Installing"
        case .checking: "Checking that it works"
        }
    }
}

/// What the library says about one installation. Only 1 and 2 are certain.
enum SupportReceipt: Int32, Sendable {
    case already = 2, installed = 1, unknown = 0
    case refusedHere = -1, connection = -2, header = -3, payload = -4, interrupted = -5, declined = -6, pending = -7
    var confirmed: Bool { self == .installed || self == .already }
    var stage: String {
        switch self {
        case .already: "image-arrived-elsewhere"
        case .installed: "image-confirmed"
        case .unknown: "install-unknown"
        case .refusedHere: "install-guard"
        case .connection: "install-connection"
        case .header: "install-header"
        case .payload: "install-payload"
        case .interrupted: "install-interrupted"
        case .declined: "install-declined"
        case .pending: "inventory-pending"
        }
    }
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
    /// Nil when there is nothing to explain: ready, or missing, which is offered instead.
    var fault: FlightFault? {
        switch self {
        case .ready, .missing: return nil
        case .developerDisabled: return .developerMode
        case .alreadyInstalled, .partial: return .existing
        case .unknown, .inventory, .noMounter, .legacyInventory, .developerUnknown: return .inventory
        }
    }
}
