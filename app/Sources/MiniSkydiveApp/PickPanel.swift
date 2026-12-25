// Part of the Encore project (2026-12-25): the panel of Pick mode.
import AppKit
import MiniSkydiveKit
import SwiftUI

/// Takes keys without making Encore the active app, so the app you were using stays in front.
final class PickPanel: NSPanel {
    var onPick: ((Int) -> Void)?
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }

    init(vm: MiniSkydiveViewModel) {
        super.init(contentRect: NSRect(origin: .zero, size: PickView.size), styleMask: [.borderless, .nonactivatingPanel],
                   backing: .buffered, defer: false)
        title = "Pick"
        level = .floating
        isOpaque = false
        backgroundColor = .clear
        hasShadow = true
        isMovableByWindowBackground = true
        hidesOnDeactivate = false
        isReleasedWhenClosed = false
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
        onPick = { [weak vm] in vm?.pick($0) }
        contentView = NSHostingView(rootView: PickView(vm: vm))
    }

    override func sendEvent(_ event: NSEvent) {
        if event.type == .keyDown {
            if event.keyCode == MiniSkydiveConstants.escapeKeyCode { return }  // the Esc monitor closes the panel
            let held = event.modifierFlags.intersection([.command, .control, .option, .shift])
            if held.isEmpty, let place = PickKeys.place(forKeyCode: event.keyCode) {
                if !event.isARepeat { onPick?(place) }
                return
            }
        }
        super.sendEvent(event)
    }

    func present() {
        let mouse = NSEvent.mouseLocation
        if !isVisible, let area = (NSScreen.screens.first { $0.frame.contains(mouse) } ?? NSScreen.main)?.visibleFrame {
            setFrameOrigin(NSPoint(x: area.midX - frame.width / 2, y: area.midY - frame.height / 2))
        }
        orderFrontRegardless()
        makeKey()
    }
}

/// Four places that never move. 1 to 3 change, 4 is always the way out.
struct PickView: View {
    static let size = CGSize(width: Grid8.barWidth, height: 376)
    private static let cell = CGSize(width: size.width / 2, height: 144)

    @ObservedObject var vm: MiniSkydiveViewModel

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            header
            Rectangle().fill(Ink.text).frame(height: 1)
            HStack(spacing: 0) { place(1); divider; place(2) }
            Rule()
            HStack(spacing: 0) { place(3); divider; place(4) }
        }
        .frame(width: Self.size.width, height: Self.size.height, alignment: .top)
        .background(Ink.paper)
        .overlay(Rectangle().strokeBorder(Ink.rule, lineWidth: 1))
    }

    private var divider: some View { Rectangle().fill(Ink.rule).frame(width: 1) }

    private var header: some View {
        HStack(alignment: .firstTextBaseline, spacing: 16) {
            Text(vm.pickBusy ?? vm.pickScreen?.title ?? "")
                .font(.head)
                .foregroundStyle(vm.pickBusy == nil ? Ink.text : Ink.quiet)
                .lineLimit(2)
                .minimumScaleFactor(0.7)
                .accessibilityAddTraits(.isHeader)
            if vm.pickBusy == nil, let typed = vm.pickScreen?.typed, !typed.isEmpty {
                Text(typed.replacingOccurrences(of: " ", with: "␣")).font(.head).underline().foregroundStyle(Ink.text).lineLimit(1)
            }
            Spacer(minLength: 0)
            Button("Close") { vm.closePick() }.buttonStyle(WordButton())
        }
        .padding(.horizontal, Grid8.barMargin)
        .frame(height: 86)
    }

    @ViewBuilder private func place(_ n: Int) -> some View {
        let screen = vm.pickScreen
        let there = screen?.has(n) ?? false
        let option = there && n < 4 ? screen?.options[n - 1] : nil
        let label = option?.label ?? (there ? screen?.none ?? "" : "")
        Button { vm.pick(n) } label: {
            HStack(alignment: .top, spacing: 0) {
                Text("\(n)")
                    .font(.title)
                    .foregroundStyle(there ? Ink.text : Ink.rule)
                    .frame(width: 44, alignment: .leading)
                VStack(alignment: .leading, spacing: 6) {
                    Text(label + (option?.isGroup == true ? " …" : ""))
                        .font(n == 4 ? .lead : .leadBold)
                        .foregroundStyle(n == 4 ? Ink.quiet : Ink.text)
                        .lineLimit(3)
                    if let detail = option?.detail, !detail.isEmpty {
                        Text(detail).font(.body13).foregroundStyle(Ink.quiet).lineLimit(3)
                    }
                }
                .multilineTextAlignment(.leading)
                .padding(.top, 9)
                Spacer(minLength: 0)
            }
            .padding(Grid8.barMargin)
            .frame(width: Self.cell.width - 1, height: Self.cell.height, alignment: .topLeading)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .opacity(vm.pickBusy == nil ? 1 : 0.35)
        .disabled(!there || vm.pickBusy != nil)
        .accessibilityLabel(there ? "\(n), \(label)" : "\(n), empty")
        .accessibilityHint(option?.isGroup == true ? "Opens more choices" : "")
    }
}
