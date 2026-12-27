// Part of the Encore project (2026-12-25): the panel of Pick mode.
import AppKit
import MiniSkydiveKit
import SwiftUI

/// Takes keys without making Encore the active app, so the app you were using stays in front.
final class PickPanel: FloatingPanel {
    var onPick: ((Int) -> Void)?
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }

    init(vm: MiniSkydiveViewModel) {
        super.init(contentRect: NSRect(origin: .zero, size: PickView.size))
        title = "Pick"
        onPick = { [weak vm] in vm?.pick($0) }
        contentView = NSHostingView(rootView: PickView(vm: vm, eyes: vm.eyes))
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

    /// For the eyes it covers the screen under the camera, and clicks between the choices go through it.
    func present(byEye: Bool) {
        canBeDragged = !byEye
        hasShadow = !byEye
        let mouse = NSEvent.mouseLocation
        if byEye, let screen = EyeControl.screen {
            setFrame(screen.frame, display: true)
        } else {
            let wasSmall = isVisible && frame.size == PickView.size
            setContentSize(PickView.size)
            if !wasSmall, let area = (NSScreen.screens.first { $0.frame.contains(mouse) } ?? NSScreen.main)?.visibleFrame {
                setFrameOrigin(NSPoint(x: area.midX - frame.width / 2, y: area.midY - frame.height / 2))
            }
        }
        orderFrontRegardless()
        makeKey()
    }

    override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect { frameRect }
}

/// Two choices to compare, one above the other, and a way out.
/// With eye movements they lie side by side with the way out above them, and each points past an edge of the screen: look there and it fills up.
struct PickView: View {
    private static let headerHeight: CGFloat = 86, rowHeight: CGFloat = 112, neitherHeight: CGFloat = 64
    static let size = CGSize(width: Grid8.barWidth, height: headerHeight + 2 * rowHeight + neitherHeight + 3)

    @ObservedObject var vm: MiniSkydiveViewModel
    @ObservedObject var eyes: EyeControl

    var body: some View {
        if eyes.isOn { GeometryReader { spread($0.size) }.ignoresSafeArea() } else { small }
    }

    private var small: some View {
        VStack(alignment: .leading, spacing: 0) {
            header.padding(.horizontal, Grid8.barMargin).frame(height: Self.headerHeight)
            Rectangle().fill(Ink.text).frame(height: 1)
            place(1).frame(height: Self.rowHeight)
            Rule()
            place(2).frame(height: Self.rowHeight)
            Rule()
            place(PickScreen.neither).frame(height: Self.neitherHeight)
        }
        .frame(width: Self.size.width, height: Self.size.height, alignment: .top)
        .background(Ink.paper)
        .overlay(Rectangle().strokeBorder(Ink.rule, lineWidth: 1))
    }

    /// Near the middle, so that reading a choice never comes close to looking past the edge.
    private func spread(_ area: CGSize) -> some View {
        VStack(spacing: 16) {
            place(PickScreen.neither, big: true)
                .frame(width: area.width * 0.3, height: area.height * 0.12)
                .opacity(vm.pickScreen?.has(PickScreen.neither) ?? false ? 1 : 0)
            VStack(alignment: .leading, spacing: 12) {
                header
                cameraLine
            }
            .padding(Grid8.barMargin)
            .background(Ink.paper)
            .overlay(Rectangle().strokeBorder(Ink.rule, lineWidth: 1))
            HStack(spacing: 16) {
                place(vm.pickScreen?.place(at: .left) ?? 1, big: true)
                place(vm.pickScreen?.place(at: .right) ?? 2, big: true)
            }
            .frame(height: area.height * 0.3)
        }
        .frame(width: area.width * 0.7)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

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
    }

    /// Red says the camera is on. It goes off with the panel.
    private var cameraLine: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Rectangle().fill(eyes.state == nil ? Ink.rule : Ink.red).frame(width: 8, height: 8)
            Text(cameraText).font(.body13).foregroundStyle(Ink.text).fixedSize(horizontal: false, vertical: true)
        }
        .accessibilityElement(children: .combine)
    }

    private var cameraText: String {
        guard let state = eyes.state else { return "\(eyes.problem ?? "Camera off"). Use the keys 1 to 3" }
        if state == .noEyes { return "Camera on. Can’t see your eyes" }
        return "Camera on. Look well past the edge an arrow points to until the sound, or back here to cancel"
    }

    // MARK: Places

    private func place(_ n: Int, big: Bool = false) -> some View {
        let screen = vm.pickScreen, there = screen?.has(n) ?? false, isOut = n == PickScreen.neither
        let option = there && !isOut ? screen?.options[n - 1] : nil
        let label = option?.label ?? (there ? screen?.none ?? "" : "")
        let full = eyes.isOn && there ? min(1, eyes.state?.progress(n) ?? 0) : 0
        return Button { vm.pick(n) } label: {
            // The same words twice: dark on light, and light on dark where it has filled.
            ZStack {
                words(n, label, option, there: there, big: big, filled: false).background(Ink.paper)
                words(n, label, option, there: there, big: big, filled: true).background(Ink.text)
                    .mask(GeometryReader { Rectangle().frame(height: $0.size.height * full).frame(maxHeight: .infinity, alignment: .bottom) })
                    .accessibilityHidden(true)
            }
            .overlay { if big { Rectangle().strokeBorder(Ink.text, lineWidth: 2) } }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(!there || vm.pickBusy != nil)
        .accessibilityLabel(there ? "\(n), \(label)" : "\(n), empty")
        .accessibilityHint(option?.isGroup == true ? "Opens more choices" : "")
    }

    private func words(_ n: Int, _ label: String, _ option: PickOption?, there: Bool, big: Bool, filled: Bool) -> some View {
        let isOut = n == PickScreen.neither, dim = vm.pickBusy == nil ? 1 : 0.35
        let look = vm.pickScreen?.look(for: n), tint = filled ? Ink.paper : there ? Ink.quiet : Ink.rule
        return HStack(alignment: .firstTextBaseline, spacing: 0) {
            if big, look != .right { Self.arrow(look).foregroundStyle(tint).padding(.trailing, 16) }
            Text("\(n)").font(big && !isOut ? .title : .head).foregroundStyle(tint)
                .frame(width: big ? nil : 44, alignment: .leading).padding(.trailing, big ? 16 : 0)
            VStack(alignment: .leading, spacing: 6) {
                Text(label + (option?.isGroup == true ? " …" : ""))
                    .font(isOut ? .lead : big ? .title : .leadBold)
                    .foregroundStyle(filled ? Ink.paper : isOut ? Ink.quiet : Ink.text)
                    .lineLimit(2)
                if let detail = option?.detail, !detail.isEmpty {
                    Text(detail).font(.body13).foregroundStyle(filled ? Ink.paper : Ink.quiet).lineLimit(2)
                }
            }
            .multilineTextAlignment(.leading)
            if !big { Spacer(minLength: 0) } else if look == .right { Self.arrow(look).foregroundStyle(tint).padding(.leading, 16) }
        }
        .opacity(dim)
        .padding(Grid8.barMargin)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private static func arrow(_ look: FarLook?) -> some View {
        Image(systemName: look == .up ? "arrow.up" : look == .right ? "arrow.right" : "arrow.left").font(.head).opacity(look == nil ? 0 : 1).accessibilityHidden(true)
    }
}
