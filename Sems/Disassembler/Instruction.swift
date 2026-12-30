//
//  Instruction.swift
//  Sems
//
//  Created by Jose Luis Fernandez-Mayoralas on 25/8/18.
//  Copyright © 2018 LomoCorp. All rights reserved.
//

import Foundation

class Instruction {
    var address: UInt16!
    var opcode: UInt8!
    var bytes: [UInt8] = []
    var caption: String!
    
    private var params: [UInt8] = []
    // absolute destination of relative jumps (DJNZ, JR, JR cc), displayed
    // instead of the raw displacement byte
    private var relativeJumpTarget: UInt16?
    // raw bytes of the instruction as fetched from memory
    private var rawBytes: [UInt8] = []
    
    func setRelativeJumpTarget(_ target: UInt16) {
        relativeJumpTarget = target
    }
    
    func setRawBytes(_ bytes: [UInt8]) {
        rawBytes = bytes
    }
    
    func toString() -> String {
        return String(format: self.caption, paramsToString())
    }
    
    func addParam(param: UInt8) {
        params.append(param)
    }
    
    func addOpcodeByte(byte: UInt8) {
        bytes.append(byte)
        opcode = byte
    }
    
    private func arrayToString(_ a: [UInt8]) -> String? {
        guard a.count > 0 else { return nil }
        
        var p_str = ""
        
        for value in a {
            if p_str.count > 0 { p_str.append(" ") }
            p_str.append(String(format: "%@", value.hexStr()))
        }
        
        return p_str
    }
    
    func clearParams() {
        self.params.removeAll()
        self.relativeJumpTarget = nil
    }
    
    func clearBytes() {
        self.bytes.removeAll()
    }
    
    // raw bytes of the instruction, without repeating the operands
    func dump() -> String {
        return arrayToString(rawBytes) ?? ""
    }
    
    private func paramsToString() -> String {
        var data = ""
        
        if let target = relativeJumpTarget {
            return String(format: "$%04X", target)
        }
        
        guard self.params.count > 0 else {
            return data
        }
        
        if params.count == 1 {
            data = String(format: "$%02X", params[0])
        } else {
            data = String(format: "$%04X", addressFromPair(params[1], params[0]))
        }
        
        return data
    }
    
    private func addressFromPair(_ val_h: UInt8, _ val_l: UInt8) -> UInt16 {
        return UInt16(Int(Int(val_h) * 0x100) + Int(val_l))
    }
}

