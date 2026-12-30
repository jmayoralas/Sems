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
    
    // MARK: Flag names
    
    // Names of the F bits, bit 7 down to 0 (the order used by the debugger UI
    // flag labels and by the session's step change tracking).
    static let flagNames = ["S", "Z", "5", "H", "3", "P/V", "N", "C"]
    
    // MARK: Alerts
    
    // Non-modal error feedback: presents a warning alert as a sheet on
    // `window` when possible, falling back to a modal alert. (NSBeep is not
    // available in Swift on this SDK, so sheets are the debugger's error
    // pattern; they are safe inside text-editing delegate callbacks.)
    static func presentWarning(message: String, informative: String, in window: NSWindow?) {
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = message
        alert.informativeText = informative
        
        if let window = window {
            alert.beginSheetModal(for: window, completionHandler: nil)
        } else {
            alert.runModal()
        }
    }
    
    // MARK: Table cells
    
    // Builds a non-editable monospaced label configured for a table cell
    // (used by the disassembly and memory tables).
    static func makeLabelCell(font: NSFont) -> (NSTableCellView, NSTextField) {
        let cell = NSTableCellView()
        let textField = NSTextField(labelWithString: "")
        textField.font = font
        textField.translatesAutoresizingMaskIntoConstraints = false
        cell.textField = textField
        cell.addSubview(textField)
        NSLayoutConstraint.activate([
            textField.leadingAnchor.constraint(equalTo: cell.leadingAnchor, constant: 4),
            textField.trailingAnchor.constraint(equalTo: cell.trailingAnchor, constant: -4),
            textField.centerYAnchor.constraint(equalTo: cell.centerYAnchor),
        ])
        return (cell, textField)
    }
}

// MARK: - Go to address

// Shared "Go to address" field + Go button for the debugger views: parses
// with DebuggerSession.parseAddress; on success invokes `onGo` and clears the
// field; on invalid input invokes `onInvalid` with the raw text. The owning
// view must retain the controller (the field/button reference it as their
// target).
final class GoToAddressController: NSObject {
    let field: NSTextField
    let button: NSButton
    
    var onGo: ((UInt16) -> Void)?
    var onInvalid: ((String) -> Void)?
    
    init(fieldWidth: CGFloat, font: NSFont, buttonControlSize: NSControl.ControlSize = .regular) {
        field = NSTextField()
        field.font = font
        field.placeholderString = "$1234"
        field.isBezeled = true
        field.bezelStyle = .squareBezel
        field.widthAnchor.constraint(equalToConstant: fieldWidth).isActive = true
        
        button = NSButton(title: "Go", target: nil, action: nil)
        super.init()
        
        button.bezelStyle = .rounded
        button.controlSize = buttonControlSize
        button.target = self
        button.action = #selector(goClicked)
        
        field.target = self
        field.action = #selector(goClicked)
    }
    
    @objc private func goClicked() {
        guard let address = DebuggerSession.parseAddress(field.stringValue) else {
            onInvalid?(field.stringValue)
            return
        }
        
        onGo?(address)
        field.stringValue = ""
    }
}