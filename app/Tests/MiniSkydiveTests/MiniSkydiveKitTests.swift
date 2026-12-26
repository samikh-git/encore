// Modified by the Encore project (2026-12-25): tests for tasks, memory and the agent's secret.
import AppKit
import ApplicationServices
import CoreGraphics
import Foundation
import Testing
@testable import MiniSkydiveKit

@Suite("MiniSkydiveKit Clean-Room Tests")
struct MiniSkydiveKitTests {

    @Test("MediaPacketCodec encodes and decodes big-endian >BdI headers accurately")
    func mediaPacketRoundTrip() {
        let payload = Data([0xDE, 0xAD, 0xBE, 0xEF])
        let encoded = MediaPacketCodec.encode(channel: .jpegFrame, timestamp: 12.345, sequence: 42, payload: payload)
        #expect(encoded.count == 13 + payload.count)

        let decoded = MediaPacketCodec.decodeHeader(encoded)
        #expect(decoded != nil)
        #expect(decoded?.channel == MediaChannel.jpegFrame.rawValue)
        #expect(abs((decoded?.timestamp ?? 0) - 12.345) < 1e-6)
        #expect(decoded?.sequence == 42)
        #expect(encoded.subdata(in: 13..<encoded.count) == payload)
    }

    @Test("BrainLauncher prefers embedded DMG Python, then legacy bootstrap, then brain.json, then ancestor venv")
    func brainLauncherResolutionOrder() {
        let allInOne = BrainLauncher.resolvePlan(
            bundlePath: "/Applications/MiniSkydive.app",
            supportDir: "/Users/test/Library/Application Support/Skydive-Agent",
            installRecord: nil,
            fileExists: { path in
                path == "/Applications/MiniSkydive.app/Contents/Resources/backend/config.toml"
                    || path == "/Applications/MiniSkydive.app/Contents/Resources/backend/python/bin/python3"
            }
        )
        #expect(allInOne?.pythonExecutable == "/Applications/MiniSkydive.app/Contents/Resources/backend/python/bin/python3")
        #expect(allInOne?.workingDirectory == "/Users/test/Library/Application Support/Skydive-Agent")
        #expect(allInOne?.bootstrapScript == nil)

        let embedded = BrainLauncher.resolvePlan(
            bundlePath: "/Applications/MiniSkydive.app",
            supportDir: "/Users/test/Library/Application Support/Skydive-Agent",
            installRecord: nil,
            fileExists: { path in
                path == "/Applications/MiniSkydive.app/Contents/Resources/backend/config.toml"
                    || path == "/Applications/MiniSkydive.app/Contents/Resources/backend/setup_runtime.sh"
            }
        )
        #expect(embedded?.pythonExecutable == "/Users/test/Library/Application Support/Skydive-Agent/venv/bin/python")
        #expect(embedded?.workingDirectory == "/Users/test/Library/Application Support/Skydive-Agent")
        #expect(embedded?.bootstrapScript == "/Applications/MiniSkydive.app/Contents/Resources/backend/setup_runtime.sh")

        let record = BrainLauncher.InstallRecord(python: "/repo/.venv/bin/python", root: "/repo")
        let fromRecord = BrainLauncher.resolvePlan(
            bundlePath: "/tmp/Other.app",
            supportDir: "/tmp/support",
            installRecord: record,
            fileExists: { path in
                path == "/repo/.venv/bin/python" || path == "/repo/config.toml"
            }
        )
        #expect(fromRecord?.pythonExecutable == "/repo/.venv/bin/python")
        #expect(fromRecord?.configPath == "/repo/config.toml")
        #expect(fromRecord?.bootstrapScript == nil)
    }

    @Test("Text is typed one character per key, because some apps read only the first of each event")
    func typingIsOneCharacterPerKey() {
        #expect(QuartzActionExecutor.keystrokes(for: "240*15%") == ["2", "4", "0", "*", "1", "5", "%"])
        #expect(QuartzActionExecutor.keystrokes(for: "a👨‍👩‍👧é") == ["a", "👨‍👩‍👧", "é"])
        #expect(QuartzActionExecutor.keystrokes(for: "").isEmpty)
        let long = String(repeating: "Encore 👍 ", count: 60)
        let blocks = QuartzActionExecutor.keystrokes(for: long)
        #expect(blocks.joined() == long && blocks.count < 60 && blocks.allSatisfy { $0.utf16.count <= 16 })
    }

    @Test("Keys meant for another app are not sent")
    func keysStayInTheirApp() async {
        guard AXIsProcessTrusted() else { return }  // without the permission nothing is typed at all
        let cmd = IncomingCommand(cmdId: "1", line: "type \"x\"", frameSeq: 0, mode: "drive", displayId: nil, onlyPid: -1)
        let out = await QuartzActionExecutor().execute(command: cmd, frameSize: .zero, displayId: 0)
        #expect(!out.ok && out.error?.hasPrefix("stopped after 0 of 1") == true)
    }

    @MainActor
    @Test("Scrolling down moves a real list down, and right moves it right")
    func scrollDirection() throws {
        final class Page: NSView { override var isFlipped: Bool { true } }
        // AppKit only scrolls a view that has a window, and does it a frame later. The window is never shown.
        // Waiting without `await` keeps other tests off the main thread meanwhile.
        func scroll(dx: Int32, dy: Int32) throws -> CGPoint {
            let view = NSScrollView(frame: NSRect(x: 0, y: 0, width: 200, height: 200))
            view.hasVerticalScroller = true
            view.hasHorizontalScroller = true
            view.documentView = Page(frame: NSRect(x: 0, y: 0, width: 2000, height: 2000))
            let window = NSWindow(contentRect: view.frame, styleMask: [.borderless], backing: .buffered, defer: true)
            window.isReleasedWhenClosed = false
            window.contentView = view
            let start = CGPoint(x: 500, y: 500)
            view.contentView.scroll(to: start)
            let event = try #require(QuartzActionExecutor.scrollEvent(dx: dx, dy: dy))
            let wheel = try #require(NSEvent(cgEvent: event))
            // A hidden window now and then drops a scroll, so it is sent again until the list moves.
            for _ in 0..<20 where view.contentView.bounds.origin == start {
                view.scrollWheel(with: wheel)
                let next = Date(timeIntervalSinceNow: 0.5)
                while view.contentView.bounds.origin == start, Date() < next {
                    RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.02))
                }
            }
            return view.contentView.bounds.origin
        }
        let down = try scroll(dx: 0, dy: 120), up = try scroll(dx: 0, dy: -120)
        let right = try scroll(dx: 120, dy: 0), left = try scroll(dx: -120, dy: 0)
        #expect(down.y > 500, "down went to \(down)")
        #expect(up.y < 500, "up went to \(up)")
        #expect(right.x > 500, "right went to \(right)")
        #expect(left.x < 500, "left went to \(left)")
    }

    @Test("QuartzActionExecutor parses all supported wire commands and maps Retina coordinates")
    func wireCommandParsingAndMapping() {
        #expect(QuartzActionExecutor.parse(line: "click 735 478") == .click(x: 735, y: 478, button: "left", clicks: 1))
        #expect(QuartzActionExecutor.parse(line: "click 100 200 right") == .click(x: 100, y: 200, button: "right", clicks: 1))
        #expect(QuartzActionExecutor.parse(line: "double 320 180") == .click(x: 320, y: 180, button: "left", clicks: 2))
        #expect(QuartzActionExecutor.parse(line: "drag 10 20 300 400") == .drag(x1: 10, y1: 20, x2: 300, y2: 400))
        #expect(QuartzActionExecutor.parse(line: "scroll 500 500 0 -120") == .scroll(x: 500, y: 500, dx: 0, dy: -120))
        #expect(QuartzActionExecutor.parse(line: "type \"你好 MiniSkydive\"") == .typeText("你好 MiniSkydive"))
        #expect(QuartzActionExecutor.parse(line: "press cmd+shift+p") == .press(keys: ["cmd", "shift", "p"]))
        #expect(QuartzActionExecutor.parse(line: "wait 450") == .wait(milliseconds: 450))
        #expect(QuartzActionExecutor.parse(line: "done \"all set\"") == .done("all set"))

        let pt = QuartzActionExecutor.mapToDisplayPoint(
            x: 1470, y: 956,
            frameSize: CGSize(width: 2940, height: 1912),
            displayBounds: CGRect(x: 0, y: 0, width: 1470, height: 956)
        )
        #expect(abs(pt.x - 735.0) < 0.01)
        #expect(abs(pt.y - 478.0) < 0.01)
    }

    @Test("FrameDiffEstimator detects localized visual change bounding rect")
    func frameDiffRectDetection() {
        let gridW = 16
        let gridH = 10
        let prev = [UInt8](repeating: 40, count: gridW * gridH)
        var curr = prev
        // Mutate a localized patch at (x=4..6, y=2..3)
        for y in 2...3 {
            for x in 4...6 {
                curr[y * gridW + x] = 200
            }
        }
        let rect = FrameDiffEstimator.computeChangedRect(
            previous: prev,
            current: curr,
            gridWidth: gridW,
            gridHeight: gridH,
            frameWidth: 1600,
            frameHeight: 1000
        )
        #expect(rect == [400, 200, 300, 200])

        let identical = FrameDiffEstimator.computeChangedRect(
            previous: prev,
            current: prev,
            gridWidth: gridW,
            gridHeight: gridH,
            frameWidth: 1600,
            frameHeight: 1000
        )
        #expect(identical == [0, 0, 0, 0])

        // Two tiny distant corner pixels must produce a tiny true changeRatio (< 2%), NOT a 90% bounding box
        var twoCorners = prev
        twoCorners[1 * gridW + 0] = 220
        twoCorners[(gridH - 1) * gridW + (gridW - 1)] = 220
        let cornerMetrics = FrameDiffEstimator.computeChangedMetrics(
            previous: prev,
            current: twoCorners,
            gridWidth: gridW,
            gridHeight: gridH,
            frameWidth: 1600,
            frameHeight: 1000,
            skipMenuBarRow: true
        )
        #expect(cornerMetrics.ratio > 0.0)
        #expect(cornerMetrics.ratio < 0.02)

        // Menu-bar row 0 and bottom-center Floating Bar zone must produce 0.0 ratio
        var hudOnly = prev
        hudOnly[0 * gridW + 14] = 250 // menu bar clock / ClashX speed
        hudOnly[(gridH - 1) * gridW + (gridW / 2)] = 250 // floating bar center
        let hudMetrics = FrameDiffEstimator.computeChangedMetrics(
            previous: prev,
            current: hudOnly,
            gridWidth: gridW,
            gridHeight: gridH,
            frameWidth: 1600,
            frameHeight: 1000,
            skipMenuBarRow: true
        )
        #expect(hudMetrics.ratio == 0.0)
    }

    @Test("InkDrawInstruction parses extended colors and projects Retina norm_points accurately")
    func inkParsingAndProjection() {
        let raw: [String: Any] = [
            "shape": "pen",
            "color": "emerald",
            "ttl_ms": 9000,
            "params": [
                "points": [[735, 478], [1470, 956]],
                "norm_points": [[0.25, 0.5], [0.75, 0.5]],
                "frame_w": 2940,
                "frame_h": 1912,
                "width": 5.5,
            ],
        ]
        let inst = SkydiveSessionClient.parseInkInstruction(from: raw)
        #expect(inst != nil)
        #expect(inst?.shape == "pen")
        #expect(inst?.color == "emerald")
        #expect(inst?.ttlMs == 9000)

        let projected = OverlayController.projectPoints(
            instruction: inst!,
            displaySize: CGSize(width: 1470, height: 956)
        )
        #expect(projected.count == 2)
        #expect(abs(projected[0].x - 367.5) < 0.01)
        #expect(abs(projected[0].y - 478.0) < 0.01)
        #expect(abs(projected[1].x - 1102.5) < 0.01)
        #expect(abs(projected[1].y - 478.0) < 0.01)
    }

    @Test("InkPalette resolves ink, coral, brown, and hex colors accurately without sky fallback")
    func inkPaletteColors() {
        let ink = InkPalette.color("ink").usingColorSpace(.sRGB)!
        #expect(ink.redComponent < 0.15 && ink.greenComponent < 0.20 && ink.blueComponent < 0.30)

        let coral = InkPalette.color("coral").usingColorSpace(.sRGB)!
        #expect(coral.redComponent > 0.90 && coral.greenComponent < 0.50 && coral.blueComponent < 0.45)

        let sky = InkPalette.color("sky").usingColorSpace(.sRGB)!
        #expect(abs(ink.blueComponent - sky.blueComponent) > 0.5)

        let hex = InkPalette.color("#123456").usingColorSpace(.sRGB)!
        #expect(abs(hex.redComponent - (0x12 / 255.0)) < 0.01)
        #expect(abs(hex.greenComponent - (0x34 / 255.0)) < 0.01)
        #expect(abs(hex.blueComponent - (0x56 / 255.0)) < 0.01)
    }

    @Test("MicCaptureEngine skips AVAudioEngine cleanly without crashing when no default input device exists (Issue #27)")
    func micCaptureSkipsWithoutDefaultInputDevice() {
        let engine = MicCaptureEngine(defaultInputDeviceAvailable: { false })
        var receivedError: String?
        engine.onError = { msg in
            receivedError = msg
        }

        engine.start()

        #expect(engine.isRunning == false)
        #expect(engine.voiceProcessingActive == false)
        #expect(receivedError?.contains("No default microphone input device") == true)

        // Calling stop() after skipped start must also remain a safe no-op
        engine.stop()
        #expect(engine.isRunning == false)
    }

    // Neither test opens the microphone: without an input device `start()` gives up first.
    @Test("A microphone that macOS stops right after it started is started again")
    func micRestartsAfterEarlyStop() {
        let mic = MicCaptureEngine(defaultInputDeviceAvailable: { false })
        mic.started = true  // asked for, but the engine is not running
        mic.lastEngineStartAt = ProcessInfo.processInfo.systemUptime
        mic.handleAudioRouteChange()
        #expect(mic.isRestarting)
        mic.stop()
        #expect(!mic.isRestarting)
    }

    @Test("A stopped microphone doesn't count as running, so the regular check starts it")
    func stoppedMicIsNotRunning() {
        let mic = MicCaptureEngine(defaultInputDeviceAvailable: { false })
        var tried = false
        mic.onError = { _ in tried = true }
        mic.started = true
        #expect(!mic.isRunning)
        mic.start()
        #expect(tried)
    }

    @Test("A finished task keeps its steps, time and where it came from")
    func taskRecordParsing() throws {
        let json = #"{"task_id":"t1","title":"show my downloads","state":"done","steps":[{"text":"Open Finder","memory":true},{"memory":true},{"text":"Click Downloads"}],"seconds":0.6,"memory":true,"first_seconds":8}"#
        let d = try #require(JSONSerialization.jsonObject(with: Data(json.utf8)) as? [String: Any])
        let task = try #require(SkydiveSessionClient.taskRecord(from: d))
        #expect(task.steps == [TaskStep(text: "Open Finder", fromMemory: true), TaskStep(text: "Click Downloads", fromMemory: false)])
        #expect(task.seconds == 0.6)
        #expect(task.firstSeconds == 8)
        #expect(task.fromMemory && !task.learned && !task.isActive)
        #expect(SkydiveSessionClient.taskRecord(from: ["title": "no id"]) == nil)
    }

    @Test("Memory notes are listed, and broken entries are skipped")
    func memoryParsing() throws {
        let json = #"{"notes":[{"section":"Apps","text":"Music pauses with space.","origin":"From “pause”"},{"section":"Apps"}],"path":"/m/MEMORY.md","busy":true,"problem":"","review":"waiting","last_review":"Last review at 23:20: 2 changes."}"#
        let d = try #require(try JSONSerialization.jsonObject(with: Data(json.utf8)) as? [String: Any])
        #expect(SkydiveSessionClient.memory(from: d)
            == AgentMemory(notes: [MemoryNote(section: "Apps", text: "Music pauses with space.", origin: "From “pause”")], path: "/m/MEMORY.md", busy: true,
                           review: "waiting", lastReview: "Last review at 23:20: 2 changes."))
        #expect(SkydiveSessionClient.memory(from: [:]) == AgentMemory())
    }

    @Test("The app and the agent agree on how to prove they know the secret")
    func agentProof() throws {
        // The value encore/access.py gives for the same secret and challenge.
        #expect(AgentAccess.proof(of: "abc", token: String(repeating: "t", count: 64))
            == "cbe0ac8585b934d4b1fd437536bd76637c52cd869b6e30f25ca4b2a928427d69")
        #expect(AgentAccess.random() != AgentAccess.random() && AgentAccess.random().count == 64)
        let line = try AgentAccess.handover(token: "t", keys: ["SKYDIVE_API_TOKEN": "k"])
        #expect(line.last == 0x0A && line.filter { $0 == 0x0A }.count == 1)
    }

    /// Starts the real agent on a spare port. Run with ENCORE_AGENT_TEST=1 and the SKYDIVE_* folders set to temporary ones.
    @Test("The app starts its own agent, and nobody else can use it", .enabled(if: ProcessInfo.processInfo.environment["ENCORE_AGENT_TEST"] == "1"))
    func startsTheAgent() async throws {
        let ws = try #require(URL(string: "ws://127.0.0.1:8796/v1/session"))
        let api = try #require(URL(string: "http://127.0.0.1:8796/v1/config"))
        func status(_ req: URLRequest) async throws -> Int {
            try #require(try await URLSession.shared.data(for: req).1 as? HTTPURLResponse).statusCode
        }
        let launcher = BrainLauncher()
        #expect(await launcher.ensureRunning(wsURL: ws, keys: ["SKYDIVE_API_TOKEN": "test-key"]) == .started)
        #expect(await launcher.ensureRunning(wsURL: ws) == .alreadyRunning)
        #expect(try await status(URLRequest(url: api)) == 403)
        #expect(try await status(AgentAccess.request(api)) == 200)
        // Another secret, as a second app would have: the running agent is a stranger to it, and it says so.
        _ = AgentAccess.renew()
        #expect(await BrainLauncher().ensureRunning(wsURL: ws) == .failed(BrainLauncher.portTaken))
        launcher.stopIfOwned()
        // Stopped, so a new one can start on the same port straight away.
        let next = BrainLauncher()
        #expect(await next.ensureRunning(wsURL: ws) == .started)
        next.stopIfOwned()
    }

    @Test("Looking at another connection never mixes up addresses, models or keys")
    func modelForm() {
        let mine = ModelChoice(connection: "deepseek", address: "https://openrouter.ai/api/v1", model: "deepseek/some-model")
        var form = ModelForm(saved: mine)
        var openAI = form.pick("openai_realtime", leaving: mine)
        #expect(openAI == ModelChoice(connection: "openai_realtime", address: "wss://api.openai.com/v1/realtime", model: "gpt-realtime-2.1-mini"))
        #expect(!form.keyFits(openAI.address) && form.keyFits("https://openrouter.ai/api/v2"))
        openAI.model = "typed"
        #expect(form.pick("deepseek", leaving: openAI) == mine)
        #expect(form.pick("openai_realtime", leaving: mine) == openAI)
        #expect(form.saved == mine)
    }

    @Test("Moving to the ChatGPT plan and back keeps the saved key usable")
    func chatGPTPlan() throws {
        let mine = ModelChoice(connection: "deepseek", address: "https://openrouter.ai/api/v1", model: "deepseek/some-model")
        var form = ModelForm(saved: mine)
        let plan = form.pick("chatgpt", leaving: mine)
        #expect(plan == ModelChoice(connection: "chatgpt", address: mine.address, model: "") && form.keyFits(plan.address))
        #expect(form.pick("deepseek", leaving: plan) == mine)

        let account = try #require(ChatGPTAccount(["state": "ready", "email": "me@example.com",
                                                   "models": [["id": "quick", "name": "Quick"], ["name": "no id"], ["id": "big"]]]))
        #expect(account.models.map(\.name) == ["Quick", "big"])
        #expect(account.model(keeping: "big") == "big" && account.model(keeping: "deepseek/some-model") == "quick")
        #expect(ChatGPTAccount(["state": "ready"])?.model(keeping: "x") == "" && ChatGPTAccount(["state": "odd"]) == nil)
    }

    @Test("Pick mode reads a screen, and only Do it runs something")
    func pickScreens() {
        let raw: [String: Any] = ["screen": 7, "view": "suggest", "title": "Mail", "none": "Neither", "typed": "",
                                  "options": [["label": "Reply", "detail": "", "group": false], ["label": "Find", "detail": "a, b", "group": true]]]
        let screen = PickScreen(id: 7, view: "suggest", title: "Mail",
                                options: [PickOption(label: "Reply"), PickOption(label: "Find", detail: "a, b", isGroup: true)], none: "Neither")
        #expect(PickEvent(type: "pick.screen", data: raw) == .screen(screen))
        #expect(PickEvent(type: "pick.screen", data: [:]) == nil)
        #expect(PickEvent(type: "pick.closed", data: ["reason": "done"]) == .closed("done"))
        #expect([1, 2, 3, 4].map(screen.has) == [true, true, true, false])
        #expect(!screen.has(0) && !screen.has(5) && !screen.runs(1))

        let confirm = PickScreen(id: 8, view: "confirm", title: "Reply", options: [PickOption(label: "Do it"), PickOption(label: "Back")])
        #expect([1, 2, 3, 4].map(confirm.runs) == [true, false, false, false])
        #expect(!confirm.has(4))
    }

    @Test("Pick keys are the number row and the keypad, by position")
    func pickKeys() {
        #expect([18, 19, 20, 21].map { PickKeys.place(forKeyCode: $0) } == [1, 2, 3, nil])
        #expect([83, 84, 85, 86].map { PickKeys.place(forKeyCode: $0) } == [1, 2, 3, nil])
        #expect(PickKeys.place(forKeyCode: 53) == nil && PickKeys.place(forKeyCode: 23) == nil)
    }
}
