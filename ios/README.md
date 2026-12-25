# Encore for iPhone

First test: can Encore tap its own phone, with no computer attached? It pairs with the phone,
taps a square in its own window, then opens Calculator and presses 5. No model, voice or screen
sharing yet.

Needs an iPhone on iOS 27 in Developer Mode, macOS 26.6 or later, Xcode 27, Rust and XcodeGen.

| Build | Apple account | Local VPN |
|---|---|---|
| `Tools/prepare.sh` | paid membership | Encore's own (`Route`) |
| `Tools/prepare.sh free` | free, reinstall every 7 days | another VPN app that returns 10.7.0.1 to the phone |

- `App`: the screens and the test
- `PhoneControl`: pairing, connecting, opening an app, tapping
- `Route`: the local VPN, which only turns packets from this phone back to it
- `Native`: the Rust library that speaks to Apple's developer services
- `Tests/run.sh`: checks that need no Xcode and no phone

`Local.xcconfig` holds the signing team and isn't shared. The position of the 5 key in
`App/PhoneTest.swift` is an estimate until it is set from a real screenshot.
