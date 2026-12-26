// From Mobile Dive (Apache-2.0), FlightFault.swift. Changed: names, shortened, new faults.
import Foundation

/// A failure the owner can act on. The code is stable: it appears on screen, in
/// the copied report. Never reuse a number.
struct FlightFault: Error, Equatable, Sendable {
    enum Fix: Equatable, Sendable { case retry, pair, appSettings, install }
    let code: Int
    let title: String
    /// What happened, in one or two sentences.
    let message: String
    /// What to do, in order. Shown as a numbered list, with the names of things on screen in **bold**.
    var steps: [String] = []
    var fix: Fix = .retry
    /// Fixed words and numbers for the report. Never device or account text.
    var trace: String? = nil

    var label: String { "E-\(code)" }
    func traced(_ text: String) -> Self {
        var copy = self
        copy.trace = text
        return copy
    }
    static func == (a: Self, b: Self) -> Bool { a.code == b.code }
    /// Any error as a fault. One that Encore doesn't know keeps its domain and number, never its text.
    static func from(_ error: Error) -> Self {
        if let fault = error as? Self { return fault }
        let e = error as NSError
        return internalProblem.traced("\(e.domain) \(e.code)")
    }
}
extension FlightFault: LocalizedError { var errorDescription: String? { message } }

extension FlightFault {
    // MARK: 10–19 Pairing
    static let localNetwork = Self(code: 10, title: "Allow Local Network",
        message: "iOS blocked Encore from finding this iPhone.",
        steps: ["Tap **Open Settings** and turn on **Local Network**.",
                "Not there? Open **Settings › Privacy & Security › Local Network**.",
                "Come back and try again."], fix: .appSettings)
    static let pairWiFi = Self(code: 11, title: "Join Wi-Fi to pair",
        message: "iOS only pairs over Wi-Fi. It doesn’t need internet access.",
        steps: ["Turn off Airplane Mode and join a Wi-Fi network you trust.",
                "If you’re away from Wi-Fi, another phone’s hotspot works.",
                "Tap Pair again."], fix: .pair)
    static let pairTimeout = Self(code: 12, title: "Pairing timed out",
        message: "iOS got no approval in time.",
        steps: ["Tap **Pair again**, then open **Settings › Privacy & Security › Developer Mode**.",
                "Not there? Wait 10 seconds, close Settings from the app switcher and open it again.",
                "If it’s off, turn it on. Restart, unlock, tap **Turn On** and pair again.",
                "Choose **Encore** and approve."], fix: .pair)
    static let pairDeclined = Self(code: 13, title: "Pairing didn’t finish",
        message: "iOS connected but didn’t confirm the pairing.",
        steps: ["Tap **Pair again** and choose **Encore** in Developer Mode.",
                "If it fails twice, restart your iPhone."], fix: .pair)
    static let pairLocked = Self(code: 14, title: "Keep your iPhone unlocked",
        message: "Your iPhone locked before pairing finished.",
        steps: ["Unlock it and tap **Pair again**."], fix: .pair)
    static let pairSaved = Self(code: 15, title: "Pair this iPhone again",
        message: "Encore couldn’t read its saved pairing.",
        steps: ["Unlock your iPhone and tap **Pair again**."], fix: .pair)
    static let pairSetup = Self(code: 16, title: "Couldn’t start pairing",
        message: "Encore couldn’t open its pairing service.",
        steps: ["Close Encore from the app switcher and open it again.",
                "Tap **Pair again**. If it still fails, restart your iPhone."], fix: .pair)

    // MARK: 20–29 Local VPN
    static let vpnPermission = Self(code: 20, title: "Allow the local VPN",
        message: "Encore Local only connects this iPhone to itself. iOS needs your OK to add it.",
        steps: ["Tap **Try again**, then **Allow**, and enter your passcode.",
                "On a work or school iPhone, an administrator may block VPNs."])
    static let vpnStart = Self(code: 21, title: "The local VPN didn’t start",
        message: "Another VPN or a VPN rule may be holding the connection.",
        steps: ["Open **Settings › General › VPN & Device Management** and disconnect other VPNs.",
                "Turn off **Connect On Demand** for any VPN that keeps coming back.",
                "Tap **Try again**."])
    static let vpnLost = Self(code: 22, title: "The local VPN stopped",
        message: "Something turned it off, usually another VPN reconnecting.",
        steps: ["Disconnect your other VPN, or turn off its **Connect On Demand**.",
                "Tap **Try again**."])
    static let vpnStop = Self(code: 23, title: "Turn off the local VPN",
        message: "Encore couldn’t confirm that its local VPN is off.",
        steps: ["Open **Settings › General › VPN & Device Management › VPN**.",
                "Turn off **Encore Local**.",
                "Come back and try again."])

    static let otherVPN = Self(code: 24, title: "Turn on the loopback VPN",
        message: "This build has no local VPN of its own. Another VPN app has to return 10.7.0.1 to this iPhone.",
        steps: ["Open the VPN app you set up for Encore and connect it.",
                "Come back and tap **Try again**."])

    // MARK: 30–39 Opening controls
    static let cellular = Self(code: 30, title: "Start once without cellular",
        message: "iOS won’t open its controls while cellular is the only network.",
        steps: ["Join Wi-Fi, or turn on **Airplane Mode** in Control Center.",
                "Tap **Try again** and wait for Encore to connect.",
                "Turn cellular back on afterwards."])
    static let notFound = Self(code: 31, title: "Controls aren’t running",
        message: "iOS isn’t offering its control service right now.",
        steps: ["Check that Developer Mode is on in **Settings › Privacy & Security**.",
                "Join Wi-Fi.",
                "Restart your iPhone, unlock it and try again."])
    static let occupied = Self(code: 32, title: "Another VPN is answering",
        message: "Something else replied at the address Encore uses to reach this iPhone.",
        steps: ["Turn off other VPN, proxy and ad-blocking apps.",
                "Tap **Try again**. If it still happens, restart your iPhone."])
    static let pairingRejected = Self(code: 33, title: "Pair this iPhone again",
        message: "iOS no longer knows this pairing. That can follow a passcode change or a reset.",
        steps: ["Join Wi-Fi and tap **Pair again**.",
                "Choose **Encore** in **Settings › Privacy & Security › Developer Mode**."], fix: .pair)
    static let identity = Self(code: 34, title: "That wasn’t this iPhone",
        message: "Something else answered in this iPhone’s place, so Encore stopped before sending anything.",
        steps: ["Disconnect other VPNs and try again.",
                "Restored or replaced this iPhone? Pair it again."], fix: .pair)
    static let verification = Self(code: 35, title: "The pairing check stalled",
        message: "iOS answered, then stopped before confirming the pairing.",
        steps: ["Keep your iPhone unlocked and tap **Try again**.",
                "If it fails twice, restart your iPhone.",
                "Still stuck? Tap **Pair again**."])
    static let tunnel = Self(code: 36, title: "The control connection stalled",
        message: "iOS knows this iPhone but didn’t open its secure control connection.",
        steps: ["Restart your iPhone, unlock it and try again.",
                "Disconnect other VPNs.",
                "Still stuck? Tap **Pair again**."])
    static let services = Self(code: 37, title: "iOS controls didn’t respond",
        message: "The secure connection opened, but iOS didn’t list its control services.",
        steps: ["Wait a few seconds and tap **Try again**.",
                "If it fails twice, restart your iPhone."])
    static let locked = Self(code: 38, title: "Unlock your iPhone",
        message: "iOS only opens its controls while your iPhone is unlocked.",
        steps: ["Unlock it and tap **Try again**."])
    static let internalProblem = Self(code: 39, title: "Something went wrong in Encore",
        message: "The connection couldn’t start inside the app.",
        steps: ["Close Encore from the app switcher and open it again."])

    // MARK: 40–59 Developer support
    static let developerMode = Self(code: 40, title: "Turn on Developer Mode",
        message: "iOS only offers its controls while Developer Mode is on.",
        steps: ["Open **Settings › Privacy & Security › Developer Mode** and turn it on.",
                "Restart, unlock, tap **Turn On** and enter your passcode.",
                "Come back and tap **Try again**."])
    static let supportWiFi = Self(code: 41, title: "Join Wi-Fi",
        message: "Encore downloads and installs the control files over Wi-Fi only.",
        steps: ["Join a Wi-Fi network with internet access.",
                "Tap **Try again**."], fix: .install)
    static let download = Self(code: 42, title: "The download didn’t finish",
        message: "GitHub and its backup, jsDelivr, didn’t answer. Finished files are kept.",
        steps: ["Check that this Wi-Fi has internet access.",
                "Tap **Try again**.",
                "If your network blocks both sites, use another Wi-Fi network."], fix: .install)
    static let storage = Self(code: 43, title: "Free up some space",
        message: "The control files need about 60 MB while they install.",
        steps: ["Make room in **Settings › General › iPhone Storage**.",
                "Tap **Try again**."], fix: .install)
    static let integrity = Self(code: 44, title: "The files didn’t match",
        message: "A downloaded file wasn’t the one Apple made, so nothing was installed.",
        steps: ["Tap **Try again** for a fresh copy.",
                "If it repeats, use another network. Some replace downloads."], fix: .install)
    static let request = Self(code: 45, title: "iOS didn’t give a signing request",
        message: "iOS stopped before Encore could ask Apple to approve the files.",
        steps: ["Keep your iPhone unlocked and tap **Try again**.",
                "If it fails twice, restart your iPhone."], fix: .install)
    static let apple = Self(code: 46, title: "Couldn’t reach Apple",
        message: "Apple has to approve the control files, and its server didn’t answer.",
        steps: ["Check that this Wi-Fi has internet access.",
                "Turn off content filters and DNS blockers. They often block gs.apple.com.",
                "Tap **Try again**."], fix: .install)
    static let denied = Self(code: 47, title: "Apple didn’t approve these files",
        message: "Apple’s server declined this version of the control files for this iPhone.",
        steps: ["Connect this iPhone to Xcode once. It installs the version that fits.",
                "Come back and tap **Try again**."], fix: .retry)
    static let install = Self(code: 48, title: "iOS didn’t install the controls",
        message: "Apple approved the files, but iOS didn’t confirm that they’re installed.",
        steps: ["Tap **Try again**. Encore checks what’s installed first.",
                "If it fails twice, restart your iPhone.",
                "Still stuck? Connect this iPhone to Xcode once."])
    static let settling = Self(code: 49, title: "iOS is still getting ready",
        message: "The controls are installed. iOS hasn’t started them yet.",
        steps: ["Wait 30 seconds, then tap **Try again**.",
                "If it takes longer, restart your iPhone."])
    static let existing = Self(code: 50, title: "Restart your iPhone",
        message: "Apple’s control files are installed, but the controls aren’t running.",
        steps: ["Restart your iPhone and unlock it.",
                "Tap **Try again**.",
                "Use Xcode? Connecting this iPhone to it once also updates the files."])
    static let inventory = Self(code: 51, title: "Couldn’t check what’s installed",
        message: "iOS didn’t say whether the control files are there, so Encore changed nothing.",
        steps: ["Keep your iPhone unlocked and on Wi-Fi, then tap **Try again**.",
                "If it fails twice, restart your iPhone."])
    static let paused = Self(code: 52, title: "Installing stopped",
        message: "Encore left the screen before it finished.",
        steps: ["Tap **Try again** and keep Encore open."], fix: .install)
    // 53 was "Connect to your Mac once", before Encore could install the files itself.
    // MARK: 60–69 Screen and input
    static let foreground = Self(code: 60, title: "iOS isn’t sharing screen state",
        message: "iOS didn’t say which app is in front. Only one device can ask at a time.",
        steps: ["Unplug this iPhone from your Mac, or close Xcode and Accessibility Inspector there.",
                "Close other apps that control this iPhone.",
                "If it still happens, restart your iPhone."])
    static let panelOpen = Self(code: 61, title: "Come back to Encore",
        message: "A system panel stayed open, so setup stopped.",
        steps: ["Close the panel, stay in Encore and tap **Try again**."])
    static let calculator = Self(code: 63, title: "Calculator didn’t open",
        message: "iOS didn’t bring Calculator to the front, so Encore didn’t tap.",
        steps: ["Check that Calculator is installed.",
                "Tap **Try again**."])

    static let missingControls = Self(code: 62, title: "Install Apple’s controls",
        message: "Apple’s control files aren’t on this iPhone. A restart can remove them.",
        steps: ["Tap **Install**. It takes a minute or two on Wi-Fi."])
    static let noTouch = Self(code: 64, title: "No tap arrived",
        message: "Encore connected, but iOS didn’t deliver its first tap, so it touched nothing else.",
        steps: ["Tap **Try again**.", "If it happens twice, turn your loopback VPN off and on."])
    static let screen = Self(code: 65, title: "Couldn’t see the screen",
        message: "iOS didn’t give Encore a picture of the screen.",
        steps: ["Unlock your iPhone and tap **Try again**."])

    static let all: [Self] = [.missingControls, .noTouch, .screen, .localNetwork, .pairWiFi, .pairTimeout, .pairDeclined, .pairLocked, .pairSaved, .pairSetup,
        .vpnPermission, .vpnStart, .vpnLost, .vpnStop, .otherVPN,
        .cellular, .notFound, .occupied, .pairingRejected, .identity, .verification, .tunnel, .services, .locked, .internalProblem,
        .developerMode, .supportWiFi, .download, .storage, .integrity, .request, .apple, .denied, .install,
        .settling, .existing, .inventory, .paused, .foreground, .panelOpen, .calculator]
}

/// What the search for the pairing service established, apart from any one try.
struct FlightFinding: Equatable, Sendable {
    var last = FlightAttempt.at(.dial, .timeout)
    var cellularOnly = false
    var searched = false
    var answeredForAll = false
    var localNetworkDenied = false
    var developerMode: Bool? = nil
}

extension FlightFault {
    /// Name the most useful cause. Developer Mode comes first because every
    /// later symptom can follow from it.
    static func opening(_ finding: FlightFinding) -> Self {
        let opening = finding.last.opening
        if finding.developerMode == false || opening == .developerMode { return .developerMode }
        switch opening {
        case .pairing: return .pairingRejected
        case .identity: return .identity
        case .locked: return .locked
        case .verification: return .verification
        case .listener, .transport: return .tunnel
        case .discovery: return .services
        case .refused, .unreachable, .timeout, .silent:
            if finding.cellularOnly { return .cellular }
            if finding.answeredForAll { return .occupied }
            if finding.localNetworkDenied && !finding.searched { return .localNetwork }
            return .notFound
        case .developerMode: return .developerMode
        case .ready, .local, .stopped: return .internalProblem
        }
    }
}
