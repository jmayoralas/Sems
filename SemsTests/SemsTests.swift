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
}
