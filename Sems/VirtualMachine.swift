//
//  VirtualMachine.swift
//  z80
//
//  Created by Jose Luis Fernandez-Mayoralas on 31/12/15.
//  Copyright © 2015 lomocorp. All rights reserved.
//

import Foundation
import JMZeta80

struct SpecialKeys: OptionSet {
    public let rawValue: Int
    
    public init(rawValue: Int) { self.rawValue = rawValue }
    
    public static let capsShift = SpecialKeys(rawValue: 1)
    public static let symbolShift = SpecialKeys(rawValue: 1 << 1)
}

struct TapeBlockDirectoryEntry {
    public let type: String
    public let identifier: String
}

enum UlaKeyOperation {
    case down
    case up
}

private struct UlaUpdateData {
    var address: UInt8?
    var value: UInt8
}

@objc protocol VirtualMachineStatus {
    @objc optional func Z80VMScreenRefresh()
    @objc optional func Z80VMEmulationHalted()
}

// Reason of a debug pause, delivered to the VirtualMachineDebugDelegate.
public enum DebugPauseReason: Equatable {
    // The emulation was paused on user request (requestPause()).
    case user
    // The emulation was paused after a single debugger step
    // (stepOneInstruction()), which executed exactly one instruction.
    case step
    // The program counter reached a breakpoint address. The instruction at
    // that address has not been executed yet.
    case breakpoint(UInt16)
}

// Notifies debug pauses. The callback is delivered on the main queue. The
// existing VirtualMachineStatus delegate (screen refresh / halt) is not
// affected.
public protocol VirtualMachineDebugDelegate: AnyObject {
    func virtualMachineDidPause(reason: DebugPauseReason)
}

class VirtualMachine: CpuNotifyInternalOperation
{
    // MARK: Properties
    public var delegate: VirtualMachineStatus?
    
    private let cpu: Cpu
    private let ula: Ula
    private let clock: Clock
    private let bus: Bus16
    private let screen: VmScreen
    private let pendingZoomLock = NSLock()
    @exclusivity(unchecked) private var pendingZoomFactor: Int?
    
    private let rom = Rom(base_address: 0x0000, block_size: 0x4000)
    
    private struct KeyboardRow {
        let address: UInt8
        let keys: [Character]
    }
    
    private var keyboard = [
        KeyboardRow(address: 0xFE, keys: ["-","z","x","c","v"]),
        KeyboardRow(address: 0xFD, keys: ["a","s","d","f","g"]),
        KeyboardRow(address: 0xFB, keys: ["q","w","e","r","t"]),
        KeyboardRow(address: 0xF7, keys: ["1","2","3","4","5"]),
        KeyboardRow(address: 0xEF, keys: ["0","9","8","7","6"]),
        KeyboardRow(address: 0xDF, keys: ["p","o","i","u","y"]),
        KeyboardRow(address: 0xBF, keys: ["*","l","k","j","h"]),
        KeyboardRow(address: 0x7F, keys: [" ","-","m","n","b"]),
    ]
    
    private let capsShiftUlaUpdateData = UlaUpdateData(address: 0xFE, value: 0b11111110)
    private let symbolShiftUlaUpdateData = UlaUpdateData(address: 0x7F, value: 0b11111101)
    private var previousSpecialKeys = SpecialKeys()
    
    private let tape: Tape
    private var instantLoad: Bool = false
    
    // MARK: Debug control state
    
    public weak var debugDelegate: VirtualMachineDebugDelegate?
    
    // protects all the debug control state below
    private let debugCondition = NSCondition()
    // cheap fast-path flag for the run loop: when false, the debug gate is
    // skipped entirely (no lock, no condition per instruction). Written only
    // under debugCondition, read plainly by the emulation thread; a stale
    // read delays a pause/breakpoint check by at most one instruction.
    @exclusivity(unchecked) private var debugActive = false
    @exclusivity(unchecked) private var debugPaused = false
    @exclusivity(unchecked) private var pauseRequested = false
    // set by stepOneInstruction(): wakes the gate to execute exactly one
    // instruction; the gate converts it into pendingStepPause
    @exclusivity(unchecked) private var stepWakeRequested = false
    // set by the gate when consuming a step wake: the next gate call pauses
    // again with the .step reason
    @exclusivity(unchecked) private var pendingStepPause = false
    // breakpoint address allowed to execute once after a .breakpoint pause
    // (so resume() runs the instruction at the breakpoint PC)
    @exclusivity(unchecked) private var skipBreakpointAt: UInt16?
    @exclusivity(unchecked) private var breakpointAddresses = Set<UInt16>()
    
    // MARK: Constructor
    public init(bus: Bus16, cpu: Cpu, ula: Ula, clock: Clock, screen: VmScreen) {
        self.clock = clock
        self.bus = bus
        self.cpu = cpu
        self.ula = ula
        self.screen = screen
        
        tape = Tape(ula: ula)
        
        // connect the 16k ROM
        bus.addBusComponent(rom)
        
        // connect the ULA and his 16k of memory (this is a Spectrum 16k)
        bus.addBusComponent(ula.memory)
        bus.addIOBusComponent(ula.io)
        
        // add the upper 32k to emulate a 48k Spectrum
        let ram = Ram(base_address: 0x8000, block_size: 0x8000)
        bus.addBusComponent(ram)

        cpu.reset()
        
        cpu.operationDelegate = self
    }
    
    // MARK: Methods
    public func reset() {
        tape.close()
        cpu.reset()
    }
    
    public func run() {
        let queue = DispatchQueue.global()
        
        queue.async {
            repeat {
                self.debugGate()
                self.step()
            } while true
        }
    }
    
    public func step() {
        applyPendingZoomIfNeeded()
        cpu.executeNextOpcode()
        tape.step()
        let screen_updated = ula.step()
        cpu.int_req = ula.int_req
        
        if screen_updated {
            delegate?.Z80VMScreenRefresh?()
        }
    }
    
    // MARK: Debug control
    
    // True while the emulation is paused by the debug gate.
    public var isPaused: Bool {
        debugCondition.lock()
        defer { debugCondition.unlock() }
        return debugPaused
    }
    
    // Asynchronous pause request: the emulation pauses at the next
    // instruction boundary and notifies the debug delegate with the .user
    // reason. No-op while already paused (notifications are not duplicated).
    public func requestPause() {
        debugCondition.lock()
        
        guard !debugPaused else {
            debugCondition.unlock()
            return
        }
        
        pauseRequested = true
        debugActive = true
        debugCondition.unlock()
    }
    
    // Resumes the emulation after a pause; it runs until the next pause
    // request or breakpoint. No-op while running.
    public func resume() {
        debugCondition.lock()
        
        guard debugPaused else {
            debugCondition.unlock()
            return
        }
        
        debugPaused = false
        refreshDebugActive()
        debugCondition.broadcast()
        debugCondition.unlock()
    }
    
    // Executes exactly one instruction; only valid while paused. The
    // emulation pauses again with the .step reason after the instruction.
    // No-op while running.
    public func stepOneInstruction() {
        debugCondition.lock()
        
        guard debugPaused else {
            debugCondition.unlock()
            return
        }
        
        // the stepped instruction executes even if it sits at a breakpoint,
        // so any pending breakpoint skip is consumed here
        skipBreakpointAt = nil
        stepWakeRequested = true
        debugPaused = false
        debugCondition.broadcast()
        debugCondition.unlock()
    }
    
    public func setBreakpoint(at address: UInt16) {
        debugCondition.lock()
        breakpointAddresses.insert(address)
        debugActive = true
        debugCondition.unlock()
    }
    
    public func removeBreakpoint(at address: UInt16) {
        debugCondition.lock()
        breakpointAddresses.remove(address)
        
        if skipBreakpointAt == address {
            skipBreakpointAt = nil
        }
        
        refreshDebugActive()
        debugCondition.unlock()
    }
    
    // Toggles the breakpoint at `address`; returns true if the breakpoint is
    // set after the toggle.
    public func toggleBreakpoint(at address: UInt16) -> Bool {
        debugCondition.lock()
        
        if breakpointAddresses.contains(address) {
            breakpointAddresses.remove(address)
            
            if skipBreakpointAt == address {
                skipBreakpointAt = nil
            }
            
            refreshDebugActive()
            debugCondition.unlock()
            return false
        } else {
            breakpointAddresses.insert(address)
            debugActive = true
            debugCondition.unlock()
            return true
        }
    }
    
    public func clearBreakpoints() {
        debugCondition.lock()
        breakpointAddresses.removeAll()
        skipBreakpointAt = nil
        refreshDebugActive()
        debugCondition.unlock()
    }
    
    public func breakpoints() -> Set<UInt16> {
        debugCondition.lock()
        defer { debugCondition.unlock() }
        return breakpointAddresses
    }
    
    // Debug gate for the run loop: called before each instruction. With the
    // debugger inactive it is a single flag check (no lock, no condition).
    // Otherwise it pauses the emulation thread (blocked on the condition, no
    // spinning) until resumed or stepped, honouring pause requests and
    // breakpoints at instruction boundaries.
    private func debugGate() {
        guard debugActive else {
            return
        }
        
        debugCondition.lock()
        
        while true {
            // a step wake has priority: execute exactly this instruction;
            // the next gate call pauses again with .step
            if stepWakeRequested {
                stepWakeRequested = false
                pendingStepPause = true
                debugCondition.unlock()
                return
            }
            
            // wait while paused (resume/step wakes us)
            while debugPaused {
                debugCondition.wait()
            }
            
            // after a debugger step, pause again with .step
            if pendingStepPause {
                pendingStepPause = false
                pauseAndWait(reason: .step)
                continue
            }
            
            // honour an asynchronous pause request
            if pauseRequested {
                pauseRequested = false
                pauseAndWait(reason: .user)
                continue
            }
            
            let pc = cpu.getInternalRegisters().pc
            
            // resume after a .breakpoint pause: the instruction at the
            // breakpoint address executes once
            if let skipAddress = skipBreakpointAt, pc == skipAddress {
                skipBreakpointAt = nil
                debugCondition.unlock()
                return
            }
            
            // breakpoint at the current PC: pause before executing it
            if breakpointAddresses.contains(pc) {
                skipBreakpointAt = pc
                pauseAndWait(reason: .breakpoint(pc))
                continue
            }
            
            // no pause: execute this instruction
            debugCondition.unlock()
            return
        }
    }
    
    // Pauses the emulation, notifies the delegate and blocks until resumed or
    // stepped. Must be called with debugCondition held: the helper releases
    // the lock around the notification (delivered on the main queue) and
    // re-acquires it before waiting.
    private func pauseAndWait(reason: DebugPauseReason) {
        debugPaused = true
        let delegate = debugDelegate
        debugCondition.unlock()
        notifyDidPause(reason: reason, delegate: delegate)
        debugCondition.lock()
        while debugPaused {
            debugCondition.wait()
        }
    }
    
    // Recomputes the run-loop fast-path flag; must be called with
    // debugCondition held.
    private func refreshDebugActive() {
        debugActive = !breakpointAddresses.isEmpty || pauseRequested || debugPaused
    }
    
    // Delivers a pause notification on the main queue (called without the
    // debug lock held).
    private func notifyDidPause(reason: DebugPauseReason, delegate: VirtualMachineDebugDelegate?) {
        DispatchQueue.main.async {
            delegate?.virtualMachineDidPause(reason: reason)
        }
    }

    public func setZoomFactor(_ zoomFactor: Int) {
        pendingZoomLock.withLock {
            pendingZoomFactor = zoomFactor
        }
    }

    private func applyPendingZoomIfNeeded() {
        // Only poll at the start of a frame; applying the zoom resizes the
        // screen buffer, which must happen on the emulation thread.
        guard clock.frameTCycles < LAST_ULA_INTERRUPT_TSTATE else {
            return
        }

        let zoomFactor = pendingZoomLock.withLock { () -> Int? in
            let factor = pendingZoomFactor
            pendingZoomFactor = nil
            return factor
        }

        if let zoomFactor = zoomFactor {
            screen.setZoomFactor(zoomFactor: zoomFactor)
        }
    }
    
    public func getInstructionsCount() -> Int {
        return 0
    }
    
    public func loadRamAtAddress(_ address: Int, data: [UInt8]) {
        for i in 0..<data.count {
            bus.write(UInt16(address + i), value: data[i])
        }
    }
    
    public func loadRomAtAddress(_ address: Int, data: [UInt8]) throws {
        try rom.loadData(data, atAddress: address)
    }
    
    public func getTCycle() -> Int {
        return clock.getCycles()
    }
    
    public func getDataBus() -> Bus16 {
        return bus
    }
    
    public func setPc(_ pc: UInt16) {
        cpu.org(pc)
    }
    
    public func clearMemory() {
        for address in 0x4000...0xFFFF {
            if (0x5800 <= address) && (address < 0x5B00) {
                bus.write(UInt16(address), value: 0x38)
            } else {
                bus.write(UInt16(address), value: 0x00)
            }
            
        }
        
        delegate?.Z80VMScreenRefresh?()
    }
    
    
    public func isRunning() -> Bool {
        return true
    }
    
    public func dumpMemoryFromAddress(_ fromAddress: Int, toAddress: Int) -> [UInt8] {
        return bus.dumpFromAddress(fromAddress, count: toAddress - fromAddress + 1)
    }
    
    // MARK: Debug memory access
    
    // Debug memory access. Only valid while the emulation is paused: they
    // read and write memory without any effect on the clock (no contention)
    // nor on the ULA/audio delegates, so inspecting memory never alters
    // timing.
    public func debugReadMemory(_ address: UInt16) -> UInt8 {
        return bus.debugRead(address)
    }
    
    public func debugWriteMemory(_ address: UInt16, value: UInt8) {
        bus.debugWrite(address, value: value)
    }
    
    public func debugReadMemoryBlock(from address: UInt16, count: Int) -> [UInt8] {
        return bus.debugReadBlock(from: address, count: count)
    }
    
    // MARK: Debug CPU access
    
    // CPU state access. Reading or writing the CPU state is only valid while
    // the emulation is paused.
    public func debugCpuState() -> CpuDebugState {
        return cpu.getDebugState()
    }
    
    public func debugSetCpuState(_ state: CpuDebugState) {
        cpu.setDebugState(state)
    }
    
    // Frame T-cycle count of the emulation clock (e.g. for a status bar).
    // Same contract as getTCycle(): reading it is safe at any time, but the
    // value is only meaningful while the emulation is paused.
    public func debugFrameTCycles() -> Int {
        return clock.frameTCycles
    }
    
    public func toggleWarp() {
        self.ula.toggleAudio()
    }
    
    public func openTape(path: String) throws {
        try tape.open(path: path)
    }
    
    public func getBlockDirectory() throws -> [TapeBlockDirectoryEntry] {
        let blocks = try self.tape.getBlockDirectory()
        
        var blockDirectory = [TapeBlockDirectoryEntry]()
        
        for block in blocks {
            blockDirectory.append(TapeBlockDirectoryEntry(type: block.description, identifier: " "))
        }
        
        return blockDirectory
    }
    
    public func setCurrentTapeBlock(index: Int) throws {
        try self.tape.setCurrentBlock(index: index)
    }
    
    public func startTape() throws {
        try self.tape.start()
    }
    
    public func stopTape() {
        self.tape.stop()
    }
    
    public func tapeIsPlaying() -> Bool {
        return self.tape.isPlaying
    }
    
    public func enableInstantLoad() {
        self.instantLoad = true
        
        guard self.tape.tapeAvailable else {
            return
        }
        
        if self.tapeIsPlaying() {
            self.tape.stop()
        }
        
        self.tape.rewind()
    }
    
    public func disableInstantLoad() {
        self.instantLoad = false
        
        guard self.tape.tapeAvailable else {
            return
        }
        
        self.tape.rewind()
    }
    
    public func instantLoadEnabled() -> Bool {
        return self.instantLoad
    }
    
    // MARK: Tape loader
    func tapeLoadStarted() {
        guard instantLoad && tape.tapeAvailable else {
            return
        }
        
        let buffer: [UInt8]?
        
        do {
            buffer = try tape.blockRequested()
        } catch {
            buffer = nil
        }
        
        cpu.tapeLoaderHook(buffer: buffer)
    }

    
    // MARK: Keyboard management
    public func keyDown(char: Character) {
        let (lchar, ulaUpdateData) = getEfectiveKeyData(char: char)
        
        if let data = ulaUpdateData {
            updateUla(operation: .up, data: capsShiftUlaUpdateData)
            updateUla(operation: .down, data: data)
        }
        
        updateUla(operation: .down, data: getKeyboardUlaUpdateData(char: lchar))
    }
    
    public func keyUp(char: Character) {
        let (lchar, ulaUpdateData) = getEfectiveKeyData(char: char)
        
        if let data = ulaUpdateData {
            updateUla(operation: .up, data: data)
        }
        
        updateUla(operation: .up, data: getKeyboardUlaUpdateData(char: lchar))
    }
    
    public func specialKeyUpdate(special_keys: SpecialKeys) {
        var op: UlaKeyOperation = special_keys.contains(SpecialKeys.capsShift) ? .down : .up
        if (!previousSpecialKeys.contains(SpecialKeys.capsShift) && op == .down) || (previousSpecialKeys.contains(SpecialKeys.capsShift) && op == .up) {
            updateUla(operation: op, data: capsShiftUlaUpdateData)
        }
        
        op = special_keys.contains(SpecialKeys.symbolShift) ? .down : .up
        if (!previousSpecialKeys.contains(SpecialKeys.symbolShift) && op == .down) || (previousSpecialKeys.contains(SpecialKeys.symbolShift) && op == .up) {
            updateUla(operation: op, data: symbolShiftUlaUpdateData)
        }
        
        previousSpecialKeys = special_keys
    }
    
    private func getEfectiveKeyData(char: Character) -> (Character, UlaUpdateData?) {
        // treat special combination for backspace
        var lchar: Character = char
        var ulaUpdateData: UlaUpdateData? = nil
        
        switch char {
        case "@":
            lchar = "0"
            ulaUpdateData = capsShiftUlaUpdateData
        case ",":
            lchar = "n"
            ulaUpdateData = symbolShiftUlaUpdateData
        case ";":
            lchar = "o"
            ulaUpdateData = symbolShiftUlaUpdateData
        case ":":
            lchar = "z"
            ulaUpdateData = symbolShiftUlaUpdateData
        case ".":
            lchar = "m"
            ulaUpdateData = symbolShiftUlaUpdateData
        case "-":
            lchar = "j"
            ulaUpdateData = symbolShiftUlaUpdateData
        case "+":
            lchar = "k"
            ulaUpdateData = symbolShiftUlaUpdateData
        case "<":
            lchar = "r"
            ulaUpdateData = symbolShiftUlaUpdateData
        case ">":
            lchar = "t"
            ulaUpdateData = symbolShiftUlaUpdateData
        default:
            break
        }
        
        return (lchar, ulaUpdateData)
    }
    
    private func updateUla(operation: UlaKeyOperation, data: UlaUpdateData) {
        if let address = data.address {
            switch operation {
            case .down:
                ula.keyDown(address: address, value: data.value)
            case .up:
                ula.keyUp(address: address, value: data.value)
            }
        }
    }
    
    private func getKeyboardUlaUpdateData(char: Character) -> UlaUpdateData  {
        var result = UlaUpdateData(address: nil, value: 0xFF)
        
        for row in keyboard {
            if row.keys.contains(char) {
                result.address = row.address
                result.value = getValue(char: char, keys: row.keys)
                break
            }
        }
        
        return result
    }
    
    private func getValue(char: Character, keys: [Character]) -> UInt8 {
        var value: UInt8 = 0xFF
        
        for (index,lchar) in keys.enumerated() {
            if lchar == char {
                value.resetBit(index)
            }
        }
        
        return value
    }
}
