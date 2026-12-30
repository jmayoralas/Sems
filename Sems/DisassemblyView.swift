//
//  DisassemblyView.swift
//  Sems
//
//  Phase 5: synchronized disassembly table for the debugger UI. Shows the
//  disassembly window provided by DebuggerSession.disassemblyRows, with a
//  breakpoint gutter, a highlighted current-PC row, a context menu and a
//  "Go to" / "Follow PC" navigation bar. User actions are forwarded to the
//  owning debugger view controller via callbacks.
//

import Cocoa

final class DisassemblyView: NSView {
    // MARK: Callbacks (wired by the debugger view controller)
    
    var onToggleBreakpoint: ((UInt16) -> Void)?
    var onRunToCursor: ((UInt16) -> Void)?
    var onGoToAddress: ((UInt16) -> Void)?
    var onFollowPC: (() -> Void)?
    var onInvalidAddress: ((String) -> Void)?
    
    // MARK: Column identifiers
    
    static let gutterColumnID = "disasm.gutter"
    static let addressColumnID = "disasm.address"
    static let bytesColumnID = "disasm.bytes"
    static let asmColumnID = "disasm.asm"
    
    // MARK: Properties
    
    private let tableView: DisassemblyTableView
    private let scrollView: NSScrollView
    private var goToController: GoToAddressController!
    private var followPCButton: NSButton!
    
    private var rows = [DisassemblyRow]()
    
    private let monospacedFont = NSFont.monospacedSystemFont(ofSize: 12, weight: .regular)
    
    // MARK: Pure helpers (testable)
    
    // Formats a 16-bit address for display: "$" followed by 4 upper-case
    // hex digits (e.g. 0x00FF -> "$00FF").
    static func formatAddress(_ address: UInt16) -> String {
        return String(format: "$%04X", address)
    }
    
    // MARK: Initialization
    
    init() {
        tableView = DisassemblyTableView()
        scrollView = NSScrollView()
        super.init(frame: .zero)
        
        setupTableView()
        
        goToController = GoToAddressController(fieldWidth: 80, font: monospacedFont)
        goToController.onGo = { [weak self] address in
            self?.onGoToAddress?(address)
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
    
    // Reloads the table from the session rows. In follow-PC mode the PC row
    // (normally the first) is scrolled into view; in manual mode the scroll
    // position is preserved as much as possible.
    func reload(_ rows: [DisassemblyRow], pc: UInt16?, followsPC: Bool) {
        self.rows = rows
        
        let clipView = scrollView.contentView
        let previousY = clipView.bounds.origin.y
        
        tableView.reloadData()
        
        // Refresh the PC highlight of the row views currently on screen:
        // row views are recycled by the table, so the creation/add
        // callbacks alone may miss updates after a reload.
        refreshVisiblePCHighlights()
        
        if followsPC {
            var pcRow = 0
            if let pc = pc, let index = rows.firstIndex(where: { $0.address == pc }) {
                pcRow = index
            }
            if pcRow < rows.count {
                tableView.scrollRowToVisible(pcRow)
            }
        } else {
            // Preserve the scroll position in manual navigation
            clipView.setBoundsOrigin(NSPoint(x: 0, y: previousY))
        }
    }
    
    // Reflects the follow-PC state in the navigation button.
    func updateFollowPCState(_ follows: Bool) {
        followPCButton.state = follows ? .on : .off
    }
    
    // Best-effort refresh of the PC highlight for the row views that are
    // currently visible (row views are recycled by the table).
    private func refreshVisiblePCHighlights() {
        guard !rows.isEmpty else {
            return
        }
        
        let visibleRect = NSRect(
            x: 0,
            y: scrollView.contentView.bounds.origin.y,
            width: tableView.bounds.width,
            height: scrollView.contentView.bounds.height
        )
        let range = tableView.rows(in: visibleRect)
        guard range.location != NSNotFound else {
            return
        }
        
        let end = Swift.min(range.location + range.length, rows.count)
        for row in range.location..<end {
            guard let rowView = tableView.rowView(atRow: row, makeIfNecessary: false) as? DisassemblyRowView else {
                continue
            }
            rowView.highlightsPC = rows[row].isCurrentPC
            rowView.needsDisplay = true
        }
    }
    
    // MARK: Setup
    
    private func setupTableView() {
        scrollView.translatesAutoresizingMaskIntoConstraints = false
        scrollView.hasVerticalScroller = true
        scrollView.autohidesScrollers = true
        scrollView.borderType = .bezelBorder
        
        tableView.rowHeight = 20
        tableView.usesAlternatingRowBackgroundColors = false
        tableView.allowsMultipleSelection = false
        tableView.allowsEmptySelection = true
        tableView.selectionHighlightStyle = .regular
        tableView.columnAutoresizingStyle = .lastColumnOnlyAutoresizingStyle
        
        // Explicit spacing for consistency with MemoryView (the NSTableView
        // default on this SDK is (17, 0), which would widen these 4 columns
        // by ~68pt; they fit either way).
        tableView.intercellSpacing = NSSize(width: 3, height: 2)
        
        let gutter = NSTableColumn(identifier: NSUserInterfaceItemIdentifier(DisassemblyView.gutterColumnID))
        gutter.title = ""
        gutter.width = 24
        gutter.minWidth = 24
        gutter.maxWidth = 24
        gutter.resizingMask = []
        
        let address = NSTableColumn(identifier: NSUserInterfaceItemIdentifier(DisassemblyView.addressColumnID))
        address.title = "Address"
        address.width = 64
        address.minWidth = 50
        address.resizingMask = []
        
        let bytes = NSTableColumn(identifier: NSUserInterfaceItemIdentifier(DisassemblyView.bytesColumnID))
        bytes.title = "Bytes"
        bytes.width = 96
        bytes.minWidth = 60
        bytes.resizingMask = []
        
        let asm = NSTableColumn(identifier: NSUserInterfaceItemIdentifier(DisassemblyView.asmColumnID))
        asm.title = "Asm"
        asm.width = 220
        asm.minWidth = 100
        asm.resizingMask = .autoresizingMask
        
        tableView.addTableColumn(gutter)
        tableView.addTableColumn(address)
        tableView.addTableColumn(bytes)
        tableView.addTableColumn(asm)
        
        tableView.dataSource = self
        tableView.delegate = self
        
        // Context menu (right-click): the clicked row is selected by the
        // table subclass before the menu opens, so the actions apply to it.
        let contextMenu = NSMenu()
        let toggleItem = NSMenuItem(title: "Toggle Breakpoint", action: #selector(contextToggleBreakpoint(_:)), keyEquivalent: "")
        toggleItem.target = self
        let runItem = NSMenuItem(title: "Run to Cursor", action: #selector(contextRunToCursor(_:)), keyEquivalent: "")
        runItem.target = self
        contextMenu.addItem(toggleItem)
        contextMenu.addItem(runItem)
        tableView.menu = contextMenu
        
        // Gutter single-click and row double-click are reported by the subclass
        tableView.onToggleBreakpoint = { [weak self] row in
            self?.toggleBreakpointForRow(row)
        }
        
        scrollView.documentView = tableView
    }
    
    private func makeNavigationBar() -> NSView {
        let bar = NSStackView()
        bar.orientation = .horizontal
        bar.spacing = 6
        
        let label = NSTextField(labelWithString: "Go to")
        label.font = NSFont.systemFont(ofSize: 12)
        
        let spacer = NSView()
        spacer.setContentHuggingPriority(.defaultLow, for: .horizontal)
        
        followPCButton = NSButton(title: "Follow PC", target: self, action: #selector(followPCClicked))
        followPCButton.bezelStyle = .rounded
        followPCButton.setButtonType(.pushOnPushOff)
        followPCButton.state = .off
        
        bar.addArrangedSubview(label)
        bar.addArrangedSubview(goToController.field)
        bar.addArrangedSubview(goToController.button)
        bar.addArrangedSubview(spacer)
        bar.addArrangedSubview(followPCButton)
        
        return bar
    }
    
    // MARK: Actions
    
    @objc private func followPCClicked() {
        onFollowPC?()
    }
    
    // The address of the table's selected row, or nil if no valid row.
    private func selectedRowAddress() -> UInt16? {
        let row = tableView.selectedRow
        guard row >= 0, row < rows.count else {
            return nil
        }
        return rows[row].address
    }
    
    @objc private func contextToggleBreakpoint(_ sender: Any?) {
        guard let address = selectedRowAddress() else {
            return
        }
        onToggleBreakpoint?(address)
    }
    
    @objc private func contextRunToCursor(_ sender: Any?) {
        guard let address = selectedRowAddress() else {
            return
        }
        onRunToCursor?(address)
    }
    
    private func toggleBreakpointForRow(_ row: Int) {
        guard row >= 0, row < rows.count else {
            return
        }
        onToggleBreakpoint?(rows[row].address)
    }
}

// MARK: - NSTableViewDataSource

extension DisassemblyView: NSTableViewDataSource {
    func numberOfRows(in tableView: NSTableView) -> Int {
        return rows.count
    }
}

// MARK: - NSTableViewDelegate

extension DisassemblyView: NSTableViewDelegate {
    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        guard row < rows.count, let column = tableColumn else {
            return nil
        }
        
        let disassemblyRow = rows[row]
        let (cell, textField) = DebuggerSupport.makeLabelCell(font: monospacedFont)
        
        switch column.identifier.rawValue {
        case DisassemblyView.gutterColumnID:
            textField.stringValue = disassemblyRow.hasBreakpoint ? "●" : ""
            textField.alignment = .center
            textField.textColor = .systemRed
        case DisassemblyView.addressColumnID:
            textField.stringValue = DisassemblyView.formatAddress(disassemblyRow.address)
        case DisassemblyView.bytesColumnID:
            textField.stringValue = disassemblyRow.bytes
        case DisassemblyView.asmColumnID:
            textField.stringValue = disassemblyRow.asm
        default:
            return nil
        }
        
        return cell
    }
    
    func tableView(_ tableView: NSTableView, rowViewForRow row: Int) -> NSTableRowView? {
        let rowView = DisassemblyRowView()
        // Set the PC highlight when the row view is created; didAdd covers
        // the case of a recycled view being re-added to another row.
        if row >= 0, row < rows.count {
            rowView.highlightsPC = rows[row].isCurrentPC
        }
        return rowView
    }
    
    func tableView(_ tableView: NSTableView, didAdd rowView: NSTableRowView, forRow row: Int) {
        guard row >= 0, row < rows.count, let rowView = rowView as? DisassemblyRowView else {
            return
        }
        rowView.highlightsPC = rows[row].isCurrentPC
    }
}

// MARK: - Supporting views

// A view-based table that selects the right-clicked row before showing the
// context menu, and reports breakpoint-gutter clicks and row double-clicks.
fileprivate final class DisassemblyTableView: NSTableView {
    var onToggleBreakpoint: ((Int) -> Void)?
    
    override func mouseDown(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        let row = row(at: point)
        
        if row >= 0, row < numberOfRows {
            let columnIndex = column(at: point)
            let isGutter = columnIndex >= 0 && columnIndex < tableColumns.count
                && tableColumns[columnIndex].identifier.rawValue == DisassemblyView.gutterColumnID
            
            if event.clickCount >= 2 {
                // Double-click toggles, except on the gutter column (whose
                // single click already toggled, avoiding a double toggle).
                if !isGutter {
                    onToggleBreakpoint?(row)
                }
            } else if isGutter {
                // Single click on the breakpoint gutter
                onToggleBreakpoint?(row)
            }
        }
        
        super.mouseDown(with: event)
    }
    
    override func rightMouseDown(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        let row = row(at: point)
        if row >= 0, row < numberOfRows {
            selectRowIndexes(IndexSet(integer: row), byExtendingSelection: false)
        } else {
            // Right-click on empty space: clear a stale selection so the
            // context-menu actions cannot fire on a row that was not clicked.
            deselectAll(nil)
        }
        super.rightMouseDown(with: event)
    }
}

// Row view that highlights the current-PC row with a background tint,
// visually distinct from the user's selection.
fileprivate final class DisassemblyRowView: NSTableRowView {
    var highlightsPC = false
    
    override func drawBackground(in dirtyRect: NSRect) {
        if highlightsPC {
            NSColor.selectedTextBackgroundColor.withAlphaComponent(0.35).setFill()
            dirtyRect.fill()
        } else {
            super.drawBackground(in: dirtyRect)
        }
    }
}