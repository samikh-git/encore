// The parts that need no phone. Run with Tests/run.sh.
import CoreGraphics
import Foundation

var failures = 0
func check(_ what: String, _ ok: Bool) { if !ok { failures += 1; print("FAIL \(what)") } }

// Faults: codes are never reused, and every one says what to do.
check("fault codes unique", Set(FlightFault.all.map(\.code)).count == FlightFault.all.count)
check("fault steps", FlightFault.all.allSatisfy { !$0.steps.isEmpty && $0.title.count <= 38 })
check("no other app's name", FlightFault.all.allSatisfy { f in
    !(f.steps + [f.title, f.message]).contains { $0.contains("Mobile Dive") || $0.contains("Skydive") } })

// Control files: only "ready" continues.
check("ready continues", FlightSupport.ready.fault == nil)
check("others stop", (0...9).filter { $0 != 1 }.allSatisfy { FlightSupport(rawValue: $0)?.fault != nil })
check("missing asks for Xcode", FlightSupport.missing.fault == .missing)

// Which app iOS opened.
func opened(_ s: String) -> Int32? { OpenedApp.read(Data(s.utf8)) }
check("opened", opened(#"{"ok":true,"pid":812}"#) == 812)
check("refused", opened(#"{"ok":false,"error":"x"}"#) == nil)
check("no process", opened(#"{"ok":true}"#) == nil && opened(#"{"ok":true,"pid":0}"#) == nil && opened("") == nil)

// A tap counts only with a clean receipt.
func receipt(_ s: String?) -> TapReceipt { TapReceipt.consume(s.map { strdup($0)! }) { free($0) } }
check("receipt accepted", receipt(#"{"ok":true}"#) == .accepted)
check("receipt failed", receipt(#"{"ok":false,"error":"x"}"#) == .failed)
check("receipt unclear", receipt(nil) == .unreadable && receipt("?") == .unreadable && receipt(#"{"ok":true,"error":"x"}"#) == .unreadable)

// Ports: this phone's own record first, no duplicates, never the lockdown port.
let hints = FlightPort.Hints(adverts: [.init(port: 50001, local: false), .init(port: 49160, local: true), .init(port: 62078, local: true)])
check("port order", FlightPort.order(hints, remembered: 49160) == [49160, 49152, 50001])

// A folded phone's turned panel.
let turned = ScreenPose(id: 1, width: 100, height: 200, turn: 1, screens: 2)
check("turned touch", turned.touch(CGPoint(x: 0.25, y: 0.75)) == CGPoint(x: 0.75, y: 0.75))

// The local VPN only turns packets for this phone's control service around.
func packet(_ from: UInt16, _ to: UInt16, flags: UInt8, last: UInt8 = 1) -> Data {
    var b = [UInt8](repeating: 0, count: 40)
    b[0] = 0x45; b[3] = 40; b[8] = 64; b[9] = 6
    b[12] = 10; b[13] = 7; b[15] = 2; b[16] = 10; b[17] = 7; b[19] = last
    b[20] = UInt8(from >> 8); b[21] = UInt8(from & 255); b[22] = UInt8(to >> 8); b[23] = UInt8(to & 255)
    b[32] = 0x50; b[33] = flags
    return Data(b)
}
var route = RecoveryRoute()
let back = route.reflect(packet(50000, 49152, flags: 2))
check("turned around", back.map { $0[15] == 1 && $0[19] == 2 } == true)
check("other address dropped", route.reflect(packet(50001, 49152, flags: 2, last: 9)) == nil)
check("low port dropped", route.reflect(packet(50001, 443, flags: 2)) == nil)
check("other port dropped", route.reflect(packet(50001, 50500, flags: 2)) == nil)
check("stray reply dropped", route.reflect(packet(50002, 49152, flags: 16)) == nil)
check("needs a session", !RecoveryRoute.acceptsStart(nil) && !RecoveryRoute.acceptsStart("x") && RecoveryRoute.acceptsStart(UUID().uuidString))

print(failures == 0 ? "All checks passed" : "\(failures) failed")
exit(failures == 0 ? 0 : 1)
