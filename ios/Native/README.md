# Native phone control

Rust sources from [Mobile Dive](https://github.com/PallavAg/mobile-dive), which vendors
[RoamRun](https://github.com/mh-mobile/RoamRun) v0.15.0 and
[iphone-control](https://github.com/Derrors/iphone-control) v0.5.1.

Encore adds `flight_identify` in `RoamRunDevice/src/Names.rs`, the video limit in `Rate.rs`, and each picture's timestamp in
`watch.rs`, and builds for speed instead of size. Otherwise only Mobile Dive's build script edits are applied here once (dependencies and
features in `RoamRunDevice/Cargo.toml`, module lines at the end of `RoamRunDevice/src/lib.rs`),
and the folders sit next to each other.
