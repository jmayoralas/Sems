//
//  SemsTests.swift
//  SemsTests
//
//  Created by Jose Luis Fernandez-Mayoralas on 15/11/18.
//  Copyright © 2018 LomoCorp. All rights reserved.
//

import XCTest
@testable import Sems
import JMZeta80

class SemsTests: XCTestCase {
    var vm: VirtualMachine!
    var clock: Clock!
    var screen: VmScreen!
    var bus: Bus16!
    var cpu: Cpu!
    var ula: Ula!
    
    override func setUp() {
        // Put setup code here. This method is called before the invocation of each test method in the class.
        clock = Clock()
        screen = VmScreen(zoomFactor: 1)
        bus = Bus16(clock: clock, screen: screen)
        cpu = Cpu(bus: bus, clock: clock)
        ula = Ula(screen: screen, clock: clock)
        
        vm = VirtualMachine(bus: bus, cpu: cpu, ula: ula, clock: clock, screen: screen)
        loadRomData()
    }
    
    private func loadRomData() {
        let data = NSDataAsset(name: "Rom48k")!.data as NSData
        var buffer = [UInt8](repeating: 0, count: data.length)
        (data as NSData).getBytes(&buffer, length: data.length)
        
        try! self.vm.loadRomAtAddress(0x0000, data: buffer)
    }

    override func tearDown() {
        // Put teardown code here. This method is called after the invocation of each test method in the class.
    }

    func write(data: [UInt8], atAddress address: UInt16, inBus bus: Bus16) {
        var laddress = address
        
        for byte in data {
            bus.write(laddress, value: byte)
            laddress += 1
        }
    }

    func testScreenTiming() {
        cpu.org(0x8000)
        
        write(data: [0x3E, 0x06, 0xD3, 0xFE], atAddress: 0x8000, inBus: bus)
        
        clock.frameTCycles = 14112 - 11 - 7
        vm.step()
        vm.step()
        XCTAssertEqual(clock.frameTCycles, 14112)
    }
    
    func testOpensTzxWithHighBitBlockName() throws {
        var bytes: [UInt8] = Array("ZXTape!".utf8) + [0x1A, 0x01, 0x14]
        bytes.append(0x10) // Standard speed data block
        bytes += [0xE8, 0x03] // Pause 1000 ms

        let name: [UInt8] = [0xFF] + Array(repeating: 0x41, count: 9)
        let blockData: [UInt8] = [0x00, 0x00] + name
        bytes += [UInt8(blockData.count & 0xFF), UInt8((blockData.count >> 8) & 0xFF)]
        bytes += blockData

        let path = NSTemporaryDirectory() + "sems-test-\(UUID().uuidString).tzx"
        try Data(bytes).write(to: URL(fileURLWithPath: path))
        defer { try? FileManager.default.removeItem(atPath: path) }

        let loader = TapeLoader()
        try loader.open(path: path)

        let blocks = try loader.getBlockDirectory()
        XCTAssertEqual(blocks.count, 1)
        XCTAssertTrue(blocks[0].description.hasPrefix("Program:"))
    }

    func testScreenPresentationGate() {
        let gate = ScreenPresentationGate(minInterval: 0.02)

        XCTAssertTrue(gate.shouldPresent(at: 10.0))
        XCTAssertFalse(gate.shouldPresent(at: 10.01)) // presentation still pending
        XCTAssertTrue(gate.completePresentation())
        XCTAssertFalse(gate.shouldPresent(at: 10.01)) // interval not elapsed
        XCTAssertTrue(gate.shouldPresent(at: 10.025))
        XCTAssertFalse(gate.shouldPresent(at: 10.05)) // coalesced while pending

        gate.setWindowVisible(false)
        XCTAssertFalse(gate.completePresentation())
        XCTAssertFalse(gate.shouldPresent(at: 10.05)) // hidden window
        XCTAssertFalse(gate.shouldPresent(at: 11.0))

        gate.setWindowVisible(true)
        XCTAssertFalse(gate.shouldPresent(at: 10.03)) // too soon after 10.025
        XCTAssertTrue(gate.shouldPresent(at: 10.05))
    }

    func testScreenRenderingGoldenHash() {
        // Disable audio pacing so the test can advance the emulated machine freely.
        ula.toggleAudio()

        for address in 0x4000...0x5AFF {
            let value = UInt8((address &* 73 &+ (address >> 5) &* 17 &+ 0x5A) & 0xFF)
            bus.write(UInt16(address), value: value)
        }

        // 8000: LD A, 1 ; OUT (FE), A ; INC A ; JR $-5
        write(data: [0x3E, 0x01, 0xD3, 0xFE, 0x3C, 0x18, 0xFB], atAddress: 0x8000, inBus: bus)
        cpu.org(0x8000)

        for _ in 0..<200_000 {
            vm.step()
        }

        var hash: UInt64 = 14_695_981_039_346_656_037
        for pixel in screen.buffer {
            for byte in [pixel.a, pixel.r, pixel.g, pixel.b] {
                hash ^= UInt64(byte)
                hash &*= 1_099_511_628_211
            }
        }
        XCTAssertEqual(hash, 7_352_406_526_436_150_354)
    }

    func testPendingZoomAppliedOnFrameStart() {
        vm.setZoomFactor(4)
        vm.step()
        XCTAssertEqual(screen.zoomFactor, 4)
        XCTAssertEqual(screen.width, 1280)
        XCTAssertEqual(screen.height, 960)
    }

    func testPendingZoomDeferredUntilFrameStart() {
        clock.frameTCycles = 100
        vm.setZoomFactor(4)
        vm.step()
        XCTAssertEqual(screen.zoomFactor, 1)
    }

    func testZoomFactor() {
        XCTAssertEqual(screen.width, 320)
        XCTAssertEqual(screen.height, 240)
        XCTAssertEqual(screen.buffer.count, kBaseWidth * kBaseHeight)

        screen.setZoomFactor(zoomFactor: 4)
        XCTAssertEqual(screen.zoomFactor, 4)
        XCTAssertEqual(screen.width, 1280)
        XCTAssertEqual(screen.height, 960)
        XCTAssertEqual(screen.buffer.count, kBaseWidth * kBaseHeight)
        XCTAssertFalse(screen.updateScreenBufferIfNeeded())

        screen.setZoomFactor(zoomFactor: 2)
        XCTAssertEqual(screen.zoomFactor, 2)
        XCTAssertEqual(screen.width, 640)
        XCTAssertEqual(screen.height, 480)
        XCTAssertEqual(screen.buffer.count, kBaseWidth * kBaseHeight)
    }

    func testContentionDelaysMatchPattern() {
        let pattern = [6, 5, 4, 3, 2, 1, 0, 0]

        func expectedDelay(_ tCycle: Int) -> Int {
            guard FIRST_CONTENDED_TSTATE <= tCycle && tCycle < LAST_CONTENDED_TSTATE else {
                return 0
            }
            let index = (tCycle - ((tCycle + 1) / SCANLINE_TSTATES) * SCANLINE_TSTATES) + 1
            return index < 128 ? pattern[index % pattern.count] : 0
        }

        for tCycle in 0...FRAME_TSTATES {
            clock.frameTCycles = tCycle
            clock.cycles = 0
            clock.applyContention()
            XCTAssertEqual(clock.frameTCycles, tCycle + expectedDelay(tCycle), "tCycle \(tCycle)")
        }

        for tCycle in stride(from: 0, through: FRAME_TSTATES, by: 37) {
            clock.frameTCycles = tCycle
            clock.cycles = 0
            clock.add(address: 0x4000, cycles: 7)

            var frame = tCycle
            var total = 0
            for _ in 0..<7 {
                let step = expectedDelay(frame) + 1
                frame += step
                total += step
            }
            XCTAssertEqual(clock.frameTCycles, frame, "contended tCycle \(tCycle)")
            XCTAssertEqual(clock.cycles, total, "contended cycles \(tCycle)")

            clock.frameTCycles = tCycle
            clock.cycles = 0
            clock.add(address: 0x8000, cycles: 7)
            XCTAssertEqual(clock.frameTCycles, tCycle + 7, "uncontended tCycle \(tCycle)")
            XCTAssertEqual(clock.cycles, 7, "uncontended cycles \(tCycle)")
        }
    }

    func testBusFastPathMemorySemantics() {
        let romByte = bus.read(0x0000)
        bus.write(0x0000, value: romByte ^ 0xFF)
        XCTAssertEqual(bus.read(0x0000), romByte)

        clock.frameTCycles = 20000
        bus.write(0x4000, value: 0xA5)
        XCTAssertEqual(bus.read(0x4000), 0xA5)
        XCTAssertGreaterThan(clock.frameTCycles, 20000)

        clock.frameTCycles = 0
        bus.write(0x8000, value: 0x5A)
        XCTAssertEqual(bus.read(0x8000), 0x5A)
        XCTAssertEqual(clock.frameTCycles, 0)
    }

    func testDisasmDDCB() {
        let disasm = Disassembler(dataBus: bus)
        cpu.org(0x8000)
        disasm.org(0x8000)
        
        write(data: [0xDD, 0xCB, 0xFE, 0x00], atAddress: 0x8000, inBus: bus)
        let inst = disasm.next()
        XCTAssertEqual(inst.toString(), "rlc (ix+$FE) -> b")
    }
    
    func testDisasmFD() {
        let disasm = Disassembler(dataBus: bus)
        cpu.org(0x8000)
        disasm.org(0x8000)
        
        write(data: [0xFD, 0xBE, 0xFE], atAddress: 0x8000, inBus: bus)
        let inst = disasm.next()
        XCTAssertEqual(inst.toString(), "cp (iy+$FE)")
    }
    
    func testDebuggerSupportParseHexValue() {
        // No prefixes (byte values): 1-2 digits
        XCTAssertEqual(DebuggerSupport.parseHexValue("0", prefixes: [], maxDigits: 2), 0x00)
        XCTAssertEqual(DebuggerSupport.parseHexValue("f", prefixes: [], maxDigits: 2), 0x0F)
        XCTAssertEqual(DebuggerSupport.parseHexValue("AB", prefixes: [], maxDigits: 2), 0xAB)
        XCTAssertEqual(DebuggerSupport.parseHexValue(" ff ", prefixes: [], maxDigits: 2), 0xFF)
        XCTAssertNil(DebuggerSupport.parseHexValue("", prefixes: [], maxDigits: 2))
        XCTAssertNil(DebuggerSupport.parseHexValue("123", prefixes: [], maxDigits: 2))
        XCTAssertNil(DebuggerSupport.parseHexValue("gh", prefixes: [], maxDigits: 2))
        
        // "$" prefix only (register values)
        XCTAssertEqual(DebuggerSupport.parseHexValue("$1234", prefixes: ["$"], maxDigits: 4), 0x1234)
        XCTAssertNil(DebuggerSupport.parseHexValue("0x12", prefixes: ["$"], maxDigits: 4))
        XCTAssertNil(DebuggerSupport.parseHexValue("$", prefixes: ["$"], maxDigits: 4))
        
        // "$", "0x", "0X" prefixes (addresses)
        XCTAssertEqual(DebuggerSupport.parseHexValue("$1234", prefixes: ["$", "0x", "0X"], maxDigits: 4), 0x1234)
        XCTAssertEqual(DebuggerSupport.parseHexValue("0x1234", prefixes: ["$", "0x", "0X"], maxDigits: 4), 0x1234)
        XCTAssertEqual(DebuggerSupport.parseHexValue("0X1ABc", prefixes: ["$", "0x", "0X"], maxDigits: 4), 0x1ABC)
        XCTAssertEqual(DebuggerSupport.parseHexValue("1234", prefixes: ["$", "0x", "0X"], maxDigits: 4), 0x1234)
        XCTAssertEqual(DebuggerSupport.parseHexValue("  $00FF  ", prefixes: ["$", "0x", "0X"], maxDigits: 4), 0x00FF)
        XCTAssertNil(DebuggerSupport.parseHexValue("0x", prefixes: ["$", "0x", "0X"], maxDigits: 4))
        XCTAssertNil(DebuggerSupport.parseHexValue("12345", prefixes: ["$", "0x", "0X"], maxDigits: 4))
        XCTAssertNil(DebuggerSupport.parseHexValue("12 34", prefixes: ["$", "0x", "0X"], maxDigits: 4))
    }
    
    // MARK: Debug memory access tests
    
    func testDebugMemoryAccessDoesNotAlterClock() {
        // contention zone: normal bus access would apply contention here
        clock.frameTCycles = 20000
        clock.cycles = 0
        
        // ULA memory: real read/write without clock effects (the normal
        // bus.read would apply contention here, so it is not used)
        bus.debugWrite(0x4000, value: 0xA5)
        XCTAssertEqual(bus.debugRead(0x4000), 0xA5)
        
        // RAM: real read/write without clock effects
        bus.debugWrite(0x8000, value: 0x5A)
        XCTAssertEqual(bus.debugRead(0x8000), 0x5A)
        XCTAssertEqual(bus.read(0x8000), 0x5A)
        
        // ROM: reads direct, writes ignored
        let romByte = bus.debugRead(0x0000)
        bus.debugWrite(0x0000, value: romByte ^ 0xFF)
        XCTAssertEqual(bus.debugRead(0x0000), romByte)
        XCTAssertEqual(bus.read(0x0000), romByte)
        
        XCTAssertEqual(clock.frameTCycles, 20000)
        XCTAssertEqual(clock.cycles, 0)
    }
    
    func testDebugReadBlock() {
        bus.debugWrite(0x8000, value: 0x11)
        bus.debugWrite(0x8001, value: 0x22)
        XCTAssertEqual(bus.debugReadBlock(from: 0x8000, count: 2), [0x11, 0x22])
        
        // empty block
        XCTAssertEqual(bus.debugReadBlock(from: 0x8000, count: 0), [UInt8]())
        
        // address wraps around the end of the address space
        bus.debugWrite(0xFFFE, value: 0x33)
        bus.debugWrite(0xFFFF, value: 0x44)
        let wrapped = bus.debugReadBlock(from: 0xFFFE, count: 4)
        XCTAssertEqual(wrapped.count, 4)
        XCTAssertEqual(wrapped[0], 0x33)
        XCTAssertEqual(wrapped[1], 0x44)
        XCTAssertEqual(wrapped[2], bus.read(0x0000))
        XCTAssertEqual(wrapped[3], bus.read(0x0001))
        
        // the whole 64 KB space can be read
        XCTAssertEqual(bus.debugReadBlock(from: 0x0000, count: 0x10000).count, 0x10000)
    }
    
    func testVirtualMachineDebugMemory() {
        clock.frameTCycles = 20000
        
        vm.debugWriteMemory(0x4000, value: 0xC3)
        XCTAssertEqual(vm.debugReadMemory(0x4000), 0xC3)
        XCTAssertEqual(clock.frameTCycles, 20000)
        
        vm.debugWriteMemory(0x9000, value: 0x7B)
        XCTAssertEqual(vm.debugReadMemory(0x9000), 0x7B)
        XCTAssertEqual(clock.frameTCycles, 20000)
        
        let block = vm.debugReadMemoryBlock(from: 0x9000, count: 3)
        XCTAssertEqual(block, [0x7B, 0x00, 0x00])
        XCTAssertEqual(clock.frameTCycles, 20000)
    }
    
    // MARK: Disassembler tests
    
    func testDisassemblerDoesNotAlterClock() {
        // contiguous code in the contended ULA memory zone
        write(data: [0x01, 0x34, 0x12, 0x18, 0xFD], atAddress: 0x4000, inBus: bus)
        
        clock.frameTCycles = 20000
        clock.cycles = 0
        
        let disasm = Disassembler(dataBus: bus)
        let instructions = disasm.disassemble(from: 0x4000, count: 2)
        
        XCTAssertEqual(instructions.count, 2)
        XCTAssertEqual(clock.frameTCycles, 20000)
        XCTAssertEqual(clock.cycles, 0)
    }
    
    func testDisassembleFromCount() {
        // ld bc,$1234 ; ex af,af'
        write(data: [0x01, 0x34, 0x12, 0x08, 0xD9], atAddress: 0x8000, inBus: bus)
        
        let disasm = Disassembler(dataBus: bus)
        let instructions = disasm.disassemble(from: 0x8000, count: 2)
        
        XCTAssertEqual(instructions.count, 2)
        XCTAssertEqual(instructions[0].address, 0x8000)
        XCTAssertEqual(instructions[0].toString(), "ld bc,$1234")
        XCTAssertEqual(instructions[1].address, 0x8003)
        XCTAssertEqual(instructions[1].toString(), "ex af,af'")
    }
    
    func testInstructionDumpOnlyRawBytes() {
        write(data: [0x01, 0x34, 0x12], atAddress: 0x8000, inBus: bus)
        
        let disasm = Disassembler(dataBus: bus)
        disasm.org(0x8000)
        let inst = disasm.next()
        
        XCTAssertEqual(inst.dump(), "01 34 12")
        XCTAssertEqual(inst.toString(), "ld bc,$1234")
    }
    
    func testInstructionDumpDoesNotRepeatBytes() {
        // DDCB: the displacement is read twice by the disassembler, but it
        // must appear only once in the raw bytes; RST is a single byte
        // instruction (its operand is synthesized, not fetched)
        write(data: [0xDD, 0xCB, 0xFE, 0x00], atAddress: 0x8000, inBus: bus)
        write(data: [0xC7], atAddress: 0x8004, inBus: bus)
        
        let disasm = Disassembler(dataBus: bus)
        let instructions = disasm.disassemble(from: 0x8000, count: 2)
        
        XCTAssertEqual(instructions[0].dump(), "DD CB FE 00")
        XCTAssertEqual(instructions[1].dump(), "C7")
    }
    
    func testRelativeJumpDestinations() {
        // jr $-3 at $8000 (base $8002) -> $7FFF
        // djnz $+2 at $8002 (base $8004) -> $8006
        // jr z, $+3 at $8004 (base $8006) -> $8009
        write(data: [0x18, 0xFD], atAddress: 0x8000, inBus: bus)
        write(data: [0x10, 0x02], atAddress: 0x8002, inBus: bus)
        write(data: [0x28, 0x03], atAddress: 0x8004, inBus: bus)
        
        let disasm = Disassembler(dataBus: bus)
        let instructions = disasm.disassemble(from: 0x8000, count: 3)
        
        XCTAssertEqual(instructions[0].toString(), "jr $7FFF")
        XCTAssertEqual(instructions[1].toString(), "djnz $8006")
        XCTAssertEqual(instructions[2].toString(), "jr z $8009")
    }
    
    // MARK: Debug control tests
    
    func testDebugPauseAndResume() {
        // disable audio pacing so the run loop advances freely
        ula.toggleAudio()
        
        // infinite loop at 0x8000: jr $-2
        write(data: [0x18, 0xFE], atAddress: 0x8000, inBus: bus)
        cpu.org(0x8000)
        
        let recorder = DebugPauseRecorder()
        vm.debugDelegate = recorder
        
        vm.run()
        vm.requestPause()
        waitForDebugPause(recorder)
        
        // paused on user request
        XCTAssertEqual(recorder.lastReason, .user)
        XCTAssertTrue(vm.isPaused)
        
        // while paused the CPU does not advance
        let cycles = vm.debugFrameTCycles()
        let pc = vm.debugCpuState().pc
        Thread.sleep(forTimeInterval: 0.05)
        XCTAssertEqual(vm.debugFrameTCycles(), cycles)
        XCTAssertEqual(vm.debugCpuState().pc, pc)
        
        // a repeated requestPause while paused does not duplicate notifications
        vm.requestPause()
        pumpMainQueue()
        XCTAssertEqual(recorder.pauseCount, 1)
        
        // resume: the CPU advances again
        vm.resume()
        XCTAssertTrue(waitFor({ vm.debugFrameTCycles() > cycles }))
        
        // leave the VM paused at the end (the run thread stays blocked)
        vm.requestPause()
        waitForDebugPause(recorder)
        XCTAssertEqual(recorder.pauseCount, 2)
    }
    
    func testDebugResumeAndStepWhileRunningAreNoOps() {
        ula.toggleAudio()
        
        write(data: [0x18, 0xFE], atAddress: 0x8000, inBus: bus)
        cpu.org(0x8000)
        
        let recorder = DebugPauseRecorder()
        vm.debugDelegate = recorder
        
        // the VM runs freely: no breakpoints, no pause request
        vm.run()
        vm.resume()
        vm.stepOneInstruction()
        pumpMainQueue()
        
        XCTAssertFalse(vm.isPaused)
        XCTAssertEqual(recorder.pauseCount, 0)
        
        // leave the VM paused at the end
        vm.requestPause()
        waitForDebugPause(recorder)
    }
    
    func testDebugStepOneInstruction() {
        ula.toggleAudio()
        
        // ld bc,$1234 at 0x8000 (10 T-states, no contention)
        write(data: [0x01, 0x34, 0x12], atAddress: 0x8000, inBus: bus)
        cpu.org(0x8000)
        
        let recorder = DebugPauseRecorder()
        vm.debugDelegate = recorder
        
        // pause before the first instruction: deterministic PC
        vm.requestPause()
        vm.run()
        waitForDebugPause(recorder)
        
        XCTAssertEqual(recorder.lastReason, .user)
        XCTAssertEqual(vm.debugCpuState().pc, 0x8000)
        XCTAssertEqual(vm.debugFrameTCycles(), 0)
        
        // one step executes exactly one instruction and pauses again
        vm.stepOneInstruction()
        waitForDebugPause(recorder)
        
        XCTAssertEqual(recorder.lastReason, .step)
        let state = vm.debugCpuState()
        XCTAssertEqual(state.pc, 0x8003)
        XCTAssertEqual(state.bc, 0x1234)
        XCTAssertEqual(vm.debugFrameTCycles(), 10)
        
        // the VM is left paused at the end
    }
    
    func testDebugBreakpointPauseAndStepOver() {
        ula.toggleAudio()
        
        // 0x8000: ld bc,$1234 ; 0x8003: ld bc,$2000 ; 0x8006: jr $-2 (loop)
        write(data: [0x01, 0x34, 0x12], atAddress: 0x8000, inBus: bus)
        write(data: [0x01, 0x00, 0x20], atAddress: 0x8003, inBus: bus)
        write(data: [0x18, 0xFE], atAddress: 0x8006, inBus: bus)
        cpu.org(0x8000)
        
        let recorder = DebugPauseRecorder()
        vm.debugDelegate = recorder
        
        vm.setBreakpoint(at: 0x8003)
        vm.run()
        waitForDebugPause(recorder)
        
        // paused before executing the instruction at the breakpoint address
        XCTAssertEqual(recorder.lastReason, .breakpoint(0x8003))
        let state = vm.debugCpuState()
        XCTAssertEqual(state.pc, 0x8003)
        XCTAssertEqual(state.bc, 0x1234)
        
        // stepping over the breakpoint executes the instruction once, without
        // re-triggering the breakpoint at the same PC, and pauses with .step
        vm.stepOneInstruction()
        waitForDebugPause(recorder)
        
        XCTAssertEqual(recorder.lastReason, .step)
        let stepped = vm.debugCpuState()
        XCTAssertEqual(stepped.pc, 0x8006)
        XCTAssertEqual(stepped.bc, 0x2000)
        
        // resume: the loop at 0x8006 runs (no immediate breakpoint re-trigger)
        vm.resume()
        let cycles = vm.debugFrameTCycles()
        XCTAssertTrue(waitFor({ vm.debugFrameTCycles() > cycles }))
        
        // leave the VM paused at the end
        vm.requestPause()
        waitForDebugPause(recorder)
    }
    
    func testDebugRemoveBreakpointThenResumeContinues() {
        ula.toggleAudio()
        
        write(data: [0x01, 0x34, 0x12], atAddress: 0x8000, inBus: bus)
        write(data: [0x01, 0x00, 0x20], atAddress: 0x8003, inBus: bus)
        write(data: [0x18, 0xFE], atAddress: 0x8006, inBus: bus)
        cpu.org(0x8000)
        
        let recorder = DebugPauseRecorder()
        vm.debugDelegate = recorder
        
        vm.setBreakpoint(at: 0x8003)
        vm.run()
        waitForDebugPause(recorder)
        XCTAssertEqual(recorder.lastReason, .breakpoint(0x8003))
        
        // removing the breakpoint lets resume() continue past it
        vm.removeBreakpoint(at: 0x8003)
        vm.resume()
        
        let cycles = vm.debugFrameTCycles()
        XCTAssertTrue(waitFor({ vm.debugFrameTCycles() > cycles }))
        
        vm.requestPause()
        waitForDebugPause(recorder)
        
        // the instruction at 0x8003 executed (BC = $2000) while paused-safe
        XCTAssertEqual(vm.debugCpuState().bc, 0x2000)
    }
    
    func testDebugBreakpointManagement() {
        XCTAssertTrue(vm.toggleBreakpoint(at: 0x8003))
        XCTAssertEqual(vm.breakpoints(), [0x8003])
        XCTAssertFalse(vm.toggleBreakpoint(at: 0x8003))
        XCTAssertEqual(vm.breakpoints(), Set<UInt16>())
        
        vm.setBreakpoint(at: 0x8000)
        vm.setBreakpoint(at: 0x8003)
        XCTAssertEqual(vm.breakpoints(), [0x8000, 0x8003])
        
        vm.removeBreakpoint(at: 0x8000)
        XCTAssertEqual(vm.breakpoints(), [0x8003])
        
        vm.clearBreakpoints()
        XCTAssertEqual(vm.breakpoints(), Set<UInt16>())
    }
    
    // MARK: Debugger session tests
    
    func testDebuggerSessionActivateDeactivate() {
        ula.toggleAudio()
        
        // infinite loop at 0x8000: jr $-2 (PC is always 0x8000 at boundaries)
        write(data: [0x18, 0xFE], atAddress: 0x8000, inBus: bus)
        cpu.org(0x8000)
        
        let session = DebuggerSession(virtualMachine: vm)
        var changeCount = 0
        session.onChange = {
            changeCount += 1
        }
        
        vm.run()
        session.activate()
        
        // the VM pauses and the session publishes the state
        XCTAssertTrue(waitFor({ session.isPaused && session.cpuState != nil }))
        XCTAssertEqual(session.cpuState?.pc, 0x8000)
        XCTAssertEqual(session.pauseReason, .user)
        XCTAssertGreaterThan(changeCount, 0)
        
        // the disassembly window follows the PC
        XCTAssertTrue(session.followsPC)
        XCTAssertEqual(session.disassemblyRows.count, 64)
        XCTAssertEqual(session.disassemblyRows.first?.address, 0x8000)
        XCTAssertEqual(session.disassemblyRows.first?.isCurrentPC, true)
        
        // deactivate clears breakpoints, unregisters the delegate and resumes
        session.setBreakpoint(at: 0x8000)
        XCTAssertTrue(session.isBreakpoint(at: 0x8000))
        
        session.deactivate()
        XCTAssertFalse(session.isPaused)
        XCTAssertNil(session.pauseReason)
        XCTAssertEqual(vm.breakpoints(), Set<UInt16>())
        XCTAssertNil(vm.debugDelegate)
        
        // leave the VM paused at the end (the run thread stays blocked)
        vm.requestPause()
        XCTAssertTrue(waitFor({ vm.isPaused }))
    }
    
    func testDebuggerSessionStep() {
        ula.toggleAudio()
        
        // ld bc,$1234 at 0x8000 (10 T-states, no contention)
        write(data: [0x01, 0x34, 0x12], atAddress: 0x8000, inBus: bus)
        cpu.org(0x8000)
        
        let session = DebuggerSession(virtualMachine: vm)
        
        vm.run()
        session.activate()
        XCTAssertTrue(waitFor({ session.isPaused && session.cpuState != nil }))
        XCTAssertEqual(session.cpuState?.pc, 0x8000)
        XCTAssertEqual(session.frameTCycles, 0)
        
        // one step: exactly one instruction, the window follows the PC
        session.step()
        XCTAssertTrue(waitFor({ session.cpuState?.pc == 0x8003 }))
        
        XCTAssertEqual(session.pauseReason, .step)
        XCTAssertTrue(session.isPaused)
        XCTAssertEqual(session.cpuState?.bc, 0x1234)
        XCTAssertEqual(session.frameTCycles, 10)
        XCTAssertEqual(session.disassemblyRows.first?.address, 0x8003)
        XCTAssertEqual(session.disassemblyRows.first?.isCurrentPC, true)
        
        // the VM is left paused at the end
    }
    
    func testDebuggerSessionStepChangeTracking() {
        ula.toggleAudio()
        
        // 0x8000: ld bc,$1234 ; 0x8003: nop ; 0x9000: scf
        write(data: [0x01, 0x34, 0x12, 0x00], atAddress: 0x8000, inBus: bus)
        write(data: [0x37], atAddress: 0x9000, inBus: bus)
        cpu.org(0x8000)
        
        let session = DebuggerSession(virtualMachine: vm)
        
        vm.run()
        session.activate()
        XCTAssertTrue(waitFor({ session.isPaused && session.cpuState != nil }))
        
        // the initial (user) pause is not a step: the sets start empty
        XCTAssertTrue(session.changedRegisters.isEmpty)
        XCTAssertTrue(session.changedFlags.isEmpty)
        
        // step 1: ld bc,$1234 -> BC, PC and R change; AF/DE/SP do not
        session.step()
        XCTAssertTrue(waitFor({ session.pauseReason == .step && session.cpuState?.pc == 0x8003 }))
        
        XCTAssertTrue(session.changedRegisters.contains("BC"))
        XCTAssertTrue(session.changedRegisters.contains("PC"))
        XCTAssertTrue(session.changedRegisters.contains("R"))
        XCTAssertFalse(session.changedRegisters.contains("AF"))
        XCTAssertFalse(session.changedRegisters.contains("DE"))
        XCTAssertFalse(session.changedRegisters.contains("SP"))
        // ld does not touch the flags
        XCTAssertTrue(session.changedFlags.isEmpty)
        
        // step 2: nop -> BC leaves the set (recomputed from scratch)
        session.step()
        XCTAssertTrue(waitFor({ session.cpuState?.pc == 0x8004 }))
        XCTAssertFalse(session.changedRegisters.contains("BC"))
        XCTAssertTrue(session.changedRegisters.contains("PC"))
        
        // flag change: scf with a known AF=$0000 -> only the carry bit flips
        guard var state = session.cpuState else {
            XCTFail("no CPU snapshot")
            return
        }
        state.af = 0x0000
        state.pc = 0x9000
        session.setCpuState(state)
        // setCpuState is not a step: it clears the sets
        XCTAssertTrue(session.changedRegisters.isEmpty)
        XCTAssertTrue(session.changedFlags.isEmpty)
        
        session.step()
        XCTAssertTrue(waitFor({ session.cpuState?.pc == 0x9001 }))
        XCTAssertEqual(session.changedFlags, ["C"])
        XCTAssertTrue(session.changedRegisters.contains("AF"))
        
        // resume clears the sets; a following user pause leaves them empty
        session.resume()
        XCTAssertTrue(session.changedRegisters.isEmpty)
        XCTAssertTrue(session.changedFlags.isEmpty)
        
        session.pause()
        XCTAssertTrue(waitFor({ session.isPaused && session.pauseReason == .user }))
        XCTAssertTrue(session.changedRegisters.isEmpty)
        XCTAssertTrue(session.changedFlags.isEmpty)
        
        // the VM is left paused at the end
    }
    
    func testDebuggerSessionNavigation() {
        ula.toggleAudio()
        
        // 0x8000: ld bc,$1234 ; 0x8003: jr $-2 (loop)
        write(data: [0x01, 0x34, 0x12], atAddress: 0x8000, inBus: bus)
        write(data: [0x18, 0xFE], atAddress: 0x8003, inBus: bus)
        cpu.org(0x8000)
        
        // deterministic pause: breakpoint at the loop address, before the session
        vm.setBreakpoint(at: 0x8003)
        vm.run()
        XCTAssertTrue(waitFor({ vm.isPaused }))
        XCTAssertEqual(vm.debugCpuState().pc, 0x8003)
        
        let session = DebuggerSession(virtualMachine: vm)
        session.activate()   // already paused: refreshes directly
        
        XCTAssertEqual(session.cpuState?.pc, 0x8003)
        XCTAssertTrue(session.followsPC)
        XCTAssertEqual(session.disassemblyRows.first?.address, 0x8003)
        XCTAssertEqual(session.disassemblyRows.first?.isCurrentPC, true)
        
        // manual navigation
        session.goToAddress(0x8000)
        XCTAssertFalse(session.followsPC)
        XCTAssertEqual(session.disassemblyRows.first?.address, 0x8000)
        XCTAssertEqual(session.disassemblyRows.first?.asm, "ld bc,$1234")
        // in manual mode the PC row is highlighted when it falls in the window
        XCTAssertTrue(session.disassemblyRows.contains { $0.address == 0x8003 && $0.isCurrentPC })
        
        // back to follow-PC mode
        session.followPC()
        XCTAssertTrue(session.followsPC)
        XCTAssertEqual(session.disassemblyRows.first?.address, 0x8003)
        XCTAssertEqual(session.disassemblyRows.first?.isCurrentPC, true)
        
        // the VM is left paused at the end
    }
    
    func testDebuggerSessionParseAddress() {
        XCTAssertEqual(DebuggerSession.parseAddress("$1234"), 0x1234)
        XCTAssertEqual(DebuggerSession.parseAddress("0x1234"), 0x1234)
        XCTAssertEqual(DebuggerSession.parseAddress("0X1ABc"), 0x1ABC)
        XCTAssertEqual(DebuggerSession.parseAddress("1234"), 0x1234)
        XCTAssertEqual(DebuggerSession.parseAddress("  $00FF  "), 0x00FF)
        XCTAssertEqual(DebuggerSession.parseAddress("0"), 0x0000)
        XCTAssertEqual(DebuggerSession.parseAddress("ffff"), 0xFFFF)
        
        XCTAssertNil(DebuggerSession.parseAddress(""))
        XCTAssertNil(DebuggerSession.parseAddress("   "))
        XCTAssertNil(DebuggerSession.parseAddress("$"))
        XCTAssertNil(DebuggerSession.parseAddress("0x"))
        XCTAssertNil(DebuggerSession.parseAddress("12345"))
        XCTAssertNil(DebuggerSession.parseAddress("ghij"))
        XCTAssertNil(DebuggerSession.parseAddress("12 34"))
        XCTAssertNil(DebuggerSession.parseAddress("$12345"))
    }
    
    func testDisassemblyFormatAddress() {
        XCTAssertEqual(DisassemblyView.formatAddress(0x0000), "$0000")
        XCTAssertEqual(DisassemblyView.formatAddress(0x000F), "$000F")
        XCTAssertEqual(DisassemblyView.formatAddress(0x00FF), "$00FF")
        XCTAssertEqual(DisassemblyView.formatAddress(0x1234), "$1234")
        XCTAssertEqual(DisassemblyView.formatAddress(0xABCD), "$ABCD")
        XCTAssertEqual(DisassemblyView.formatAddress(0xFFFF), "$FFFF")
    }
    
    func testMemoryViewHelpers() {
        // Byte formatting
        XCTAssertEqual(MemoryView.hex2(0x00), "00")
        XCTAssertEqual(MemoryView.hex2(0x0F), "0F")
        XCTAssertEqual(MemoryView.hex2(0xAB), "AB")
        XCTAssertEqual(MemoryView.hex2(0xFF), "FF")
        
        // Byte parsing
        XCTAssertEqual(MemoryView.parseByteValue("0"), 0x00)
        XCTAssertEqual(MemoryView.parseByteValue("f"), 0x0F)
        XCTAssertEqual(MemoryView.parseByteValue("AB"), 0xAB)
        XCTAssertEqual(MemoryView.parseByteValue(" ff "), 0xFF)
        XCTAssertNil(MemoryView.parseByteValue(""))
        XCTAssertNil(MemoryView.parseByteValue("123"))
        XCTAssertNil(MemoryView.parseByteValue("gh"))
        XCTAssertNil(MemoryView.parseByteValue("0x1F"))
        
        // Row geometry (16 bytes per row, 4096 rows)
        XCTAssertEqual(MemoryView.rowIndex(for: 0x0000), 0)
        XCTAssertEqual(MemoryView.rowIndex(for: 0x000F), 0)
        XCTAssertEqual(MemoryView.rowIndex(for: 0x0010), 1)
        XCTAssertEqual(MemoryView.rowIndex(for: 0xFFFF), 4095)
        XCTAssertEqual(MemoryView.rowBaseAddress(0), 0)
        XCTAssertEqual(MemoryView.rowBaseAddress(4095), 0xFFF0)
        
        // ASCII rendering: printable 0x20...0x7E, everything else '.'
        XCTAssertEqual(MemoryView.asciiString(for: [0x41, 0x42, 0x00, 0x7F, 0x20, 0x7E]), "AB.. ~")
        XCTAssertEqual(MemoryView.asciiString(for: []), "")
        
        // Change diff (highlight of bytes changed by the last refresh)
        XCTAssertEqual(MemoryView.changedIndices(previous: [1, 2, 3], current: [1, 2, 3]), [])
        XCTAssertEqual(MemoryView.changedIndices(previous: [1, 2, 3, 4], current: [1, 9, 3, 4]), [1])
        XCTAssertEqual(MemoryView.changedIndices(previous: [1], current: [1, 2, 3]), [])
        XCTAssertEqual(MemoryView.changedIndices(previous: [], current: []), [])
    }
    
    func testDebuggerSessionBreakpoints() {
        ula.toggleAudio()
        
        // infinite loop at 0x8000: jr $-2
        write(data: [0x18, 0xFE], atAddress: 0x8000, inBus: bus)
        cpu.org(0x8000)
        
        let session = DebuggerSession(virtualMachine: vm)
        
        vm.run()
        session.activate()
        XCTAssertTrue(waitFor({ session.isPaused }))
        XCTAssertEqual(session.cpuState?.pc, 0x8000)
        
        // toggle is reflected in the VM
        XCTAssertEqual(session.toggleBreakpoint(at: 0x8002), true)
        XCTAssertTrue(session.isBreakpoint(at: 0x8002))
        XCTAssertEqual(vm.breakpoints(), [0x8002])
        
        XCTAssertEqual(session.toggleBreakpoint(at: 0x8002), false)
        XCTAssertFalse(session.isBreakpoint(at: 0x8002))
        XCTAssertEqual(vm.breakpoints(), Set<UInt16>())
        
        // set / remove / clear
        session.setBreakpoint(at: 0x8000)
        session.setBreakpoint(at: 0x8004)
        XCTAssertEqual(session.breakpoints(), [0x8000, 0x8004])
        
        session.removeBreakpoint(at: 0x8000)
        XCTAssertEqual(session.breakpoints(), [0x8004])
        
        session.clearBreakpoints()
        XCTAssertEqual(session.breakpoints(), Set<UInt16>())
        
        // rows reflect the breakpoint (window at PC=0x8000, follow mode)
        session.setBreakpoint(at: 0x8000)
        XCTAssertEqual(session.disassemblyRows.first?.hasBreakpoint, true)
        
        // the VM is left paused at the end
    }
    
    func testDebuggerSessionMemory() {
        ula.toggleAudio()
        
        // keep the VM in harmless RAM code (not the ROM) after resuming
        cpu.org(0x8000)
        
        let session = DebuggerSession(virtualMachine: vm)
        
        vm.run()
        session.activate()
        XCTAssertTrue(waitFor({ session.isPaused }))
        
        // RAM write + read
        XCTAssertTrue(session.writeMemory(address: 0x8000, value: 0x42))
        XCTAssertEqual(session.readMemory(from: 0x8000, count: 1), [0x42])
        
        // ULA memory
        XCTAssertTrue(session.writeMemory(address: 0x4000, value: 0xA5))
        XCTAssertEqual(session.readMemory(from: 0x4000, count: 1), [0xA5])
        
        // ROM is not writable
        XCTAssertFalse(session.writeMemory(address: 0x0000, value: 0x00))
        XCTAssertFalse(session.writeMemory(address: 0x3FFF, value: 0x00))
        
        // readMemory is guarded while not paused
        session.resume()
        XCTAssertEqual(session.readMemory(from: 0x8000, count: 4), [UInt8]())
        
        // leave the VM paused at the end
        vm.requestPause()
        XCTAssertTrue(waitFor({ vm.isPaused }))
    }
    
    func testDebuggerSessionSetCpuState() {
        ula.toggleAudio()
        
        // infinite loop at 0x8000: jr $-2
        write(data: [0x18, 0xFE], atAddress: 0x8000, inBus: bus)
        cpu.org(0x8000)
        
        let session = DebuggerSession(virtualMachine: vm)
        
        vm.run()
        session.activate()
        XCTAssertTrue(waitFor({ session.isPaused }))
        
        guard var state = session.cpuState else {
            XCTFail("cpuState should be available while paused")
            return
        }
        
        state.af = 0xABCD
        state.bc = 0x1234
        state.de = 0x5678
        state.hl = 0x9ABC
        state.ix = 0xDEF0
        state.iy = 0x0F0F
        state.pc = 0x9000
        state.sp = 0xFFFE
        session.setCpuState(state)
        
        // visible registers updated
        guard let updated = session.cpuState else {
            XCTFail("cpuState should be available while paused")
            return
        }
        
        XCTAssertEqual(updated.af, 0xABCD)
        XCTAssertEqual(updated.bc, 0x1234)
        XCTAssertEqual(updated.de, 0x5678)
        XCTAssertEqual(updated.hl, 0x9ABC)
        XCTAssertEqual(updated.ix, 0xDEF0)
        XCTAssertEqual(updated.iy, 0x0F0F)
        XCTAssertEqual(updated.pc, 0x9000)
        XCTAssertEqual(updated.sp, 0xFFFE)
        
        // the disassembly window follows the new PC (0x9000 = NOP)
        XCTAssertEqual(session.disassemblyRows.first?.address, 0x9000)
        XCTAssertEqual(session.disassemblyRows.first?.asm, "nop")
        
        // the VM is left paused at the end
    }
    
    func testDebuggerSessionRunToAddress() {
        ula.toggleAudio()
        
        // 0x8000: ld bc,$1234 ; 0x8003: ld de,$5678 ; 0x8006: jr $-2 (loop)
        write(data: [0x01, 0x34, 0x12], atAddress: 0x8000, inBus: bus)
        write(data: [0x11, 0x78, 0x56], atAddress: 0x8003, inBus: bus)
        write(data: [0x18, 0xFE], atAddress: 0x8006, inBus: bus)
        cpu.org(0x8000)
        
        // deterministic initial pause at 0x8000 (before the first instruction)
        vm.requestPause()
        vm.run()
        XCTAssertTrue(waitFor({ vm.isPaused }))
        XCTAssertEqual(vm.debugCpuState().pc, 0x8000)
        
        let session = DebuggerSession(virtualMachine: vm)
        session.activate()   // already paused: refreshes directly
        XCTAssertEqual(session.cpuState?.pc, 0x8000)
        
        // persistent breakpoint at the loop address (must survive runToAddress)
        session.setBreakpoint(at: 0x8006)
        
        // runToAddress(0x8003): no persistent breakpoint there -> temporary one
        session.runToAddress(0x8003)
        XCTAssertTrue(waitFor({ session.isPaused && session.cpuState?.pc == 0x8003 }))
        
        // paused at the temporary breakpoint address; the temporary is removed
        XCTAssertEqual(session.pauseReason, .breakpoint(0x8003))
        XCTAssertFalse(session.isBreakpoint(at: 0x8003))
        XCTAssertEqual(vm.breakpoints(), [0x8006])    // the persistent one survives
        XCTAssertEqual(session.cpuState?.bc, 0x1234)  // ld bc executed
        
        // runToAddress(0x8006): persistent breakpoint there -> resume, no temporary
        session.runToAddress(0x8006)
        XCTAssertTrue(waitFor({ session.isPaused && session.cpuState?.pc == 0x8006 }))
        
        XCTAssertEqual(session.pauseReason, .breakpoint(0x8006))
        XCTAssertEqual(vm.breakpoints(), [0x8006])    // no temporary was added
        XCTAssertEqual(session.cpuState?.de, 0x5678)  // ld de executed
        
        // the VM is left paused at the end
    }
    
    // MARK: Debugger pure-helper tests
    
    func testDebuggerHelperParseRegisterValue() {
        XCTAssertEqual(DebuggerViewController.parseRegisterValue("$1234", maxDigits: 4), 0x1234)
        XCTAssertEqual(DebuggerViewController.parseRegisterValue("1234", maxDigits: 4), 0x1234)
        XCTAssertEqual(DebuggerViewController.parseRegisterValue("ab", maxDigits: 2), 0xAB)
        XCTAssertEqual(DebuggerViewController.parseRegisterValue("AB", maxDigits: 2), 0xAB)
        XCTAssertEqual(DebuggerViewController.parseRegisterValue("  fF  ", maxDigits: 2), 0xFF)
        XCTAssertEqual(DebuggerViewController.parseRegisterValue("0", maxDigits: 4), 0x0000)
        
        XCTAssertNil(DebuggerViewController.parseRegisterValue("", maxDigits: 4))
        XCTAssertNil(DebuggerViewController.parseRegisterValue("$", maxDigits: 4))
        XCTAssertNil(DebuggerViewController.parseRegisterValue("12345", maxDigits: 4))
        XCTAssertNil(DebuggerViewController.parseRegisterValue("FFF", maxDigits: 2))
        XCTAssertNil(DebuggerViewController.parseRegisterValue("gh", maxDigits: 2))
        XCTAssertNil(DebuggerViewController.parseRegisterValue("0x12", maxDigits: 4))
    }
    
    func testDebuggerHelperFlagBits() {
        // F = 0xCB = 0b11001011 -> S Z 5 H 3 P/V N C = 1 1 0 0 1 0 1 1
        XCTAssertEqual(DebuggerViewController.flagBits(0xCB), [1, 1, 0, 0, 1, 0, 1, 1])
        XCTAssertEqual(DebuggerViewController.flagBits(0x00), [0, 0, 0, 0, 0, 0, 0, 0])
        XCTAssertEqual(DebuggerViewController.flagBits(0xFF), [1, 1, 1, 1, 1, 1, 1, 1])
        XCTAssertEqual(DebuggerViewController.flagBits(0x01), [0, 0, 0, 0, 0, 0, 0, 1])
        XCTAssertEqual(DebuggerViewController.flagBits(0x80), [1, 0, 0, 0, 0, 0, 0, 0])
    }
    
    func testDebuggerHelperDescribePauseReason() {
        XCTAssertEqual(DebuggerViewController.describePauseReason(.user), "Paused")
        XCTAssertEqual(DebuggerViewController.describePauseReason(.step), "Paused (step)")
        XCTAssertEqual(DebuggerViewController.describePauseReason(.breakpoint(0x1234)), "Paused (breakpoint $1234)")
        XCTAssertEqual(DebuggerViewController.describePauseReason(.breakpoint(0xABCD)), "Paused (breakpoint $ABCD)")
    }
    
    // MARK: Debug test helpers
    
    private func waitForDebugPause(_ recorder: DebugPauseRecorder, timeout: TimeInterval = 5.0) {
        let exp = expectation(description: "debug pause")
        recorder.pauseExpectation = exp
        wait(for: [exp], timeout: timeout)
    }
    
    private func waitFor(_ condition: () -> Bool, timeout: TimeInterval = 5.0) -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while !condition() {
            guard Date() < deadline else {
                return false
            }
            pumpMainQueue()
        }
        return true
    }
    
    // pumps the main run loop so main-queue callbacks (debug delegate
    // notifications) are delivered
    private func pumpMainQueue() {
        let exp = expectation(description: "pump")
        DispatchQueue.main.async {
            exp.fulfill()
        }
        wait(for: [exp], timeout: 1.0)
    }
}

// records debug pause notifications (delivered on the main queue)
private final class DebugPauseRecorder: VirtualMachineDebugDelegate {
    private(set) var lastReason: DebugPauseReason?
    private(set) var pauseCount = 0
    var pauseExpectation: XCTestExpectation?
    
    func virtualMachineDidPause(reason: DebugPauseReason) {
        lastReason = reason
        pauseCount += 1
        pauseExpectation?.fulfill()
    }
}
