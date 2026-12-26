// Part of the Encore project (2026-12-26).
import Foundation

/// Apps kept out of Encore's sight. The agent reads the same setting, see src/encore/privacy.py.
public enum PrivateApps {
    public static let key = "ms.privateApps"

    /// Until the user changes the list. Must match USUAL in privacy.py.
    public static let usual = [
        "com.apple.Passwords", "com.apple.keychainaccess", "com.1password.1password", "com.agilebits.onepassword7",
        "com.bitwarden.desktop", "org.keepassxc.keepassxc", "me.proton.pass.electron", "in.sinew.Enpass-Desktop",
    ]

    /// Helpers count too: `com.example.app.helper` belongs to `com.example.app`.
    public static func contains(_ bundleId: String?, in list: [String]) -> Bool {
        guard let have = bundleId?.lowercased(), !have.isEmpty else { return false }
        return list.contains { have == $0.lowercased() || have.hasPrefix($0.lowercased() + ".") }
    }

    /// Is a window visible that belongs to a private app the picture doesn't leave out yet?
    /// `windows` is nil when macOS didn't answer, and then the picture isn't used.
    public static func exposed(windows: [[String: Any]]?, covered: Set<pid_t>, isPrivate: (pid_t) -> Bool) -> Bool {
        guard let windows else { return true }
        let menuBarIcons = 25
        let owners = Set(windows.compactMap { row -> pid_t? in
            guard let pid = (row["kCGWindowOwnerPID"] as? NSNumber)?.int32Value,
                  (row["kCGWindowLayer"] as? NSNumber)?.intValue != menuBarIcons,
                  (row["kCGWindowAlpha"] as? NSNumber)?.doubleValue ?? 0 > 0 else { return nil }
            return pid
        })
        return owners.subtracting(covered).contains(where: isPrivate)
    }
}
