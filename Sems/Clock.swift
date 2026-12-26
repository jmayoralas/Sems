//
//  Clock.swift
//  Z80VirtualMachineKit
//
//  Created by Jose Luis Fernandez-Mayoralas on 8/10/16.
//  Copyright © 2016 lomocorp. All rights reserved.
//

import Foundation
import JMZeta80

final class Clock: SystemClock {
    @exclusivity(unchecked) var frameTCycles: Int = 0
    @exclusivity(unchecked) var cycles: Int = 0
    
    @exclusivity(unchecked) private var contentionDelayByTCycle = [UInt8]()

    init() {
        initContentionTable()
    }

    func add(tCycles: Int) {
        add(cycles: tCycles)
    }
    
    func add(cycles: Int) {
        self.cycles += cycles
        self.frameTCycles += cycles
    }
    
    func add(address: UInt16, cycles: Int) {
        if address & 0xC000 == 0x4000 {
            var total = 0
            for _ in 0..<cycles {
                total += getContentionDelay(tCycle: frameTCycles + total) + 1
            }
            add(cycles: total)
        } else {
            add(cycles: cycles)
        }
        
    }

    func getCycles() -> Int {
        return self.cycles
    }

    func reset() {
        cycles = 0
    }
    
    func applyContention() {
        add(cycles: getContentionDelay(tCycle: frameTCycles))
    }
    
    func applyIOContention(address: UInt16) {
        if 0x40 <= address.high && address.high <= 0x7F {
            if address & 1 == 1 {
                // C:1 C:1 C:1 C:1
                add(cycles: getContentionDelay(tCycle: frameTCycles) + 1)
                add(cycles: getContentionDelay(tCycle: frameTCycles) + 1)
                add(cycles: getContentionDelay(tCycle: frameTCycles) + 1)
                add(cycles: getContentionDelay(tCycle: frameTCycles) + 1)
            } else {
                // C:1 C:3
                add(cycles: getContentionDelay(tCycle: frameTCycles) + 1)
                add(cycles: getContentionDelay(tCycle: frameTCycles) + 3)
            }
        } else {
            if address & 1 == 0 {
                // N:1 C:3
                add(cycles: 1)
                add(cycles: getContentionDelay(tCycle: frameTCycles) + 3)
            } else {
                // no contention
                add(cycles: 4)
            }
        }
     }
    
    private func initContentionTable() {
        var pattern = [UInt8](repeating: 0, count: 128)
        var delay = 7
        
        for i in 0 ..< pattern.count {
            delay -= 1
            
            if delay >= 0 {
                pattern[i] = UInt8(delay)
            } else {
                delay = 7
            }
        }

        contentionDelayByTCycle = [UInt8](repeating: 0, count: LAST_CONTENDED_TSTATE)

        for tCycle in FIRST_CONTENDED_TSTATE ..< LAST_CONTENDED_TSTATE {
            let index = (tCycle - ((tCycle + 1) / SCANLINE_TSTATES) * SCANLINE_TSTATES) + 1
            if index < pattern.count {
                contentionDelayByTCycle[tCycle] = pattern[index]
            }
        }
    }
    
    private func getContentionDelay(tCycle: Int) -> Int {
        let delay: Int
        if FIRST_CONTENDED_TSTATE <= tCycle && tCycle < LAST_CONTENDED_TSTATE {
            delay = Int(contentionDelayByTCycle[tCycle])
        } else {
            delay = 0
        }
        return delay
    }
}
