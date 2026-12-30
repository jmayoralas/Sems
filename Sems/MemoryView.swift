//
//  MemoryView.swift
//  Sems
//
//  Phase 6: 64 KB hex memory viewer/editor for the debugger UI. Shows the
//  whole address space as a table (4096 rows of 16 bytes) with an ASCII
//  column, in-place byte editing while the VM is paused, go-to / register
//  navigation, and a highlight of the bytes changed by the last snapshot.
//  Driven by DebuggerSession: while paused it snapshots the memory on every
//  change; while running it keeps the last snapshot and disables editing.
//

import Cocoa

final class MemoryView: NSView {
    // MARK: Constants / layout
    
    static let bytesPerRow = 16
    static let rowCount = 0x10000 / 16   // 4096 rows
    static let byteCount = 0x10000       // 64 KB
    
    static let addressColumnID = "mem.address"
    static let asciiColumnID = "mem.ascii"
    static let byteColumnIDPrefix = "mem.byte."
    static let byteFieldIdentifier = "mem.byte.field"
    
    // Registers offered as one-click jump targets (button tag = index).
    private static let jumpRegisterNames = ["PC", "SP", "HL", "DE", "BC", "IX", "IY"]
    
    // MARK: Callbacks (wired by the debugger view controller)
    
    var onInvalidAddress: ((String) -> Void)?
    
    // MARK: Properties
    
    private let session: DebuggerSession
    private let tableView: NSTableView
    private let scrollView: NSScrollView
    private var goToController: GoToAddressController!
    private var noSnapshotLabel: NSTextField!
    private var jumpButtons = [NSButton]()
    
    private let monospacedFont = NSFont.monospacedSystemFont(ofSize: 11, weight: .regular)
    // Red highlight of the bytes changed by the last snapshot (recomputed on
    // every paused refresh; bytes that stop changing go back to normal).
    private let changedByteColor = NSColor.systemRed.withAlphaComponent(0.45)
    
    // Snapshot shown by the table (nil until the first paused refresh).
    private var currentBytes: [UInt8]?
    // Flat byte indices that changed in the latest snapshot (diff highlight).
    private var changedBytes = Set<Int>()
    // Editing state: the address is remembered because the table recycles
    // cell views; a commit must use this address, not the recycled row.
    private weak var editingField: NSTextField?
    private var editingAddress: UInt16?
    private var pendingReload = false
    private var isCommitting = false
    
    // MARK: Initialization
    
    init(session: DebuggerSession) {
        self.session = session
        tableView = NSTableView()
        scrollView = NSScrollView()
        super.init(frame: .zero)
        
        setupTableView()
        
        goToController = GoToAddressController(fieldWidth: 70, font: monospacedFont, buttonControlSize: .small)
        goToController.onGo = { [weak self] address in
            self?.jumpTo(address)
        }
        goToController.onInvalid = { [weak self] text in
            self?.onInvalidAddress?(text)
        }
        
        let navigationBar = makeNavigationBar()
        
        let stack = NSStackView()
        stack.orientation = .vertical
        stack.translatesAutoresizingMaskIntoConstraints = false
        stack.spacing = 6
        addSubview(stack)
        stack.addArrangedSubview(navigationBar)
        stack.addArrangedSubview(scrollView)
        scrollView.setContentHuggingPriority(.defaultLow, for: .vertical)
        scrollView.setContentCompressionResistancePriority(.defaultLow, for: .vertical)
        
        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(equalTo: topAnchor),
            stack.bottomAnchor.constraint(equalTo: bottomAnchor),
            stack.leadingAnchor.constraint(equalTo: leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: trailingAnchor),
        ])
    }
    
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }
    
    // MARK: Public API
    
    // Refreshes from the session; called by the debugger view controller on
    // every onChange. While paused, snapshots the whole 64 KB address space
    // and diffs it against the previous snapshot (the changed bytes are
    // highlighted; the first snapshot has no diff and no highlight). While
    // running, the last snapshot is kept and editing is disabled.
    func reload() {
        if session.isPaused {
            let bytes = session.readMemory(from: 0, count: MemoryView.byteCount)
            if bytes.count == MemoryView.byteCount {
                if let previous = currentBytes {
                    changedBytes = MemoryView.changedIndices(previous: previous, current: bytes)
                } else {
                    changedBytes = []
                }
                currentBytes = bytes
            }
        }
        
        updateControls()
        
        if editingField != nil {
            // A byte cell is being edited: defer the table reload so the
            // refresh does not stomp the active cell. It is applied when the
            // editing ends (see applyPendingReloadIfNeeded).
            pendingReload = true
            return
        }
        applyReload()
    }
    
    // Scrolls to and selects the row holding `address`.
    func jumpTo(_ address: UInt16) {
        let row = MemoryView.rowIndex(for: address)
        tableView.selectRowIndexes(IndexSet(integer: row), byExtendingSelection: false)
        tableView.scrollRowToVisible(row)
    }
    
    // MARK: Setup
    
    private func setupTableView() {
        scrollView.translatesAutoresizingMaskIntoConstraints = false
        scrollView.hasVerticalScroller = true
        scrollView.hasHorizontalScroller = true
        scrollView.autohidesScrollers = true
        scrollView.borderType = .bezelBorder
        
        tableView.rowHeight = 18
        tableView.usesAlternatingRowBackgroundColors = false
        tableView.allowsMultipleSelection = false
        tableView.allowsEmptySelection = true
        tableView.selectionHighlightStyle = .regular
        tableView.columnAutoresizingStyle = .lastColumnOnlyAutoresizingStyle
        
        // Explicit intercell spacing: NSTableView's default on this SDK is
        // (17, 0), which added ~306pt across the 18 columns and pushed the
        // 0F/ASCII columns out of the panel (real bug). With 3pt the table
        // totals ~586pt: all byte columns + ASCII fit the ~655pt panel at
        // 1000x700; at the 900x600 minimum (~553pt clip) the horizontal
        // scroller kicks in.
        tableView.intercellSpacing = NSSize(width: 3, height: 2)
        
        // Column widths leave room for the content plus the 3pt intercell
        // spacing above and the cell insets: two 11pt monospaced digits
        // (~13.2pt) need 22pt byte columns (22 - 3 - 2x1pt insets = 17pt),
        // and the headers "Address"/"ASCII" must not truncate. Columns sum
        // to 532pt; with 18x3pt spacing the table is ~586pt.
        let address = NSTableColumn(identifier: NSUserInterfaceItemIdentifier(MemoryView.addressColumnID))
        address.title = "Address"
        address.width = 60
        address.minWidth = 60
        address.maxWidth = 60
        address.resizingMask = []
        tableView.addTableColumn(address)
        
        for index in 0..<MemoryView.bytesPerRow {
            let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier(MemoryView.byteColumnIDPrefix + String(index)))
            // Byte offset within the row: 00, 01, ... 0F (16 bytes per row).
            // Measured: two 11pt header characters (~14pt worst case "00")
            // fit the 22pt column (titleRect spans the full column width).
            column.title = String(format: "%02X", index)
            column.width = 22
            column.minWidth = 22
            column.maxWidth = 22
            column.resizingMask = []
            tableView.addTableColumn(column)
        }
        
        let ascii = NSTableColumn(identifier: NSUserInterfaceItemIdentifier(MemoryView.asciiColumnID))
        ascii.title = "ASCII"
        ascii.width = 120
        ascii.minWidth = 120
        ascii.resizingMask = .autoresizingMask
        tableView.addTableColumn(ascii)
        
        tableView.dataSource = self
        tableView.delegate = self
        
        scrollView.documentView = tableView
    }
    
    private func makeNavigationBar() -> NSView {
        let bar = NSStackView()
        bar.orientation = .horizontal
        bar.spacing = 6
        
        bar.addArrangedSubview(goToController.field)
        bar.addArrangedSubview(goToController.button)
        
        for (index, name) in MemoryView.jumpRegisterNames.enumerated() {
            let button = NSButton(title: name, target: self, action: #selector(registerJumped(_:)))
            button.bezelStyle = .rounded
            button.controlSize = .small
            button.tag = index
            jumpButtons.append(button)
            bar.addArrangedSubview(button)
        }
        
        let spacer = NSView()
        spacer.setContentHuggingPriority(.defaultLow, for: .horizontal)
        bar.addArrangedSubview(spacer)
        
        noSnapshotLabel = NSTextField(labelWithString: "No memory snapshot (pause the VM)")
        noSnapshotLabel.font = NSFont.systemFont(ofSize: 11)
        noSnapshotLabel.textColor = .secondaryLabelColor
        noSnapshotLabel.lineBreakMode = .byTruncatingTail
        noSnapshotLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        bar.addArrangedSubview(noSnapshotLabel)
        
        return bar
    }
    
    // MARK: Actions
    
    @objc private func registerJumped(_ sender: NSButton) {
        guard let state = session.cpuState else {
            return
        }
        
        let value: UInt16
        switch sender.tag {
        case 0: value = state.pc
        case 1: value = state.sp
        case 2: value = state.hl
        case 3: value = state.de
        case 4: value = state.bc
        case 5: value = state.ix
        case 6: value = state.iy
        default: return
        }
        
        jumpTo(value)
    }
    
    // MARK: Reload helpers
    
    private func applyReload() {
        let clipView = scrollView.contentView
        let previousY = clipView.bounds.origin.y
        
        tableView.reloadData()
        
        // Keep the scroll position across refreshes (step/pause/breakpoint).
        clipView.setBoundsOrigin(NSPoint(x: 0, y: previousY))
    }
    
    private func applyPendingReloadIfNeeded() {
        guard pendingReload else {
            return
        }
        pendingReload = false
        applyReload()
    }
    
    private func updateControls() {
        noSnapshotLabel.isHidden = currentBytes != nil
        
        // Register jumps need a CPU snapshot.
        let hasRegisters = session.cpuState != nil
        for button in jumpButtons {
            button.isEnabled = hasRegisters
        }
    }
    
    // MARK: Byte editing (NSTextFieldDelegate)
    
    func controlTextDidBeginEditing(_ obj: Notification) {
        guard let field = obj.object as? NSTextField,
              field.identifier?.rawValue == MemoryView.byteFieldIdentifier else {
            return
        }
        
        // Remember the address being edited; the cell view may be recycled
        // by the table before the commit, so the address (not the view's
        // current row) is what a write must use.
        editingAddress = UInt16(truncatingIfNeeded: field.tag)
        editingField = field
    }
    
    func controlTextDidEndEditing(_ obj: Notification) {
        commitMemoryEdit()
        applyPendingReloadIfNeeded()
    }
    
    func control(_ control: NSControl, textView: NSTextView, doCommandBy commandSelector: Selector) -> Bool {
        if commandSelector == #selector(NSResponder.insertNewline(_:)) {
            commitMemoryEdit()
            return true
        }
        if commandSelector == #selector(NSResponder.cancelOperation(_:)) {
            // Escape: revert the cell and leave editing.
            if let field = editingField {
                revertField(field)
            }
            finishEditing()
            return true
        }
        return false
    }
    
    private func commitMemoryEdit() {
        guard let field = editingField, let address = editingAddress, !isCommitting else {
            return
        }
        
        isCommitting = true
        defer { isCommitting = false }
        
        guard session.isPaused else {
            // Editing is only valid while paused (the cells are not editable
            // while running anyway; this covers the VM resuming mid-edit).
            revertField(field)
            finishEditing()
            return
        }
        
        guard let value = MemoryView.parseByteValue(field.stringValue) else {
            revertField(field)
            showInvalidByteError()
            finishEditing()
            return
        }
        
        guard session.writeMemory(address: address, value: value) else {
            revertField(field)
            showWriteError(address: address)
            finishEditing()
            return
        }
        
        // Success: writeMemory fired onChange, so the session data is fresh
        // and the table reload was deferred while this cell was being edited;
        // finishEditing applies it now.
        finishEditing()
    }
    
    // Ends the active editing session and applies any deferred reload. The
    // end-editing notification re-enters controlTextDidEndEditing, which is
    // a no-op because the editing state is already cleared (and the commit
    // is guarded by isCommitting while this runs).
    private func finishEditing() {
        let field = editingField
        editingAddress = nil
        editingField = nil
        
        if let window = field?.window {
            // Relinquish first responder so AppKit detaches the field editor
            // before the table is reloaded.
            window.makeFirstResponder(nil)
        }
        applyPendingReloadIfNeeded()
    }
    
    // Restores the field text to the current byte value at the edited address.
    private func revertField(_ field: NSTextField) {
        guard let address = editingAddress, let bytes = currentBytes, address < bytes.count else {
            field.stringValue = ""
            return
        }
        field.stringValue = MemoryView.hex2(bytes[Int(address)])
    }
    
    // MARK: Error feedback
    
    private func showInvalidByteError() {
        DebuggerSupport.presentWarning(
            message: "Invalid byte value",
            informative: "Enter 1-2 hex digits.",
            in: self.window
        )
    }
    
    private func showWriteError(address: UInt16) {
        let informative: String
        if address < 0x4000 {
            informative = "The ROM (below $4000) is not writable."
        } else {
            informative = "The memory could not be written (the VM must be paused)."
        }
        DebuggerSupport.presentWarning(
            message: "Memory is not writable",
            informative: informative,
            in: self.window
        )
    }
    
    // MARK: Pure helpers (testable)
    
    // Parses a byte value: 1-2 hex digits, case-insensitive, surrounding
    // whitespace allowed. Returns nil for invalid input.
    static func parseByteValue(_ text: String) -> UInt8? {
        guard let value = DebuggerSupport.parseHexValue(text, prefixes: [], maxDigits: 2) else {
            return nil
        }
        return UInt8(truncatingIfNeeded: value)
    }
    
    // Formats a byte as two upper-case hex digits (e.g. 0x0F -> "0F").
    static func hex2(_ value: UInt8) -> String {
        return String(format: "%02X", value)
    }
    
    // Renders a memory row as ASCII: printable bytes (0x20...0x7E) as
    // characters, everything else as '.'.
    static func asciiString(for bytes: [UInt8]) -> String {
        var result = String()
        result.reserveCapacity(bytes.count)
        for byte in bytes {
            if byte >= 0x20, byte <= 0x7E {
                result.unicodeScalars.append(UnicodeScalar(byte))
            } else {
                result.append(".")
            }
        }
        return result
    }
    
    // Row (16 bytes) that contains `address`.
    static func rowIndex(for address: UInt16) -> Int {
        return Int(address) / bytesPerRow
    }
    
    // First byte index of `row` (a flat address 0...0xFFFF).
    static func rowBaseAddress(_ row: Int) -> Int {
        return row * bytesPerRow
    }
    
    // Flat indices where `current` differs from `previous` (compared up to
    // the shorter count).
    static func changedIndices(previous: [UInt8], current: [UInt8]) -> Set<Int> {
        var changed = Set<Int>()
        for index in 0..<Swift.min(previous.count, current.count) {
            if previous[index] != current[index] {
                changed.insert(index)
            }
        }
        return changed
    }
}

// MARK: - NSTableViewDataSource

extension MemoryView: NSTableViewDataSource {
    func numberOfRows(in tableView: NSTableView) -> Int {
        return MemoryView.rowCount
    }
}

// MARK: - NSTableViewDelegate

extension MemoryView: NSTableViewDelegate {
    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        guard row >= 0, row < MemoryView.rowCount, let column = tableColumn else {
            return nil
        }
        
        let identifier = column.identifier.rawValue
        
        if identifier == MemoryView.addressColumnID {
            let (cell, textField) = DebuggerSupport.makeLabelCell(font: monospacedFont)
            textField.stringValue = DisassemblyView.formatAddress(UInt16(truncatingIfNeeded: MemoryView.rowBaseAddress(row)))
            return cell
        }
        
        if identifier == MemoryView.asciiColumnID {
            let (cell, textField) = DebuggerSupport.makeLabelCell(font: monospacedFont)
            if let bytes = currentBytes {
                let start = MemoryView.rowBaseAddress(row)
                textField.stringValue = MemoryView.asciiString(for: Array(bytes[start..<start + MemoryView.bytesPerRow]))
            }
            return cell
        }
        
        // Byte column: identifier is "mem.byte.<index>"
        guard identifier.hasPrefix(MemoryView.byteColumnIDPrefix),
              let byteIndex = Int(identifier.dropFirst(MemoryView.byteColumnIDPrefix.count)) else {
            return nil
        }
        
        let address = MemoryView.rowBaseAddress(row) + byteIndex
        let cell = NSTableCellView()
        let field = NSTextField()
        field.font = monospacedFont
        field.isEditable = session.isPaused
        field.isBezeled = false
        field.isBordered = false
        field.drawsBackground = false
        field.alignment = .center
        field.identifier = NSUserInterfaceItemIdentifier(MemoryView.byteFieldIdentifier)
        field.tag = address
        field.delegate = self
        field.usesSingleLineMode = true
        if let bytes = currentBytes, address < bytes.count {
            field.stringValue = MemoryView.hex2(bytes[address])
        } else {
            field.stringValue = ""
        }
        cell.textField = field
        cell.addSubview(field)
        field.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            // Narrow insets: the byte columns are tight (two monospaced
            // digits must fit even after the table's intercell spacing).
            field.leadingAnchor.constraint(equalTo: cell.leadingAnchor, constant: 1),
            field.trailingAnchor.constraint(equalTo: cell.trailingAnchor, constant: -1),
            field.centerYAnchor.constraint(equalTo: cell.centerYAnchor),
        ])
        
        // Highlight the bytes changed by the last refresh
        cell.wantsLayer = true
        cell.layer?.backgroundColor = changedBytes.contains(address) ? changedByteColor.cgColor : nil
        
        return cell
    }
}

// MARK: - NSTextFieldDelegate

extension MemoryView: NSTextFieldDelegate {
}