import AVFoundation
import SwiftUI

/// Scans the code that Encore shows on the Mac, then gets, checks and keeps the key.
struct KeyFromMac: View {
    let done: () -> Void
    @Environment(\.dismiss) private var dismiss
    @Environment(\.openURL) private var openURL
    private enum Stage: Equatable { case starting, looking, working, noCamera, failed(String), saved }
    @State private var stage = Stage.starting
    @State private var work: Task<Void, Never>?

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(title).font(.title).padding(.top, 28).accessibilityAddTraits(.isHeader)
            Text(lead).font(.lead).padding(.top, 8).padding(.bottom, 20)
            if stage == .looking {
                CodeCamera { text in found(text) }
                    .aspectRatio(1, contentMode: .fit).clipped().accessibilityLabel("Camera")
            }
            Spacer(minLength: 16)
            switch stage {
            case .failed: Button("Scan again") { stage = .looking }.buttonStyle(MainButton())
            case .noCamera: Button("Open Settings") { if let url = URL(string: UIApplication.openSettingsURLString) { openURL(url) } }.buttonStyle(MainButton())
            case .saved: Button("Done") { dismiss(); done() }.buttonStyle(MainButton())
            default: EmptyView()
            }
            if stage != .saved { Button("Cancel") { dismiss() }.buttonStyle(MainButton(field: Ink.rule, label: Ink.text)).padding(.top, 8) }
        }
        .foregroundStyle(Ink.text)
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(EdgeInsets(top: 0, leading: 24, bottom: 16, trailing: 24))
        .background(Ink.paper.ignoresSafeArea())
        .interactiveDismissDisabled(stage == .working)
        .task { if stage == .starting { stage = await AVCaptureDevice.requestAccess(for: .video) ? .looking : .noCamera } }
        .onDisappear { work?.cancel() }
    }

    private var title: String {
        switch stage {
        case .starting, .looking: "Scan the code"
        case .working: "Getting the key"
        case .noCamera: "No camera access"
        case .failed: "That didn’t work"
        case .saved: "Your key is here"
        }
    }
    private var lead: String {
        switch stage {
        case .starting, .looking: "In Encore on your Mac, open Settings, then Model, and click Send to iPhone. Both need the same Wi-Fi."
        case .working: "Encore gets it from your Mac and checks it with OpenRouter."
        case .noCamera: "Allow the camera in Settings to scan the code, or go back and paste the key."
        case .failed(let why): why
        case .saved: "It is in this iPhone’s Keychain, with the model you use on your Mac."
        }
    }

    private func found(_ text: String) {
        guard stage == .looking else { return }
        guard let code = KeyTransfer.Code(text) else {
            // Any other QR code in view: keep looking, unless it is Encore's but from another version.
            if text.hasPrefix("encore-key:") { stage = .failed("This code is from another version of Encore. Update both apps.") }
            return
        }
        stage = .working
        work = Task {
            var why = ""
            do {
                let answer = try await KeyTransfer.fetch(code) { parcel in
                    do { try await Choice.keep(parcel); return .saved }
                    catch {
                        let problem = error as? MindProblem
                        why = problem?.message ?? "iOS didn’t save the key. Unlock your iPhone and try again."
                        return problem?.kind == .key ? .refused : .failed
                    }
                }
                stage = answer == .saved ? .saved : .failed(why)
            } catch let problem as KeyTransfer.Problem { stage = .failed(Self.words(problem)) }
            catch { stage = .looking }
        }
    }
    static func words(_ problem: KeyTransfer.Problem) -> String {
        switch problem {
        case .gone, .notACode: "This code no longer works. Click Send to iPhone on your Mac again."
        case .unreachable: "Encore couldn’t reach your Mac. Put both on the same Wi-Fi. If they are, the network or the Mac’s firewall may keep them apart, and pasting the key still works."
        case .notAllowed: "Encore isn’t allowed on your local network. Turn on Local Network for Encore in Settings."
        case .broken: "The answer from your Mac was damaged, so nothing was saved. Try again."
        }
    }
}

/// The back camera, reading QR codes only. Pictures are never kept.
private struct CodeCamera: UIViewRepresentable {
    let found: (String) -> Void

    final class Finder: UIView, AVCaptureMetadataOutputObjectsDelegate {
        override class var layerClass: AnyClass { AVCaptureVideoPreviewLayer.self }
        var found: (String) -> Void = { _ in }
        private let session = AVCaptureSession()
        private let queue = DispatchQueue(label: "encore.camera")

        func begin() {
            let layer = layer as! AVCaptureVideoPreviewLayer
            layer.session = session
            layer.videoGravity = .resizeAspectFill
            queue.async { [self] in
                guard let camera = AVCaptureDevice.default(.builtInWideAngleCamera, for: .video, position: .back),
                      let input = try? AVCaptureDeviceInput(device: camera), session.canAddInput(input) else { return }
                session.addInput(input)
                let output = AVCaptureMetadataOutput()
                guard session.canAddOutput(output) else { return }
                session.addOutput(output)
                output.setMetadataObjectsDelegate(self, queue: .main)
                output.metadataObjectTypes = [.qr]
                session.startRunning()
            }
        }
        func end() { queue.async { [session] in session.stopRunning() } }
        func metadataOutput(_ output: AVCaptureMetadataOutput, didOutput objects: [AVMetadataObject], from connection: AVCaptureConnection) {
            for case let object as AVMetadataMachineReadableCodeObject in objects { if let text = object.stringValue { found(text) } }
        }
    }
    func makeUIView(context: Context) -> Finder {
        let view = Finder()
        view.found = found
        view.begin()
        return view
    }
    func updateUIView(_ view: Finder, context: Context) { view.found = found }
    static func dismantleUIView(_ view: Finder, coordinator: ()) { view.end() }
}
