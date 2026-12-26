#!/usr/bin/env python3
"""Applies the headless-harness-only instrumentation to temporary source copies.

The repository's production sources are never modified. The build script copies
the required files into Tools/HeadlessHarness/.build/src and runs this script on
that copy. Every replacement must match exactly once so upstream refactors fail
loudly instead of silently producing a broken harness.
"""

import sys
from pathlib import Path


def replace_once(text: str, old: str, new: str, label: str) -> str:
    count = text.count(old)
    if count != 1:
        raise SystemExit(f"patch error: {label}: expected 1 match, found {count}")
    return text.replace(old, new, 1)


def main() -> None:
    src = Path(sys.argv[1])

    # Expose the tape to the headless runner.
    path = src / "VirtualMachine.swift"
    text = path.read_text()
    text = replace_once(
        text,
        "    private let tape: Tape\n",
        "    let tape: Tape\n",
        "VirtualMachine.tape",
    )
    path.write_text(text)

    # Headless runs have no audio output; keep AudioStreamer nil so no
    # AudioQueue is created or waited on.
    path = src / "Ula.swift"
    text = path.read_text()
    text = replace_once(
        text,
        "    @exclusivity(unchecked) private var audioEnabled = true\n",
        "    @exclusivity(unchecked) private var audioEnabled = false\n",
        "Ula.audioEnabled",
    )
    text = replace_once(
        text,
        "        self.audioStreamer = AudioStreamer()\n",
        "        self.audioStreamer = nil\n",
        "Ula.audioStreamer init",
    )
    text = replace_once(
        text,
        "            self.audioStreamer.stop()\n",
        "            self.audioStreamer?.stop()\n",
        "Ula.audioStreamer stop",
    )
    path.write_text(text)

    # Track contention per instruction only in the harness copy.
    path = src / "Clock.swift"
    text = path.read_text()
    text = replace_once(
        text,
        "    @exclusivity(unchecked) var frameTCycles: Int = 0\n"
        "    @exclusivity(unchecked) var cycles: Int = 0\n",
        "    @exclusivity(unchecked) var frameTCycles: Int = 0\n"
        "    @exclusivity(unchecked) var cycles: Int = 0\n"
        "    var contentionTCycles: Int = 0\n",
        "Clock.contentionTCycles property",
    )
    text = replace_once(
        text,
        "    func reset() {\n"
        "        cycles = 0\n"
        "    }\n",
        "    func reset() {\n"
        "        cycles = 0\n"
        "        contentionTCycles = 0\n"
        "    }\n",
        "Clock.reset contention",
    )
    text = replace_once(
        text,
        "        return delay\n"
        "    }\n"
        "}\n",
        "        contentionTCycles += delay\n"
        "        return delay\n"
        "    }\n"
        "}\n",
        "Clock.contentionTCycles accumulation",
    )
    path.write_text(text)

    # Add lightweight tape block events to the trace.
    path = src / "Tape.swift"
    text = path.read_text()
    text = replace_once(
        text,
        "    private var pauseEdgeEmitted = false\n",
        "    private var pauseEdgeEmitted = false\n\n"
        "    var debugCallback: ((String) -> Void)?\n"
        "    private var debugBlockCount = 0\n",
        "Tape.debug properties",
    )
    text = replace_once(
        text,
        "        self.lastLevel = .off\n"
        "        self.ula.setTapeLevel(value: self.lastLevel.rawValue)\n"
        "    }\n"
        "    \n"
        "    func stop() {\n",
        "        self.lastLevel = .off\n"
        "        self.ula.setTapeLevel(value: self.lastLevel.rawValue)\n"
        "        self.debugCallback?(\"tape.start()\")\n"
        "    }\n"
        "    \n"
        "    func stop() {\n",
        "Tape.start log",
    )
    text = replace_once(
        text,
        "    func stop() {\n"
        "        self.lastLevel = .off\n",
        "    func stop() {\n"
        "        if self.isPlaying {\n"
        "            self.debugCallback?(\"tape.stop()\")\n"
        "        }\n"
        "        self.lastLevel = .off\n",
        "Tape.stop log",
    )
    text = replace_once(
        text,
        "        if !self.pauseEdgeEmitted {\n"
        "            self.pauseEdgeEmitted = true\n"
        "            self.lastLevel = self.lastLevel == .off ? .on : .off\n"
        "            self.ula.setTapeLevel(value: self.lastLevel.rawValue)\n"
        "        }\n",
        "        if !self.pauseEdgeEmitted {\n"
        "            self.pauseEdgeEmitted = true\n"
        "            self.lastLevel = self.lastLevel == .off ? .on : .off\n"
        "            self.ula.setTapeLevel(value: self.lastLevel.rawValue)\n"
        "            self.debugCallback?(\"tape.pauseToggle level=\\(self.lastLevel.rawValue)\")\n"
        "        }\n",
        "Tape.pause toggle log",
    )
    text = replace_once(
        text,
        "        if self.tCycle >= pauseValue * kTStatesPerMilliSecond {\n"
        "            self.status = .sendingData\n"
        "            self.tCycle = 0\n"
        "            self.pauseEdgeEmitted = false\n"
        "        }\n",
        "        if self.tCycle >= pauseValue * kTStatesPerMilliSecond {\n"
        "            self.debugCallback?(\"tape.pauseFinished #\\(self.debugBlockCount)\")\n"
        "            self.status = .sendingData\n"
        "            self.tCycle = 0\n"
        "            self.pauseEdgeEmitted = false\n"
        "        }\n",
        "Tape.pause finished log",
    )
    text = replace_once(
        text,
        "        if !self.loader.eof {\n"
        "            self.tapeBlockToSend = try! loader.readBlock()\n"
        "            \n"
        "            if self.tapeBlockToSend.description == \"Pause\" {\n",
        "        if !self.loader.eof {\n"
        "            self.tapeBlockToSend = try! loader.readBlock()\n"
        "            self.debugBlockCount += 1\n"
        "            self.debugCallback?(\"tape.readBlock #\\(self.debugBlockCount): '\\(self.tapeBlockToSend.description)' size=\\(self.tapeBlockToSend.size) parts=\\(self.tapeBlockToSend.parts.count) pauseAfter=\\(self.tapeBlockToSend.pauseAfterBlock.map(String.init) ?? \"nil\")\")\n"
        "            \n"
        "            if self.tapeBlockToSend.description == \"Pause\" {\n",
        "Tape.readBlock log",
    )
    text = replace_once(
        text,
        "        if self.indexTapeBlockPart < self.tapeBlockToSend.parts.count {\n"
        "            self.sendTapeBlockPart()\n"
        "        } else {\n"
        "            self.pauseEdgeEmitted = false\n"
        "            self.status = .pause\n"
        "        }\n",
        "        if self.indexTapeBlockPart < self.tapeBlockToSend.parts.count {\n"
        "            self.sendTapeBlockPart()\n"
        "        } else {\n"
        "            self.debugCallback?(\"tape.blockDone #\\(self.debugBlockCount): '\\(self.tapeBlockToSend.description)'\")\n"
        "            self.pauseEdgeEmitted = false\n"
        "            self.status = .pause\n"
        "        }\n",
        "Tape.blockDone log",
    )
    path.write_text(text)


if __name__ == "__main__":
    main()
