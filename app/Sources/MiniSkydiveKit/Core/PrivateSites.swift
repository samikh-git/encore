// Part of the Encore project (2026-12-26).
import AppKit
import ApplicationServices

/// Websites kept out of Encore's sight. While a browser shows one, all of that browser is left out.
/// The agent follows the same rules, see src/encore/privacy.py.
public enum PrivateSites {
    public static let key = "ms.privateSites"

    /// "https://www.Example.com/login" becomes "example.com". Nil if it isn't a website.
    public static func clean(_ typed: String) -> String? {
        let text = typed.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, !text.contains(where: \.isWhitespace),
              let host = URLComponents(string: text.contains("://") ? text : "https://" + text)?.encodedHost?.lowercased() else { return nil }
        let name = host.hasPrefix("www.") ? String(host.dropFirst(4)) : host
        return name.contains(".") || name == "localhost" ? name : nil
    }

    /// The site itself and everything under it: "example.com" covers "mail.example.com".
    public static func contains(_ address: String, in list: [String]) -> Bool {
        guard let parts = URLComponents(string: address) else { return true }  // can't be read, so it isn't shown
        guard let host = parts.encodedHost?.lowercased() else { return false }  // e.g. about:blank
        return list.contains { host == $0 || host.hasSuffix("." + $0) }
    }

    enum Page: Equatable { case address(String), none, unknown }

    /// A browser that doesn't say where it is counts as private: better too little in the picture than too much.
    static func answer(_ pages: [Page], list: [String]) -> Answer {
        let listed = pages.contains { if case .address(let a) = $0 { return contains(a, in: list) } else { return false } }
        return listed ? .yes : pages.contains(.unknown) ? .unknown : .no
    }

    enum Answer { case yes, no, unknown }

    static func shown(by pid: pid_t, bundleId: String?, list: [String]) -> Answer {
        guard !list.isEmpty, isBrowser(bundleId) else { return .no }
        return answer(pages(of: pid), list: list)
    }

    // MARK: Browsers

    private static let lock = NSLock()
    private static var browsers: [String] = []
    private static var readAt = Date.distantPast

    /// Every app that can open web pages, and the web apps they install.
    static func isBrowser(_ bundleId: String?) -> Bool {
        lock.withLock {
            if Date().timeIntervalSince(readAt) > 60 {
                browsers = NSWorkspace.shared.urlsForApplications(toOpen: URL(string: "https://example.com")!)
                    .compactMap { Bundle(url: $0)?.bundleIdentifier }
                readAt = Date()
            }
            return PrivateApps.contains(bundleId, in: browsers)
        }
    }

    private static func pages(of pid: pid_t) -> [Page] {
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, 0.25)
        let (status, found) = value(app, kAXWindowsAttribute)
        guard status == .success, let windows = found as? [AXUIElement] else { return [status == .noValue ? .none : .unknown] }
        return windows.filter { value($0, kAXMinimizedAttribute).1 as? Bool != true }.map(page)
    }

    private static func page(_ window: AXUIElement) -> Page {
        AXUIElementSetMessagingTimeout(window, 0.25)
        let (status, found) = value(window, kAXDocumentAttribute)
        if status == .success, let address = found as? String, !address.isEmpty { return .address(address) }
        guard value(window, kAXSubroleAttribute).1 as? String == kAXStandardWindowSubrole else { return .none }
        return webArea(in: window)
    }

    /// For browsers that keep the address on the page instead of the window, as Safari does.
    private static func webArea(in window: AXUIElement) -> Page {
        var level = [window]
        var seen = 0
        while !level.isEmpty, seen < 300 {
            var below: [AXUIElement] = []
            for item in level {
                seen += 1
                if value(item, kAXRoleAttribute).1 as? String == "AXWebArea" {
                    return (value(item, "AXURL").1 as? URL).map { .address($0.absoluteString) } ?? .unknown
                }
                below += value(item, kAXChildrenAttribute).1 as? [AXUIElement] ?? []
            }
            level = below
        }
        return .unknown
    }

    private static func value(_ item: AXUIElement, _ name: String) -> (AXError, CFTypeRef?) {
        var out: CFTypeRef?
        let status = AXUIElementCopyAttributeValue(item, name as CFString, &out)
        return (status, out)
    }
}
