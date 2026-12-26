// Part of the Encore project (2026-12-26): shows the code that gives Encore on the iPhone this Mac's AI key.
import AppKit
import CoreImage.CIFilterBuiltins
import MiniSkydiveKit
import SwiftUI

struct SendKeyRow: View {
    @ObservedObject var vm: MiniSkydiveViewModel
    @State private var offer: Task<Void, Never>?
    @State private var code: (picture: NSImage, until: Date)?
    @State private var result: String?

    var body: some View {
        PageRow(name: "iPhone", note: note) {
            VStack(alignment: .leading, spacing: 12) {
                if let code {
                    Image(nsImage: code.picture).interpolation(.none).resizable().frame(width: 224, height: 224)
                        .accessibilityLabel("Code for your iPhone")
                        .background(HiddenFromRecordings())
                    HStack(spacing: 16) {
                        TimelineView(.periodic(from: .now, by: 1)) { now in
                            let left = max(0, Int(code.until.timeIntervalSince(now.date).rounded(.up)))
                            Text("\(left / 60):\(String(format: "%02d", left % 60))").font(.body13Bold).monospacedDigit().foregroundStyle(Ink.text)
                        }
                        Button("Cancel", action: stop).buttonStyle(WordButton())
                    }
                } else {
                    HStack(spacing: 16) {
                        Button("Send to iPhone", action: start).buttonStyle(BlockButton(kind: .outline)).disabled(offer != nil)
                        if let result { Text(result).font(.body13).foregroundStyle(Ink.text).fixedSize(horizontal: false, vertical: true) }
                    }
                }
            }
        }
        .onDisappear(perform: stop)
    }

    private var note: String {
        code == nil ? "Gives Encore on your iPhone this key, your saved model and your private providers choice. Both need the same Wi-Fi. If macOS asks whether Encore may accept incoming connections, choose Allow."
                    : "On your iPhone, open Encore, then Settings, and tap Get key from Mac. This code doesn’t contain the key and works once."
    }

    private func start() {
        guard let key = KeychainStore.load(account: vm.llmKeyAccount) else { result = "There is no saved key."; return }
        let parcel = KeyTransfer.Parcel(key: key.trimmingCharacters(in: .whitespacesAndNewlines), model: vm.modelForm.saved.model, privately: vm.privateProviders)
        guard parcel.isSound else { result = "The saved key or model has characters that don’t belong there. Save them again."; return }
        result = nil
        offer = Task { @MainActor in
            let ending = await KeyTransfer.offer(parcel) { ready in
                Task { @MainActor in if offer != nil, let picture = Self.picture(ready.text) { code = (picture, Date().addingTimeInterval(120)) } }
            }
            guard ending != .cancelled else { return }
            code = nil
            offer = nil
            result = Self.words(ending)
        }
    }
    private func stop() {
        offer?.cancel()
        offer = nil
        code = nil
    }

    static func words(_ ending: KeyTransfer.Ending) -> String? {
        switch ending {
        case .answered(.saved): "Your iPhone has the key."
        case .answered(.refused): "Your iPhone got the key, but OpenRouter didn’t accept it."
        case .answered(.failed): "Your iPhone couldn’t check or save the key. Look there for the reason."
        case .lost: "The connection broke. Look at your iPhone: if it has no key, send it again."
        case .expired: "The code expired."
        case .noNetwork: "Connect this Mac to the same Wi-Fi as your iPhone first."
        case .cancelled: nil
        }
    }

    /// Black on white in both appearances, with the empty edge that cameras need.
    static func picture(_ text: String) -> NSImage? {
        let maker = CIFilter.qrCodeGenerator()
        maker.message = Data(text.utf8)
        maker.correctionLevel = "M"
        guard let small = maker.outputImage else { return nil }
        let edge = small.extent.insetBy(dx: -3, dy: -3)
        let whole = small.composited(over: CIImage(color: .white).cropped(to: edge)).transformed(by: .init(scaleX: 8, y: 8))
        guard let image = CIContext().createCGImage(whole, from: whole.extent) else { return nil }
        return NSImage(cgImage: image, size: .init(width: image.width, height: image.height))
    }
}

/// Keeps the window out of screenshots and recordings by other apps while the code shows. Encore's own pictures never have it.
private struct HiddenFromRecordings: NSViewRepresentable {
    final class Guard: NSView {
        private weak var concealed: NSWindow?
        private var before = NSWindow.SharingType.readOnly
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            concealed?.sharingType = before
            concealed = window
            guard let window else { return }
            before = window.sharingType
            window.sharingType = .none
        }
    }
    func makeNSView(context: Context) -> Guard { Guard() }
    func updateNSView(_ view: Guard, context: Context) {}
}
