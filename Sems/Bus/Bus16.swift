//
//  Bus.swift
//  Z80VirtualMachineKit
//
//  Created by Jose Luis Fernandez-Mayoralas on 1/5/16.
//  Copyright © 2016 lomocorp. All rights reserved.
//

import Foundation
import JMZeta80

final class Bus16 : BusBase, AccessibleBus {
    @exclusivity(unchecked) private var paged_components : [BusComponentBase]
    @exclusivity(unchecked) private var io_components : [BusComponentBase]
    @exclusivity(unchecked) private var romComponent: Rom?
    @exclusivity(unchecked) private var ulaMemoryComponent: ULAMemory?
    @exclusivity(unchecked) private var ramComponent: Ram?
    private var clock: Clock
    
    init(clock: Clock, screen: VmScreen) {
        self.clock = clock
        
        let dummy_component = BusComponent(base_address: 0x0000, block_size: 0x0000)
        let io_dummy_component = VoidBusComponent(
            base_address: 0x0000,
            block_size: 0x0000,
            clock: clock,
            screen: screen
        )
        
        paged_components = Array(repeating: dummy_component, count: 64)
        io_components = Array(repeating: io_dummy_component, count: 0x100)
            
        super.init(base_address: 0x0000, block_size: 0x10000)
    }
    
    override func addBusComponent(_ bus_component: BusComponentBase) {
        super.addBusComponent(bus_component)

        if let rom = bus_component as? Rom {
            romComponent = rom
        } else if let ulaMemory = bus_component as? ULAMemory {
            ulaMemoryComponent = ulaMemory
        } else if let ram = bus_component as? Ram {
            ramComponent = ram
        }

        for component in self.bus_components {
            let start = Int(component.getBaseAddress() / 1024)
            let end = start + component.getBlockSize() / 1024 - 1
            
            for i in start...end {
                paged_components[i] = component
            }
        }
    }
    
    func addIOBusComponent(_ bus_component: BusComponentBase) {
        // only asign non ula bus components to odd ports
        if bus_component.getBaseAddress() & 0x01 == 1 {
            io_components[Int(bus_component.getBaseAddress())] = bus_component
        } else {
            if bus_component is ULAIo {
                // even ports belongs to ULA
                for i in 0..<0x100 {
                    if (i & 0x01) == 0 {
                        io_components[i] = bus_component
                    }
                }
            }
        }
    }
    
    // Single memory-map implementation shared by the emulation and debug
    // paths. `applyContention` selects the behaviour: the emulation paths
    // (read/write) charge the ULA contention; the debug paths (debugRead/
    // debugWrite) must not touch the clock nor any delegate.
    private func readMemory(_ address: UInt16, applyContention: Bool) -> UInt8 {
        if address < 0x4000, let rom = romComponent {
            return rom.buffer[Int(address) - Int(rom.base_address)]
        }

        if address >= 0x4000, address < 0x8000, let ulaMemory = ulaMemoryComponent {
            if applyContention {
                clock.applyContention()
            }
            return ulaMemory.buffer[Int(address) - Int(ulaMemory.base_address)]
        }

        if let ram = ramComponent, address >= ram.base_address {
            let offset = Int(address) - Int(ram.base_address)
            if offset < ram.buffer.count {
                return ram.buffer[offset]
            }
        }

        let index_component = Int(address) >> 10
        return paged_components[index_component].read(address)
    }

    private func writeMemory(_ address: UInt16, value: UInt8, applyContention: Bool) {
        if address < 0x4000, romComponent != nil {
            return
        }

        if address >= 0x4000, address < 0x8000, let ulaMemory = ulaMemoryComponent {
            ulaMemory.buffer[Int(address) - Int(ulaMemory.base_address)] = value
            if applyContention {
                clock.applyContention()
            }
            return
        }

        if let ram = ramComponent, address >= ram.base_address {
            let offset = Int(address) - Int(ram.base_address)
            if offset < ram.buffer.count {
                ram.buffer[offset] = value
                return
            }
        }

        let index_component = Int(address) >> 10
        paged_components[index_component].write(address, value: value)
    }

    override func write(_ address: UInt16, value: UInt8) {
        writeMemory(address, value: value, applyContention: true)
    }

    override func read(_ address: UInt16) -> UInt8 {
        return readMemory(address, applyContention: true)
    }

    // MARK: Debug memory access

    // Debug memory access replicating the read/write memory map, but without
    // touching the clock (no contention) nor going through the ULA/audio
    // delegates. Only safe to use while the emulation is paused.
    func debugRead(_ address: UInt16) -> UInt8 {
        return readMemory(address, applyContention: false)
    }

    func debugWrite(_ address: UInt16, value: UInt8) {
        writeMemory(address, value: value, applyContention: false)
    }
    
    // Reads `count` consecutive bytes starting at `address`, wrapping around
    // the 16 bit address space (the whole 64 KB space can be read).
    func debugReadBlock(from address: UInt16, count: Int) -> [UInt8] {
        guard count > 0 else {
            return []
        }
        
        var result = [UInt8]()
        result.reserveCapacity(min(count, 0x10000))
        
        var currentAddress = address
        for _ in 0..<count {
            result.append(debugRead(currentAddress))
            currentAddress &+= 1
        }
        
        return result
    }
    
    func ioRead(_ address: UInt16) -> UInt8 {
        clock.applyIOContention(address: address)
        
        // port addressed by low byte of address
        return io_components[Int(address & 0x00FF)].read(address)
    }
    
    func ioWrite(_ address: UInt16, value: UInt8) {
        clock.applyIOContention(address: address)
        
        // port addressed by low byte of address
        io_components[Int(address & 0x00FF)].write(address, value: value)
    }
    
    override func dumpFromAddress(_ fromAddress: Int, count: Int) -> [UInt8] {
        var index_component = (fromAddress & 0xFFFF) / 1024
        var address = fromAddress
        var result = [UInt8]()
        
        while result.count < count {
            result = result + paged_components[index_component].dumpFromAddress(address, count: count - result.count)
            index_component += 1
            address += result.count
        }
        
        return result
    }
}


