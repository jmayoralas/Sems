//
//  DebuggerSession.swift
//  Sems
//
//  Debugger session model (no UI): encapsulates the virtual machine
//  lifecycle, the published state and the operations consumed by the
//  debugger interface. All mutations and callbacks happen on the main
//  thread (the VM delivers virtualMachineDidPause on the main queue).
//

import Foundation
import JMZeta80

// A row of the disassembly window shown by the debugger UI.
struct DisassemblyRow {
    let address: UInt16
    let bytes: String
    let asm: String
    let isCurrentPC: Bool
    let hasBreakpoint: Bool
}

// Debugger session model. Holds a weak reference to the virtual machine
// (the VM keeps the debug delegate weakly, so there is no retain cycle)
// and implements VirtualMachineDebugDelegate to refresh the published
// state whenever the VM pauses.
final class DebuggerSession: VirtualMachineDebugDelegate {
    // MARK: Properties
    
    weak var virtualMachine: VirtualMachine?
    
    // Invoked on the main thread whenever the published state changes.
    var onChange: (() -> Void)?
    
    // MARK: Published state (read by the UI)
    
    private(set) var isPaused = false
    private(set) var pauseReason: DebugPauseReason?
    private(set) var cpuState: CpuDebugState?
    private(set) var frameTCycles = 0
    private(set) var tCycle = 0
    
    // When true, the disassembly window starts at the current PC and is
    // refreshed on every pause/step/reset/edit.
    private(set) var followsPC = true
    private(set) var disassemblyRows = [DisassemblyRow]()
    
    // Registers/flags whose value changed during the last .step pause (UI
    // register names plus the status labels; flag names are the F bit
    // labels). Empty for any other pause and after resume/reset/edit; the
    // next step recomputes them from scratch. The UI paints them red.
    private(set) var changedRegisters = Set<String>()
    private(set) var changedFlags = Set<String>()
    
    // MARK: Private state
    
    private let disassemblyWindowCount: Int
    // anchor of the disassembly window in manual (non follow-PC) navigation
    private var manualAddress: UInt16 = 0x0000
    // one-shot breakpoint created by runToAddress(_:)
    private var temporaryBreakpointAddress: UInt16?
    
    init(virtualMachine: VirtualMachine, disassemblyWindowCount: Int = 64) {
        self.virtualMachine = virtualMachine
        self.disassemblyWindowCount = disassemblyWindowCount
    }
    
    // MARK: Lifecycle
    
    // Registers as the VM debug delegate and pauses the VM (unless it is
    // already paused), then publishes the initial state. Expects the VM to
    // be running (run()) or already paused: the pause request only takes
    // effect at an instruction boundary of the run loop.
    func activate() {
        // A fresh activation is not a step: start with empty change sets
        clearStepChangeTracking()
        
        guard let vm = virtualMachine else {
            return
        }
        
        vm.debugDelegate = self
        
        if vm.isPaused {
            // already paused before registering: no delegate notification
            // will arrive, so refresh the published state directly (the
            // pause reason is unknown)
            isPaused = true
            pauseReason = nil
            refreshSnapshot()
            refreshDisassembly()
        } else {
            // the delegate callback refreshes the state when the VM pauses
            vm.requestPause()
        }
        
        notifyChange()
    }
    
    // Unregisters the delegate (if the slot is still ours), clears all
    // breakpoints and resumes the VM. Safe to call when the window closes:
    // no callbacks are left hanging.
    func deactivate() {
        guard let vm = virtualMachine else {
            return
        }
        
        if vm.debugDelegate === self {
            vm.debugDelegate = nil
        }
        
        vm.clearBreakpoints()
        temporaryBreakpointAddress = nil
        
        if vm.isPaused {
            vm.resume()
        }
        
        isPaused = false
        pauseReason = nil
        clearStepChangeTracking()
        
        notifyChange()
    }
    
    // MARK: VM debug delegate
    
    func virtualMachineDidPause(reason: DebugPauseReason) {
        assert(Thread.isMainThread)
        
        // a temporary breakpoint reached: remove it (one-shot) and keep the
        // pause; persistent breakpoints are never touched here
        if case .breakpoint(let address) = reason, address == temporaryBreakpointAddress {
            virtualMachine?.removeBreakpoint(at: address)
            temporaryBreakpointAddress = nil
        }
        
        // The changed-state tracking compares the snapshot from before the
        // refresh with the new one; only a .step pause fills it.
        let previousState = cpuState
        
        pauseReason = reason
        isPaused = true
        refreshSnapshot()
        refreshDisassembly()
        
        var isStep = false
        if case .step = reason {
            isStep = true
        }
        updateChangedState(previous: previousState, current: cpuState, isStep: isStep)
        
        notifyChange()
    }
    
    // MARK: Execution control
    
    // Requests a pause; the delegate callback publishes the paused state.
    func pause() {
        virtualMachine?.requestPause()
    }
    
    // Resumes the VM and clears the paused state. No-op while not paused.
    func resume() {
        guard let vm = virtualMachine else {
            return
        }
        guard isPaused else {
            return
        }
        
        vm.resume()
        isPaused = false
        pauseReason = nil
        clearStepChangeTracking()
        
        notifyChange()
    }
    
    // Executes exactly one instruction (only valid while paused). The
    // delegate receives the .step pause and refreshes the state. No-op
    // while not paused.
    func step() {
        guard isPaused else {
            return
        }
        
        virtualMachine?.stepOneInstruction()
    }
    
    // Resets the VM (only valid while paused); refreshes the state. No-op
    // while not paused.
    func reset() {
        guard let vm = virtualMachine else {
            return
        }
        guard isPaused else {
            return
        }
        
        vm.reset()
        refreshSnapshot()
        refreshDisassembly()
        
        clearStepChangeTracking()
        
        notifyChange()
    }
    
    // "Run to cursor/address" (only valid while paused): resumes the VM
    // until `address` is reached. If a persistent breakpoint is already set
    // at `address`, the VM is resumed without a temporary breakpoint;
    // otherwise a one-shot temporary breakpoint is set (removed when
    // reached, without touching the user's persistent breakpoints).
    func runToAddress(_ address: UInt16) {
        guard let vm = virtualMachine else {
            return
        }
        guard isPaused else {
            return
        }
        
        if !vm.breakpoints().contains(address) {
            vm.setBreakpoint(at: address)
            temporaryBreakpointAddress = address
        }
        
        vm.resume()
        isPaused = false
        pauseReason = nil
        clearStepChangeTracking()
        
        notifyChange()
    }
    
    // MARK: CPU state
    
    // Writes the CPU state (only valid while paused) and refreshes the
    // snapshot and the disassembly window. No-op while not paused.
    func setCpuState(_ state: CpuDebugState) {
        guard let vm = virtualMachine else {
            return
        }
        guard isPaused else {
            return
        }
        
        vm.debugSetCpuState(state)
        refreshSnapshot()
        refreshDisassembly()
        
        clearStepChangeTracking()
        
        notifyChange()
    }
    
    // MARK: Memory
    
    // Reads memory (only valid while paused); empty result otherwise.
    func readMemory(from address: UInt16, count: Int) -> [UInt8] {
        guard let vm = virtualMachine, isPaused else {
            return []
        }
        
        return vm.debugReadMemoryBlock(from: address, count: count)
    }
    
    // Writes one memory byte (only valid while paused). ROM (< 0x4000) is
    // not writable: returns false. Refreshes the disassembly window.
    @discardableResult
    func writeMemory(address: UInt16, value: UInt8) -> Bool {
        guard let vm = virtualMachine, isPaused else {
            return false
        }
        guard address >= 0x4000 else {
            return false
        }
        
        vm.debugWriteMemory(address, value: value)
        refreshDisassembly()
        
        clearStepChangeTracking()
        
        notifyChange()
        return true
    }
    
    // MARK: Breakpoints
    
    func isBreakpoint(at address: UInt16) -> Bool {
        return virtualMachine?.breakpoints().contains(address) ?? false
    }
    
    // Returns true if the breakpoint is set after the toggle.
    @discardableResult
    func toggleBreakpoint(at address: UInt16) -> Bool {
        guard let vm = virtualMachine else {
            return false
        }
        
        let result = vm.toggleBreakpoint(at: address)
        refreshBreakpointMarkers()
        notifyChange()
        return result
    }
    
    func setBreakpoint(at address: UInt16) {
        virtualMachine?.setBreakpoint(at: address)
        refreshBreakpointMarkers()
        notifyChange()
    }
    
    func removeBreakpoint(at address: UInt16) {
        virtualMachine?.removeBreakpoint(at: address)
        refreshBreakpointMarkers()
        notifyChange()
    }
    
    func clearBreakpoints() {
        virtualMachine?.clearBreakpoints()
        temporaryBreakpointAddress = nil
        refreshBreakpointMarkers()
        notifyChange()
    }
    
    func breakpoints() -> Set<UInt16> {
        return virtualMachine?.breakpoints() ?? []
    }
    
    // MARK: Navigation
    
    // Disassembles from `address`, disabling the follow-PC mode.
    func goToAddress(_ address: UInt16) {
        manualAddress = address
        followsPC = false
        refreshDisassembly()
        notifyChange()
    }
    
    // Re-enables the follow-PC mode: the window restarts at the current PC.
    func followPC() {
        followsPC = true
        refreshDisassembly()
        notifyChange()
    }
    
    // MARK: Address parsing
    
    // Parses a textual address: "$1234", "0x1234", "1234" (1-4 hex digits,
    // case-insensitive, surrounding whitespace allowed). Returns nil for
    // invalid input.
    static func parseAddress(_ text: String) -> UInt16? {
        return DebuggerSupport.parseHexValue(text, prefixes: ["$", "0x", "0X"], maxDigits: 4)
    }
    
    // MARK: Private helpers
    
    // Refreshes the CPU/clock snapshot. Only safe while the VM is paused.
    private func refreshSnapshot() {
        guard let vm = virtualMachine else {
            return
        }
        
        cpuState = vm.debugCpuState()
        frameTCycles = vm.debugFrameTCycles()
        tCycle = vm.getTCycle()
    }
    
    // Refreshes the disassembly window: in follow-PC mode it starts at the
    // current PC, otherwise at the manual anchor. Memory is read through
    // the side-effect free debug reader, so this is safe even while the VM
    // runs (the PC marker uses the last paused snapshot).
    private func refreshDisassembly() {
        guard let vm = virtualMachine else {
            return
        }
        
        let startAddress: UInt16
        if followsPC {
            startAddress = cpuState?.pc ?? 0x0000
        } else {
            startAddress = manualAddress
        }
        
        let disassembler = Disassembler(dataBus: vm.getDataBus())
        let instructions = disassembler.disassemble(from: startAddress, count: disassemblyWindowCount)
        let breakpointAddresses = vm.breakpoints()
        let pc = cpuState?.pc
        
        disassemblyRows = instructions.map { instruction in
            DisassemblyRow(
                address: instruction.address,
                bytes: instruction.dump(),
                asm: instruction.toString(),
                isCurrentPC: instruction.address == pc,
                hasBreakpoint: breakpointAddresses.contains(instruction.address)
            )
        }
    }
    
    // Refreshes the breakpoint markers of the rows (only while paused).
    private func refreshBreakpointMarkers() {
        guard isPaused else {
            return
        }
        
        refreshDisassembly()
    }
    
    // Clears the last-step change tracking (any non-step event or mutation).
    private func clearStepChangeTracking() {
        changedRegisters = []
        changedFlags = []
    }
    
    // Fills or clears the changed-state sets. Only a .step pause compares the
    // previous and current snapshots; every other pause clears them (callers
    // clear them too on resume/reset/edits), so the highlight always
    // reflects exactly the last step.
    private func updateChangedState(previous: CpuDebugState?, current: CpuDebugState?, isStep: Bool) {
        guard isStep, let previous = previous, let current = current else {
            clearStepChangeTracking()
            return
        }
        
        var registers = Set<String>()
        func markIfChanged<T: Equatable>(_ name: String, _ oldValue: T, _ newValue: T) {
            if oldValue != newValue {
                registers.insert(name)
            }
        }
        
        markIfChanged("AF", previous.af, current.af)
        markIfChanged("BC", previous.bc, current.bc)
        markIfChanged("DE", previous.de, current.de)
        markIfChanged("HL", previous.hl, current.hl)
        markIfChanged("AF'", previous.afAlt, current.afAlt)
        markIfChanged("BC'", previous.bcAlt, current.bcAlt)
        markIfChanged("DE'", previous.deAlt, current.deAlt)
        markIfChanged("HL'", previous.hlAlt, current.hlAlt)
        markIfChanged("IX", previous.ix, current.ix)
        markIfChanged("IY", previous.iy, current.iy)
        markIfChanged("SP", previous.sp, current.sp)
        markIfChanged("PC", previous.pc, current.pc)
        markIfChanged("I", previous.i, current.i)
        markIfChanged("R", previous.r, current.r)
        markIfChanged("IFF1", previous.iff1, current.iff1)
        markIfChanged("IFF2", previous.iff2, current.iff2)
        markIfChanged("IM", previous.interruptMode, current.interruptMode)
        markIfChanged("HALT", previous.halted, current.halted)
        markIfChanged("EI pending", previous.pendingExecution, current.pendingExecution)
        changedRegisters = registers
        
        // Flags: only when the F register changed (the low byte of AF), mark
        // the bits that actually flipped.
        var flags = Set<String>()
        let oldF = UInt8(truncatingIfNeeded: previous.af)
        let newF = UInt8(truncatingIfNeeded: current.af)
        if oldF != newF {
            for (index, name) in DebuggerSupport.flagNames.enumerated() {
                let shift = UInt8(7 - index)
                if (oldF >> shift) & 1 != (newF >> shift) & 1 {
                    flags.insert(name)
                }
            }
        }
        changedFlags = flags
    }
    
    private func notifyChange() {
        assert(Thread.isMainThread)
        onChange?()
    }
}