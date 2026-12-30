//
//  Disassembler.swift
//  Sems
//
//  Created by Jose Luis Fernandez-Mayoralas on 21/8/18.
//  Copyright © 2018 LomoCorp. All rights reserved.
//

import Foundation

// id opcode table
let table_NONE = 0
let table_XX = 1
let table_CB = 2
let table_XXCB = 3
let table_ED = 4

class Disassembler {
    typealias OpcodeTable = [() -> Void]
    
    var opcode_tables : [OpcodeTable]!
    var id_opcode_table : Int
    private let memoryReader: (UInt16) -> UInt8
    var pc: UInt16 = 0x0000
    var xx_reg = "ix"
    
    var current_instruction = Instruction()
    
    // raw bytes of the instruction being disassembled, recorded from the
    // memory reads performed in ascending address order
    private var instructionBytes = [UInt8]()
    private var nextInstructionByteAddress: UInt16 = 0
    
    // Designated initializer: opcode bytes are fetched through `memoryReader`,
    // so the disassembler does not depend on the emulation bus (and its
    // contention effects). Use a side-effect free reader (e.g.
    // Bus16.debugRead) when disassembling while the emulation is paused.
    init(memoryReader: @escaping (UInt16) -> UInt8) {
        self.memoryReader = memoryReader
        
        id_opcode_table = table_NONE
        
        opcode_tables = [OpcodeTable](repeating: OpcodeTable(repeating: {
            // by default, every undocumented and unimplemented opcode prefixed by DD or FD, will execute his equivalent in the un-prefixed opcode table
            // and NOP in the rest of cases
            if self.id_opcode_table == table_XX {
                self.opcode_tables[table_NONE][Int(self.current_instruction.opcode)]()
            } else {
                self.current_instruction.caption = "not implemented"
            }
        }, count: 0x100), count: 5)
        
        initOpcodeTableNONE(&opcode_tables[table_NONE])
        initOpcodeTableXX(&opcode_tables[table_XX])
        initOpcodeTableXXCB(&opcode_tables[table_XXCB])
        initOpcodeTableCB(&opcode_tables[table_CB])
        initOpcodeTableED(&opcode_tables[table_ED])
    }
    
    convenience init(dataBus: Bus16) {
        // debugRead: side-effect free memory access (no clock contention)
        self.init(memoryReader: dataBus.debugRead)
    }
    
    func org(_ pc: UInt16) {
        self.pc = pc
    }
    
    
    // gets next opcode from PC and executes it
    func next() -> Instruction {
        let instruction = Instruction()
        instruction.address = pc
        self.current_instruction = instruction
        
        instructionBytes.removeAll()
        nextInstructionByteAddress = pc
        
        repeat {
            self.processInstruction()
        } while id_opcode_table != table_NONE
        
        instruction.setRawBytes(instructionBytes)
        
        return instruction
    }
    
    // disassembles `count` consecutive instructions starting at `address`
    func disassemble(from address: UInt16, count: Int) -> [Instruction] {
        org(address)
        
        var instructions = [Instruction]()
        instructions.reserveCapacity(max(0, count))
        
        for _ in 0..<max(0, count) {
            instructions.append(next())
        }
        
        return instructions
    }
    
    func processInstruction() {
        self.current_instruction.addOpcodeByte(byte: dataRead(pc))
        pc = pc &+ 1
        
        self.opcode_tables[id_opcode_table][Int(current_instruction.opcode)]()
    }
    
    // Absolute destination of a relative jump. `basePC` is the address right
    // after the displacement byte; the displacement is a signed offset that
    // wraps around the 16 bit address space.
    func relativeJumpTarget(_ displacement: UInt8, afterPC basePC: UInt16) -> UInt16 {
        return basePC &+ UInt16(truncatingIfNeeded: Int8(bitPattern: displacement))
    }
    
    // Adds a relative jump instruction (djnz/jr and the conditional jr
    // variants): reads the displacement, records it as the parameter, sets
    // the caption and computes the absolute jump target from the PC after
    // the operand.
    func addRelativeJump(caption: String) {
        let displacement = dataRead(pc)
        self.current_instruction.addParam(param: displacement)
        self.current_instruction.caption = caption
        pc = pc &+ 1
        self.current_instruction.setRelativeJumpTarget(relativeJumpTarget(displacement, afterPC: pc))
    }
    
    func dataRead(_ pc: UInt16) -> UInt8 {
        let value = memoryReader(pc)
        
        // record only bytes fetched in ascending address order: re-reads of
        // already fetched bytes (e.g. the displacement of a DDCB instruction)
        // are not part of the raw instruction byte stream
        if pc == nextInstructionByteAddress {
            instructionBytes.append(value)
            nextInstructionByteAddress = pc &+ 1
        }
        
        return value
    }
}
