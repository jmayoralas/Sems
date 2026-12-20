import Foundation
import Darwin
import JMZeta80
@testable import SemsCore

struct TraceEntry {
    var pc: UInt16
    var sp: UInt16
    var af: UInt16
    var bc: UInt16
    var de: UInt16
    var hl: UInt16
    var ix: UInt16
    var iy: UInt16
    var i: UInt8
    var r: UInt8
    var status: UInt8       // bit0 IFF1, bit1 IFF2, bits2-3 IM, bit4 halted, bit5 int_req, bit6 tape playing
    var opAfter: UInt8      // regs.ir after the instruction (last fetched opcode byte)
    var postPC: UInt16
    var cycles: UInt16      // clock.getCycles() after vm.step()
    var contention: UInt16  // clock.contentionTCycles after vm.step()
    var frameCycles: Int32  // frameTCycles before instruction
    var totalTStates: UInt64 // emulated frame-time before instruction
}

final class Harness {
    let clock: Clock
    let screen: VmScreen
    let bus: Bus16
    let cpu: Cpu
    let ula: Ula
    let vm: VirtualMachine
    let romBytes: [UInt8]

    let ringCapacity: Int
    var ring: [TraceEntry]
    var ringHead: Int = 0
    var totalEntries: UInt64 = 0

    var instrCount: UInt64 = 0
    var frameCount: UInt64 = 0
    var emulatedTStates: UInt64 = 0
    var cpuTStates: UInt64 = 0
    var events: [String] = []
    var interestingHits: [UInt16: Int] = [:]
    var detectPCZero = false
    var stopRequested = false
    var triggerReason: String? = nil
    var finalRegs: InternalRegisters? = nil
    var finalStatus: InternalDebugStatus? = nil
    var tapeStoppedAtFrame: UInt64? = nil
    var seenRAMExecution = false
    var seenCustomLoaderExecution = false
    var maxFrames: UInt64
    var maxInstructions: UInt64

    init(romPath: String, ringCapacity: Int = 131072, maxFrames: UInt64 = 5000, maxInstructions: UInt64 = 120_000_000) throws {
        self.ringCapacity = ringCapacity
        self.ring = [TraceEntry](repeating: TraceEntry(pc: 0, sp: 0, af: 0, bc: 0, de: 0, hl: 0, ix: 0, iy: 0, i: 0, r: 0, status: 0, opAfter: 0, postPC: 0, cycles: 0, contention: 0, frameCycles: 0, totalTStates: 0), count: ringCapacity)
        self.maxFrames = maxFrames
        self.maxInstructions = maxInstructions

        let clock = Clock()
        let screen = VmScreen(zoomFactor: 1)
        let bus = Bus16(clock: clock, screen: screen)
        let cpu = Cpu(bus: bus, clock: clock)
        let ula = Ula(screen: screen, clock: clock)
        let vm = VirtualMachine(bus: bus, cpu: cpu, ula: ula, clock: clock, screen: screen)

        self.clock = clock
        self.screen = screen
        self.bus = bus
        self.cpu = cpu
        self.ula = ula
        self.vm = vm

        // Audio is disabled in the temporary Ula copy; no need to call toggleWarp().
        let rom = [UInt8](try Data(contentsOf: URL(fileURLWithPath: romPath)))
        self.romBytes = rom
        try vm.loadRomAtAddress(0x0000, data: rom)

        vm.tape.debugCallback = { [weak self] message in
            self?.logEvent(message, echo: true)
            if message.contains("readBlock") || message.contains("blockDone") {
                self?.logScreen(message)
            }
        }
    }

    func logEvent(_ message: String, echo: Bool = false) {
        let line = "[instr=\(instrCount) frame=\(frameCount) t=\(emulatedTStates)] \(message)"
        events.append(line)
        if echo {
            let data = Data((line + "\n").utf8)
            FileHandle.standardError.write(data)
        }
    }

    func peekByte(_ address: UInt16) -> UInt8 {
        return bus.dumpFromAddress(Int(address), count: 1).first ?? 0xFF
    }

    func screenText() -> [String] {
        // 48K ROM font: char 0x20..0x7F at 0x3D00.
        var font = [[UInt8]]()
        font.reserveCapacity(96)
        for code in 0..<96 {
            let base = 0x3D00 + code * 8
            font.append(Array(romBytes[base..<(base + 8)]))
        }
        var lines = [String]()
        for row in 0..<24 {
            var line = ""
            for col in 0..<32 {
                let base = 0x4000 + ((row / 8) << 11) + ((row % 8) << 5) + col
                var glyph = [UInt8](repeating: 0, count: 8)
                for i in 0..<8 { glyph[i] = peekByte(UInt16(base + i * 0x100)) }
                var matched: Character = "?"
                for (idx, candidate) in font.enumerated() {
                    if candidate == glyph {
                        let code = UInt8(0x20 + idx)
                        matched = code >= 0x20 && code < 0x7F ? Character(UnicodeScalar(code)) : Character("?")
                        break
                    }
                }
                // Also try inverted glyphs (inverse video).
                if matched == "?" {
                    let inv = glyph.map { ~$0 }
                    for (idx, candidate) in font.enumerated() {
                        if candidate == inv {
                            let code = UInt8(0x20 + idx)
                            matched = code >= 0x20 && code < 0x7F ? Character(UnicodeScalar(code)) : Character("?")
                            break
                        }
                    }
                }
                line.append(matched)
            }
            // trim trailing spaces
            while let last = line.last, last == " " { line.removeLast() }
            lines.append(line)
        }
        return lines
    }

    func logScreen(_ label: String) {
        let lines = screenText()
        var nonEmpty = [String]()
        for (i, l) in lines.enumerated() where !l.isEmpty {
            nonEmpty.append(String(format: "%02d|%@", i, l))
        }
        logEvent("SCREEN [\(label)]:\n" + nonEmpty.joined(separator: "\n"))
    }

    func step() {
        if stopRequested { return }

        let pre = cpu.getInternalRegisters()
        let status = cpu.getDebugStatus()
        let prePC = pre.pc
        let frameBefore = clock.frameTCycles
        let tapePlayingBefore = vm.tapeIsPlaying()

        let statusByte: UInt8 =
            (status.iff1 ? 1 : 0) |
            (status.iff2 ? 2 : 0) |
            (UInt8(status.int_mode & 0x03) << 2) |
            (status.halted ? 16 : 0) |
            (cpu.int_req ? 32 : 0) |
            (tapePlayingBefore ? 64 : 0)

        vm.step()

        let post = cpu.getInternalRegisters()
        let postStatus = cpu.getDebugStatus()
        let frameAfter = clock.frameTCycles
        let cycles = clock.getCycles()
        let contention = clock.contentionTCycles

        let wrapped = frameAfter < frameBefore
        let deltaTStates = wrapped ? frameAfter + FRAME_TSTATES - frameBefore : frameAfter - frameBefore
        if wrapped { frameCount += 1 }

        let entry = TraceEntry(
            pc: prePC,
            sp: pre.sp,
            af: pre.af,
            bc: pre.bc,
            de: pre.de,
            hl: pre.hl,
            ix: pre.ix,
            iy: pre.iy,
            i: pre.i,
            r: pre.r,
            status: statusByte,
            opAfter: post.ir,
            postPC: post.pc,
            cycles: UInt16(clamping: cycles),
            contention: UInt16(clamping: contention),
            frameCycles: Int32(frameBefore),
            totalTStates: emulatedTStates
        )
        ring[ringHead] = entry
        ringHead = (ringHead + 1) % ringCapacity
        totalEntries += 1

        emulatedTStates += UInt64(deltaTStates)
        cpuTStates += UInt64(max(0, cycles + contention))
        instrCount += 1

        if !seenRAMExecution && post.pc >= 0x8000 {
            seenRAMExecution = true
            logEvent(String(format: "first PC in RAM: $%04X (after instruction at $%04X)", post.pc, prePC))
        }
        if !seenCustomLoaderExecution && post.pc >= 0xBD00 && post.pc <= 0xBFFF {
            seenCustomLoaderExecution = true
            logEvent(String(format: "first PC in custom loader range $BD00-$BFFF: $%04X", post.pc))
        }

        // Milestones for the ROM tape routine.
        switch prePC {
        case 0x0556, 0x056B, 0x05E2:
            let hits = (interestingHits[prePC] ?? 0) + 1
            interestingHits[prePC] = hits
            if hits <= 12 {
                logEvent(String(format: "PC hit $%04X (#%d)", prePC, hits))
            }
        default:
            break
        }

        if tapePlayingBefore && !vm.tapeIsPlaying() {
            if tapeStoppedAtFrame == nil {
                tapeStoppedAtFrame = frameCount
            }
            logEvent("tape is no longer playing")
        }

        if detectPCZero && post.pc == 0x0000 && prePC != 0x0000 {
            triggerReason = String(format: "PC became $0000 after instruction at $%04X (opcode %02X)", prePC, post.ir)
            finalRegs = post
            finalStatus = postStatus
            stopRequested = true
            logEvent("TRIGGER: \(triggerReason!)", echo: true)
            return
        }

        if let stopFrame = tapeStoppedAtFrame, frameCount >= stopFrame + 150 {
            triggerReason = "tape stopped and 150 extra frames elapsed without PC reaching $0000"
            finalRegs = post
            finalStatus = postStatus
            stopRequested = true
            return
        }

        if frameCount >= maxFrames {
            triggerReason = "maxFrames reached (\(maxFrames))"
            finalRegs = post
            finalStatus = postStatus
            stopRequested = true
            return
        }

        if instrCount >= maxInstructions {
            triggerReason = "maxInstructions reached (\(maxInstructions))"
            finalRegs = post
            finalStatus = postStatus
            stopRequested = true
            return
        }

        finalRegs = post
        finalStatus = postStatus
    }

    func runFrames(_ frames: Int) {
        let target = frameCount + UInt64(frames)
        while frameCount < target && !stopRequested {
            step()
        }
    }

    func tap(_ char: Character, specials: SpecialKeys = [], holdFrames: Int = 3, gapFrames: Int = 10) {
        let lkBefore = UInt16(peekByte(0x5C08)) | (UInt16(peekByte(0x5C09)) << 8)
        vm.specialKeyUpdate(special_keys: specials)
        vm.keyDown(char: char)
        runFrames(holdFrames)
        let lkHeld = UInt16(peekByte(0x5C08)) | (UInt16(peekByte(0x5C09)) << 8)
        vm.keyUp(char: char)
        vm.specialKeyUpdate(special_keys: [])
        runFrames(gapFrames)
        let lkAfter = UInt16(peekByte(0x5C08)) | (UInt16(peekByte(0x5C09)) << 8)
        logEvent(String(format: "tap '%@' specials=0x%X LAST_K before=%04X held=%04X after=%04X PC=%04X", String(char), specials.rawValue, lkBefore, lkHeld, lkAfter, cpu.getInternalRegisters().pc))
    }

    func snapshotMemory() -> [UInt8] {
        var mem = [UInt8](repeating: 0, count: 0x10000)
        for i in 0..<0x10000 {
            mem[i] = bus.dumpFromAddress(i, count: 1).first ?? 0xFF
        }
        return mem
    }

    func statusString(_ status: UInt8) -> String {
        let iff1 = status & 1 != 0 ? 1 : 0
        let iff2 = status & 2 != 0 ? 1 : 0
        let im = Int((status >> 2) & 0x03)
        let halted = status & 16 != 0 ? 1 : 0
        let intReq = status & 32 != 0 ? 1 : 0
        let tape = status & 64 != 0 ? 1 : 0
        return "iff=\(iff1)/\(iff2) im=\(im) halt=\(halted) int=\(intReq) tape=\(tape)"
    }

    func writeDump(to path: String, stdoutTail: Int = 350) throws {
        let snapshot = snapshotMemory()
        let dumpClock = Clock()
        let dumpBus = Bus16(clock: dumpClock, screen: screen)
        let ram = Ram(base_address: 0x0000, block_size: 0x10000)
        ram.buffer = snapshot
        dumpBus.addBusComponent(ram)
        let disasm = Disassembler(dataBus: dumpBus)

        var lines: [String] = []
        lines.reserveCapacity(2048)
        lines.append("=== Sems headless trace ===")
        lines.append("trigger: \(triggerReason ?? "none")")
        lines.append("instructions: \(instrCount) frames: \(frameCount) emulatedTStates: \(emulatedTStates) cpuTStates: \(cpuTStates)")
        if let regs = finalRegs {
            lines.append(String(format: "final regs: AF=%04X BC=%04X DE=%04X HL=%04X IX=%04X IY=%04X PC=%04X SP=%04X I=%02X R=%02X IR(last op)=%02X", regs.af, regs.bc, regs.de, regs.hl, regs.ix, regs.iy, regs.pc, regs.sp, regs.i, regs.r, regs.ir))
        }
        if let st = finalStatus {
            lines.append("final status: iff=\(st.iff1)/\(st.iff2) im=\(st.int_mode) halt=\(st.halted) pending=\(st.pending_execution)")
        }
        lines.append(String(format: "final clock: frameTCycles=%d cycles=%d contentionTCycles=%d", clock.frameTCycles, clock.getCycles(), clock.contentionTCycles))
        lines.append("interestingPC hits: " + interestingHits.keys.sorted().map { String(format: "$%04X=%d", $0, interestingHits[$0]!) }.joined(separator: " "))
        lines.append("")
        lines.append("=== events ===")
        lines.append(contentsOf: events)
        lines.append("")

        let available: Int
        let startIndex: Int
        if totalEntries <= UInt64(ringCapacity) {
            available = Int(totalEntries)
            startIndex = 0
        } else {
            available = ringCapacity
            startIndex = ringHead
        }
        let skipped = totalEntries > UInt64(ringCapacity) ? totalEntries - UInt64(ringCapacity) : 0
        lines.append("=== trace (last \(available) instructions, skipped \(skipped)) ===")

        var tailLines: [String] = []
        tailLines.reserveCapacity(stdoutTail)

        let tailStart = max(0, available - stdoutTail)
        for k in 0..<available {
            let idx = (startIndex + k) % ringCapacity
            let e = ring[idx]

            disasm.org(e.pc)
            let inst = disasm.next()
            let asm = inst.toString()
            let dump = inst.dump()

            let line = String(
                format: "#%010llu PC=%04X SP=%04X AF=%04X BC=%04X DE=%04X HL=%04X IX=%04X IY=%04X I=%02X R=%02X op=%02X cyc=%d cont=%d frame=%d t=%llu %@ | %@ %@ -> %04X",
                instrCount - UInt64(available - k),
                e.pc, e.sp, e.af, e.bc, e.de, e.hl, e.ix, e.iy, e.i, e.r, e.opAfter,
                Int(e.cycles), Int(e.contention), Int(e.frameCycles), e.totalTStates,
                statusString(e.status), dump, asm, e.postPC
            )
            lines.append(line)
            if k >= tailStart {
                tailLines.append(line)
            }
        }

        let text = lines.joined(separator: "\n") + "\n"
        try text.write(toFile: path, atomically: true, encoding: .utf8)
        try Data(snapshot).write(to: URL(fileURLWithPath: path + ".mem"))

        print("trace escrito en: \(path)")
        print(String(format: "trigger: %@", triggerReason ?? "none"))
        print("instructions=\(instrCount) frames=\(frameCount) emulatedTStates=\(emulatedTStates)")
        if let regs = finalRegs {
            print(String(format: "final regs: AF=%04X BC=%04X DE=%04X HL=%04X IX=%04X IY=%04X PC=%04X SP=%04X I=%02X R=%02X", regs.af, regs.bc, regs.de, regs.hl, regs.ix, regs.iy, regs.pc, regs.sp, regs.i, regs.r))
        }
        print("---- events ----")
        for e in events { print(e) }
        print("---- last \(tailLines.count) instructions ----")
        for l in tailLines { print(l) }
    }
}

// MARK: - Main

let args = CommandLine.arguments
guard args.count >= 4 else {
    let msg = "uso: harness <tap> <outputTrace> <rom> [maxFrames] [ringCapacity]\n"
    FileHandle.standardError.write(Data(msg.utf8))
    exit(2)
}
let tapPath = args[1]
let outputPath = args[2]
let romPath = args[3]
let maxFrames = args.count > 4 ? (UInt64(args[4]) ?? 5000) : 5000
let ringCapacity = args.count > 5 ? (Int(args[5]) ?? 131072) : 131072

do {
    let h = try Harness(romPath: romPath, ringCapacity: ringCapacity, maxFrames: maxFrames)

    do {
        try h.vm.openTape(path: tapPath)
    } catch {
        FileHandle.standardError.write(Data("error abriendo tap: \(error)\n".utf8))
        exit(1)
    }

    h.logEvent("tape opened: \(tapPath)")
    do {
        let directory = try h.vm.getBlockDirectory()
        h.logEvent("tape directory entries: \(directory.count)")
        for (i, entry) in directory.enumerated() {
            h.logEvent("  block[\(i)] type='\(entry.type)'")
        }
    } catch {
        h.logEvent("could not read tape directory: \(error)")
    }

    // Spectrum 48K boot to BASIC editor.
    h.runFrames(100)
    h.logScreen("boot 100 frames")
    h.runFrames(300)
    h.logEvent("boot wait done: PC=" + String(format: "$%04X", h.cpu.getInternalRegisters().pc))
    h.logScreen("boot 400 frames")

    // Type LOAD "" + Enter (instant load is OFF).
    h.tap("j", specials: .capsShift, holdFrames: 5)
    h.logScreen("after LOAD")
    h.tap("p", specials: .symbolShift, holdFrames: 5)
    h.logScreen("after quote 1")
    h.tap("p", specials: .symbolShift, holdFrames: 5)
    h.logScreen("after quote 2")
    h.tap("*", holdFrames: 5)
    h.runFrames(100)
    h.logEvent("LOAD \"\" + Enter typed; PC=" + String(format: "$%04X", h.cpu.getInternalRegisters().pc))
    h.logScreen("after LOAD \"\" + Enter")

    // Play tape, then press any key.
    do {
        try h.vm.startTape()
    } catch {
        FileHandle.standardError.write(Data("error arrancando cinta: \(error)\n".utf8))
        exit(1)
    }
    h.runFrames(5)
    h.detectPCZero = true
    h.tap(" ", holdFrames: 6)
    h.logEvent("Play + any key done; PC=" + String(format: "$%04X", h.cpu.getInternalRegisters().pc))
    h.logScreen("after Play + any key")

    while !h.stopRequested {
        h.step()
    }

    try h.writeDump(to: outputPath)
} catch {
    FileHandle.standardError.write(Data("error fatal: \(error)\n".utf8))
    exit(1)
}
