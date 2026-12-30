# Sems

Sems stands for **Spectrum Emulator Made in Swift**: a ZX Spectrum 48K emulator
for macOS, written in Swift on top of the author's own Z80 CPU framework,
[JMZeta80](https://github.com/jmayoralas/JMZeta80).

The project started as a personal exercise in Swift and is now maintained with a
modern toolchain: Swift 5 language mode, Swift Package Manager for the CPU
dependency, and macOS 13.0 as the deployment target.

Current release: **2.6.0**.

## Features

- ZX Spectrum 48K emulation (16 KB ROM + 48 KB RAM).
- Z80 CPU emulation via the local SwiftPM package
  [JMZeta80](https://github.com/jmayoralas/JMZeta80), including undocumented
  opcodes, interrupt modes 0/1/2 and memory contention.
- 48K ULA timing model based on the documented World of Spectrum 48K
  reference, including the contended memory pattern and floating bus.
- Tape support for TAP and TZX files, with playback controls, a tape block
  selector and instant load for TAP files and TZX files using standard
  loaders.
- Built-in Z80 debugger with a full disassembler, live pause/step execution,
  editable register panel, breakpoints (click, double-click or run to cursor),
  Go to / Follow PC navigation, 64 KB hex memory viewer/editor and red
  highlighting of registers and memory changed by each step.
- Headless debugging harness for tracing CPU/tape/timing behaviour without the
  GUI (see `Tools/HeadlessHarness/README.md`).

## Requirements

- macOS 13.0 or later.
- Xcode (the project is tested with Xcode 26.5). The full Xcode toolchain is
  required: the command line tools alone do not include XCTest.
- `python3` only if you want to use the headless debugging harness.

The project builds with Swift 5 language mode and ad-hoc local code signing;
no Apple Developer team is required.

## Getting started

`JMZeta80` is a separate Git repository consumed as a local Swift package and
is ignored by this repository's `.gitignore`. Clone it inside the project
before building:

```bash
git clone https://github.com/jmayoralas/Sems.git
cd Sems
git clone https://github.com/jmayoralas/JMZeta80.git JMZeta80
```

Open `Sems.xcodeproj` in Xcode and run the `Sems` scheme, or build from the
command line:

```bash
xcodebuild -scheme Sems build
```

The built app is placed in Xcode's DerivedData directory.

## Tests

```bash
# App test target (includes screen timing test)
xcodebuild -scheme Sems test

# Z80 CPU test suite (requires the full Xcode toolchain)
cd JMZeta80 && swift test
```

## Repository layout

- `Sems/` — application sources: UI, virtual machine, ULA, bus, tape, debugger
  and disassembler.
- `Sems.xcodeproj/` — Xcode project.
- `SemsTests/` — app test target.
- `JMZeta80/` — Z80 CPU package, a separate Git repository cloned locally into
  this directory.
- `Tools/HeadlessHarness/` — headless CPU/tape/timing debugging harness.
  See its own `README.md` for build and usage instructions.
- `AGENTS.md` — guide for coding agents working on the repository.
- `HANDOFF.md` — local session notes (ignored by git).

## Known limitations

- Only the 48K model is emulated; 128K/+2/+3 machines, disk interfaces and
  snapshots are not supported.
- Tape files are limited to TAP and TZX formats.
- The floating bus is an empirical four-slot model based on the author's
  observations; it is not a cycle-exact hardware measurement.
- As with real machines, exact T-state timings can vary by one T-state between
  physical 48K Spectrums.

## License

Sems is distributed under the GNU General Public License v3.0. See
`LICENSE.txt` for details.

## Acknowledgment

Some `Bus` and `BusComponent` structures were inspired by the work in
[this article about building a Spectrum emulator](https://efepuntomarcos.wordpress.com/2012/08/27/hazte-un-spectrum-1-parte/#comments)
(YASS emulator development process).

Timing and opcode behaviour were checked against the World of Spectrum 48K
reference and the Z80 instruction reference at `map.grauw.nl`.
