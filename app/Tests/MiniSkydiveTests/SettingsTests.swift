// Part of the Encore project (2026-12-27): Settings stay one line each, with the explanations behind the "i".
import AppKit
import SwiftUI
import Testing
@testable import MiniSkydiveApp

@MainActor
struct SettingsTests {
    @Test func anExplanationTakesNoRoom() {
        func height(_ info: String?) -> CGFloat {
            NSHostingView(rootView: PageRow(name: "Live", info: info) { Text("On") }.frame(width: 512)).fittingSize.height
        }
        #expect(height(String(repeating: "A long explanation. ", count: 30)) == height(nil))
    }

    /// Privacy is left out: its length is the owner's list of apps and websites.
    @Test(arguments: [SettingsWindowView.Part.model, .voice, .control, .access, .keys, .advanced])
    func everyPageFitsItsWindow(part: SettingsWindowView.Part) throws {
        _ = NSApplication.shared
        let vm = MiniSkydiveViewModel()
        // Nothing here waits, so no other test sees the switch. It goes back before this one ends.
        let before = vm.pickMode
        defer { vm.pickMode = before }
        vm.pickMode = true
        vm.llmDialect = "deepseek"
        vm.llmBaseURL = "https://openrouter.ai/api/v1"

        let page = NSHostingView(rootView: SettingsWindowView(vm: vm, part: part))
        // A window that is never shown: SwiftUI fills a scrolling page only once it is in one and drawn.
        let window = NSWindow(contentRect: NSRect(origin: .zero, size: Grid8.window), styleMask: .borderless, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = page
        page.layoutSubtreeIfNeeded()
        page.cacheDisplay(in: page.bounds, to: try #require(page.bitmapImageRepForCachingDisplay(in: page.bounds)))
        let scroll = try #require(Self.scrollView(in: page))
        let content = try #require(scroll.documentView)
        #expect(content.frame.height > 100)
        #expect(content.frame.height <= scroll.frame.height, "the page has to be scrolled")
    }

    private static func scrollView(in view: NSView) -> NSScrollView? {
        (view as? NSScrollView) ?? view.subviews.lazy.compactMap { scrollView(in: $0) }.first
    }
}
