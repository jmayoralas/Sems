//
//  DebuggerSupport.swift
//  Sems
//
//  Shared helpers for the debugger UI: hex parsing, the F flag names,
//  non-modal alert presentation, monospaced table label cells and the
//  "Go to address" field/button behaviour used by the disassembly and
//  memory views.
//

import Cocoa

enum DebuggerSupport {
    // MARK: Hex parsing
    
    // Parses a hexadecimal value: optional prefixes (matched case-sensitively,
    // first match wins), 1...maxDigits hex digits, case-insensitive digits,
    // surrounding whitespace allowed. Returns nil for invalid input. An empty
    // `prefixes` array disables prefix stripping.
    static func parseHexValue(_ text: String, prefixes: [String], maxDigits: Int) -> UInt16? {
        let trimmed = text.trimmingCharacters(in: .whitespaces)
        guard !trimmed.isEmpty else {
            return nil
        }
        
        var digits = Substring(trimmed)
        for prefix in prefixes {
            if digits.hasPrefix(prefix) {
                digits = digits.dropFirst(prefix.count)
                break
            }
        }
        
        guard !digits.isEmpty, digits.count <= maxDigits else {
            return nil
        }
        
        var value: UInt16 = 0
        for character in digits {
            guard let digit = character.hexDigitValue else {
                return nil
            }
            value = value << 4 | UInt16(digit)
        }
        
        return value
    }
    
}
