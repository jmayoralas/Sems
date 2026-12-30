//
//  DebuggerViewController.swift
//  Sems
//
//  Debugger UI (phases 4-6): programmatic Auto Layout view controller driven
//  by a DebuggerSession. Shows execution controls, a status bar, the
//  synchronized disassembly table (phase 5), the 64 KB memory viewer/editor
//  (phase 6), and a register / status panel with editing.
//

import Cocoa
import JMZeta80

class DebuggerViewController: NSViewController {
    // MARK: Register / status model
    
    private static let sixteenBitRegisters = ["AF", "BC", "DE", "HL", "AF'", "BC'", "DE'", "HL'", "IX", "IY", "SP", "PC"]
    private static let eightBitRegisters = ["I", "R"]
    private static let statusRegisters = ["IFF1", "IFF2", "IM", "HALT", "EI pending"]
    
    // MARK: Properties
    
    private let session: DebuggerSession
    
    // Toolbar-like controls
    private var pauseContinueButton: NSButton!
    private var stepButton: NSButton!
    private var resetButton: NSButton!
    
    // Status bar
    private var statusLabel: NSTextField!
    private var pcLabel: NSTextField!
    private var cyclesLabel: NSTextField!
    
    // Register panel
    private var registerFields = [String: NSTextField]()
    private var statusValueLabels = [String: NSTextField]()
    private var flagLabels = [String: NSTextField]()
    
    // Disassembly table (phase 5) and memory viewer/editor (phase 6)
    private var disassemblyView: DisassemblyView!
    private var memoryView: MemoryView!
    
    // Editing state
    private weak var editingField: NSTextField?
    private var isAwaitingStepPause = false
    
    private let monospacedFont = NSFont.monospacedSystemFont(ofSize: 12, weight: .regular)
    
    // MARK: Initialization
    
    init(session: DebuggerSession) {
        self.session = session
        super.init(nibName: nil, bundle: nil)
    }
    
    required init?(coder: NSCoder) {
        // This view controller is only created programmatically (see
        // ViewController.showDebugger); the storyboard scene was removed.
        fatalError("init(coder:) is not used; instantiate with init(session:)")
    }
    
    deinit {
        // Do not leave the session holding a callback to a dead controller.
        session.onChange = nil
    }
    
    // MARK: View lifecycle
    
    override func loadView() {
        // The root view keeps its default autoresizing behaviour: as the
        // contentViewController of the window, AppKit drives its frame. The
        // subviews use Auto Layout (rootStack is pinned to the root view).
        // The initial frame matches the window's intended content size, so
        // any frame-based sizing when assigned as the contentViewController
        // starts from the right dimensions.
        let rootView = NSView(frame: NSRect(x: 0, y: 0, width: 1000, height: 700))
        
        let rootStack = NSStackView()
        rootStack.orientation = .vertical
        rootStack.translatesAutoresizingMaskIntoConstraints = false
        rootStack.spacing = 8
        rootStack.edgeInsets = NSEdgeInsets(top: 10, left: 10, bottom: 10, right: 10)
        rootView.addSubview(rootStack)
        
        NSLayoutConstraint.activate([
            rootStack.topAnchor.constraint(equalTo: rootView.topAnchor),
            rootStack.bottomAnchor.constraint(equalTo: rootView.bottomAnchor),
            rootStack.leadingAnchor.constraint(equalTo: rootView.leadingAnchor),
            rootStack.trailingAnchor.constraint(equalTo: rootView.trailingAnchor),
        ])
        
        let controlsBar = makeControlsBar()
        rootStack.addArrangedSubview(controlsBar)
        controlsBar.setContentHuggingPriority(.defaultHigh, for: .vertical)
        
        let statusBar = makeStatusBar()
        rootStack.addArrangedSubview(statusBar)
        statusBar.setContentHuggingPriority(.defaultHigh, for: .vertical)
        
        let separator = NSBox()
        separator.boxType = .separator
        rootStack.addArrangedSubview(separator)
        
        let mainArea = makeMainArea()
        rootStack.addArrangedSubview(mainArea)
        mainArea.setContentHuggingPriority(.defaultLow, for: .vertical)
        mainArea.setContentCompressionResistancePriority(.defaultLow, for: .vertical)
        
        self.view = rootView
    }
    
    override func viewDidLoad() {
        super.viewDidLoad()
        
        session.onChange = { [weak self] in
            self?.refreshUI()
        }
        
        refreshUI()
    }
    
    // MARK: UI construction
    
    private func makeControlsBar() -> NSView {
        let bar = NSStackView()
        bar.orientation = .horizontal
        bar.spacing = 8
        
        pauseContinueButton = NSButton(title: "Pause", target: self, action: #selector(togglePauseContinue))
        pauseContinueButton.bezelStyle = .rounded
        stepButton = NSButton(title: "Step", target: self, action: #selector(stepClicked))
        stepButton.bezelStyle = .rounded
        resetButton = NSButton(title: "Reset", target: self, action: #selector(resetClicked))
        resetButton.bezelStyle = .rounded
        
        bar.addArrangedSubview(pauseContinueButton)
        bar.addArrangedSubview(stepButton)
        bar.addArrangedSubview(resetButton)
        
        let spacer = NSView()
        spacer.setContentHuggingPriority(.defaultLow, for: .horizontal)
        bar.addArrangedSubview(spacer)
        
        return bar
    }
    
    private func makeStatusBar() -> NSView {
        let bar = NSStackView()
        bar.orientation = .horizontal
        bar.spacing = 16
        
        statusLabel = NSTextField(labelWithString: "Running")
        statusLabel.font = NSFont.boldSystemFont(ofSize: 12)
        
        pcLabel = NSTextField(labelWithString: "PC: --")
        pcLabel.font = monospacedFont
        
        cyclesLabel = NSTextField(labelWithString: "T: --")
        cyclesLabel.font = monospacedFont
        
        bar.addArrangedSubview(statusLabel)
        
        let spacer = NSView()
        spacer.setContentHuggingPriority(.defaultLow, for: .horizontal)
        bar.addArrangedSubview(spacer)
        
        bar.addArrangedSubview(pcLabel)
        bar.addArrangedSubview(cyclesLabel)
        
        return bar
    }
    
    private func makeMainArea() -> NSView {
        let area = NSStackView()
        area.orientation = .horizontal
        area.spacing = 10
        
        // Left: disassembly table (phase 5) + memory viewer/editor (phase 6)
        let leftStack = NSStackView()
        leftStack.orientation = .vertical
        leftStack.spacing = 10
        leftStack.distribution = .fillEqually
        
        disassemblyView = DisassemblyView()
        wireDisassemblyView()
        memoryView = MemoryView(session: session)
        memoryView.onInvalidAddress = { [weak self] _ in
            self?.showAddressError()
        }
        
        // Reasonable minimum heights so the left column neither collapses
        // when the window is sized to the content (the scroll views have no
        // intrinsic height) nor at the minimum window size (900x600 leaves
        // ~500pt for the main area, enough for 2 x 200 + spacing).
        disassemblyView.heightAnchor.constraint(greaterThanOrEqualToConstant: 200).isActive = true
        memoryView.heightAnchor.constraint(greaterThanOrEqualToConstant: 200).isActive = true
        
        leftStack.addArrangedSubview(disassemblyView)
        leftStack.addArrangedSubview(memoryView)
        
        area.addArrangedSubview(leftStack)
        leftStack.setContentHuggingPriority(.defaultLow, for: .horizontal)
        
        // Right: register / status panel
        let registerPanel = makeRegisterPanel()
        area.addArrangedSubview(registerPanel)
        registerPanel.widthAnchor.constraint(equalToConstant: 300).isActive = true
        
        return area
    }
    
    // Wires the disassembly table's user actions to the session. The view
    // controller owns the view, and the view retains the closures, so self
    // is captured weakly to avoid a retain cycle.
    private func wireDisassemblyView() {
        disassemblyView.onToggleBreakpoint = { [weak self] address in
            self?.session.toggleBreakpoint(at: address)
        }
        disassemblyView.onRunToCursor = { [weak self] address in
            self?.session.runToAddress(address)
        }
        disassemblyView.onGoToAddress = { [weak self] address in
            self?.session.goToAddress(address)
        }
        disassemblyView.onFollowPC = { [weak self] in
            self?.session.followPC()
        }
        disassemblyView.onInvalidAddress = { [weak self] _ in
            self?.showAddressError()
        }
    }
    
    private func makeRegisterPanel() -> NSView {
        let scroll = NSScrollView()
        scroll.translatesAutoresizingMaskIntoConstraints = false
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.borderType = .bezelBorder
        
        let container = NSView()
        container.translatesAutoresizingMaskIntoConstraints = false
        
        let panel = NSStackView()
        panel.orientation = .vertical
        panel.translatesAutoresizingMaskIntoConstraints = false
        panel.spacing = 6
        panel.edgeInsets = NSEdgeInsets(top: 8, left: 8, bottom: 8, right: 8)
        
        panel.addArrangedSubview(makeSectionHeader("Registers"))
        panel.addArrangedSubview(makeRegisterGrid())
        panel.addArrangedSubview(makeSectionHeader("Flags (F)"))
        panel.addArrangedSubview(makeFlagsRow())
        panel.addArrangedSubview(makeSectionHeader("Status"))
        panel.addArrangedSubview(makeStatusGrid())
        
        container.addSubview(panel)
        scroll.documentView = container
        
        NSLayoutConstraint.activate([
            panel.topAnchor.constraint(equalTo: container.topAnchor),
            panel.bottomAnchor.constraint(equalTo: container.bottomAnchor),
            panel.leadingAnchor.constraint(equalTo: container.leadingAnchor),
            panel.trailingAnchor.constraint(equalTo: container.trailingAnchor),
            container.widthAnchor.constraint(equalTo: scroll.contentView.widthAnchor),
            container.leadingAnchor.constraint(equalTo: scroll.contentView.leadingAnchor),
        ])
        
        return scroll
    }
    
    private func makeSectionHeader(_ title: String) -> NSView {
        let label = NSTextField(labelWithString: title)
        label.font = NSFont.boldSystemFont(ofSize: 12)
        label.textColor = .secondaryLabelColor
        return label
    }
    
    private func makeRegisterGrid() -> NSView {
        var rows = [[NSView]]()
        
        for name in DebuggerViewController.sixteenBitRegisters + DebuggerViewController.eightBitRegisters {
            let label = NSTextField(labelWithString: name)
            label.font = monospacedFont
            label.alignment = .right
            
            let field = NSTextField()
            field.font = monospacedFont
            field.isEditable = true
            field.isBezeled = true
            field.bezelStyle = .squareBezel
            field.delegate = self
            field.identifier = NSUserInterfaceItemIdentifier(name)
            field.stringValue = "--"
            field.isEnabled = false
            
            registerFields[name] = field
            rows.append([label, field])
        }
        
        let grid = NSGridView(views: rows)
        grid.columnSpacing = 8
        grid.rowSpacing = 3
        grid.column(at: 0).width = 55
        grid.column(at: 1).width = 70
        return grid
    }
    
    private func makeFlagsRow() -> NSView {
        // Two rows of four flags, each shown as "X:0/1"
        let row1 = NSStackView()
        row1.orientation = .horizontal
        row1.spacing = 10
        let row2 = NSStackView()
        row2.orientation = .horizontal
        row2.spacing = 10
        
        let firstHalf = DebuggerSupport.flagNames.prefix(4)
        let secondHalf = DebuggerSupport.flagNames.suffix(4)
        
        for name in firstHalf {
            let label = NSTextField(labelWithString: "\(name):0")
            label.font = monospacedFont
            row1.addArrangedSubview(label)
            flagLabels[name] = label
        }
        for name in secondHalf {
            let label = NSTextField(labelWithString: "\(name):0")
            label.font = monospacedFont
            row2.addArrangedSubview(label)
            flagLabels[name] = label
        }
        
        let stack = NSStackView()
        stack.orientation = .vertical
        stack.spacing = 3
        stack.addArrangedSubview(row1)
        stack.addArrangedSubview(row2)
        return stack
    }
    
    private func makeStatusGrid() -> NSView {
        var rows = [[NSView]]()
        
        for name in DebuggerViewController.statusRegisters {
            let label = NSTextField(labelWithString: name)
            label.font = monospacedFont
            label.alignment = .right
            
            let value = NSTextField(labelWithString: "--")
            value.font = monospacedFont
            
            statusValueLabels[name] = value
            rows.append([label, value])
        }
        
        let grid = NSGridView(views: rows)
        grid.columnSpacing = 8
        grid.rowSpacing = 3
        grid.column(at: 0).width = 75
        grid.column(at: 1).width = 40
        return grid
    }
    
    // MARK: Refresh
    
    private func refreshUI() {
        // A completed step re-pauses the VM; clear the awaiting flag then.
        if isAwaitingStepPause && session.isPaused {
            isAwaitingStepPause = false
        }
        
        let isPaused = session.isPaused
        
        // Controls
        pauseContinueButton.title = isPaused ? "Continue" : "Pause"
        stepButton.isEnabled = isPaused && !isAwaitingStepPause
        resetButton.isEnabled = isPaused
        
        // Status bar
        if isPaused {
            if let reason = session.pauseReason {
                statusLabel.stringValue = DebuggerViewController.describePauseReason(reason)
            } else {
                statusLabel.stringValue = "Paused"
            }
        } else {
            statusLabel.stringValue = "Running"
        }
        
        // Disassembly window: reload the rows and reflect the follow-PC state
        disassemblyView.reload(session.disassemblyRows, pc: session.cpuState?.pc, followsPC: session.followsPC)
        disassemblyView.updateFollowPCState(session.followsPC)
        
        // Memory viewer: snapshot + diff while paused, keep the last snapshot
        // while running (MemoryView reads the session itself).
        memoryView.reload()
        
        guard let state = session.cpuState else {
            pcLabel.stringValue = "PC: --"
            cyclesLabel.stringValue = "T: --"
            refreshRegisterPlaceholders()
            refreshFlags(nil)
            refreshStatus(nil)
            return
        }
        
        pcLabel.stringValue = String(format: "PC: $%04X", state.pc)
        cyclesLabel.stringValue = String(format: "T: %d  frame: %d", session.tCycle, session.frameTCycles)
        
        refreshRegisterFields(state, isPaused: isPaused)
        refreshFlags(UInt8(truncatingIfNeeded: state.af))
        refreshStatus(state)
    }
    
    private func refreshRegisterPlaceholders() {
        for (_, field) in registerFields {
            field.stringValue = "--"
            field.isEnabled = false
            field.textColor = .labelColor
        }
        for (_, label) in statusValueLabels {
            label.stringValue = "--"
            label.textColor = .labelColor
        }
    }
    
    private func refreshRegisterFields(_ state: CpuDebugState, isPaused: Bool) {
        for (name, field) in registerFields {
            // Do not overwrite the field currently being edited
            if field === editingField {
                continue
            }
            
            let value = DebuggerViewController.registerValue(for: name, state: state)
            let digits = DebuggerViewController.eightBitRegisters.contains(name) ? 2 : 4
            field.stringValue = String(format: "%0\(digits)X", Int(value))
            field.isEnabled = isPaused
            // Red while the value changed in the last step; normal otherwise
            field.textColor = session.changedRegisters.contains(name) ? .systemRed : .labelColor
        }
    }
    
    private func refreshFlags(_ f: UInt8?) {
        if let f = f {
            let bits = DebuggerViewController.flagBits(f)
            for (index, name) in DebuggerSupport.flagNames.enumerated() {
                let label = flagLabels[name]
                label?.stringValue = "\(name):\(bits[index])"
                // Red while the bit changed in the last step; normal otherwise
                label?.textColor = session.changedFlags.contains(name) ? .systemRed : .labelColor
            }
        } else {
            for name in DebuggerSupport.flagNames {
                flagLabels[name]?.stringValue = "\(name):0"
                flagLabels[name]?.textColor = .labelColor
            }
        }
    }
    
    private func refreshStatus(_ state: CpuDebugState?) {
        statusValueLabels["IFF1"]?.stringValue = state.map { $0.iff1 ? "1" : "0" } ?? "--"
        statusValueLabels["IFF2"]?.stringValue = state.map { $0.iff2 ? "1" : "0" } ?? "--"
        statusValueLabels["IM"]?.stringValue = state.map { String($0.interruptMode) } ?? "--"
        statusValueLabels["HALT"]?.stringValue = state.map { $0.halted ? "1" : "0" } ?? "--"
        statusValueLabels["EI pending"]?.stringValue = state.map { $0.pendingExecution ? "1" : "0" } ?? "--"
        
        for (name, label) in statusValueLabels {
            label.textColor = session.changedRegisters.contains(name) ? .systemRed : .labelColor
        }
    }
    
    // MARK: Actions
    
    @objc private func togglePauseContinue() {
        if session.isPaused {
            session.resume()
        } else {
            session.pause()
        }
    }
    
    @objc private func stepClicked() {
        guard session.isPaused, !isAwaitingStepPause else {
            return
        }
        
        isAwaitingStepPause = true
        session.step()
        // The step button stays disabled until the VM re-pauses (.step) and
        // refreshUI clears the flag, which avoids double presses.
        stepButton.isEnabled = false
    }
    
    @objc private func resetClicked() {
        guard session.isPaused else {
            return
        }
        
        session.reset()
    }
    
    // MARK: Register editing (NSTextFieldDelegate)
    
    func controlTextDidBeginEditing(_ obj: Notification) {
        if let field = obj.object as? NSTextField {
            editingField = field
        }
    }
    
    func controlTextDidEndEditing(_ obj: Notification) {
        commitRegisterEdit()
        editingField = nil
    }
    
    func control(_ control: NSControl, textView: NSTextView, doCommandBy commandSelector: Selector) -> Bool {
        if commandSelector == #selector(NSResponder.insertNewline(_:)) {
            commitRegisterEdit()
            return true
        }
        return false
    }
    
    private func commitRegisterEdit() {
        guard let field = editingField else {
            return
        }
        
        let name = field.identifier?.rawValue ?? ""
        let maxDigits = DebuggerViewController.eightBitRegisters.contains(name) ? 2 : 4
        
        guard session.isPaused, var state = session.cpuState else {
            // Only valid while paused; revert any pending edit
            revertField(field, name: name)
            return
        }
        
        guard let parsed = DebuggerViewController.parseRegisterValue(field.stringValue, maxDigits: maxDigits) else {
            revertField(field, name: name)
            showRegisterError()
            return
        }
        
        DebuggerViewController.applyRegisterValue(parsed, to: &state, name: name)
        session.setCpuState(state)   // triggers onChange -> refreshUI
        
        // Normalise the field to the canonical hex format and stop tracking
        // the edit, so a following end-editing does not commit twice and the
        // field is left showing the committed value.
        field.stringValue = String(format: "%0\(maxDigits)X", Int(parsed))
        editingField = nil
    }
    
    // Non-modal error feedback for an invalid register value.
    private func showRegisterError() {
        DebuggerSupport.presentWarning(
            message: "Invalid register value",
            informative: "Enter 1-4 hex digits (an optional $ prefix is allowed).",
            in: self.view.window
        )
    }
    
    // Non-modal error feedback for an invalid "Go to" address. The view is
    // left unchanged so the user can correct the field and try again.
    private func showAddressError() {
        DebuggerSupport.presentWarning(
            message: "Invalid address",
            informative: "Enter 1-4 hex digits (an optional $ or 0x prefix is allowed).",
            in: self.view.window
        )
    }
    
    private func revertField(_ field: NSTextField, name: String) {
        guard let state = session.cpuState else {
            field.stringValue = "--"
            return
        }
        
        let value = DebuggerViewController.registerValue(for: name, state: state)
        let digits = DebuggerViewController.eightBitRegisters.contains(name) ? 2 : 4
        field.stringValue = String(format: "%0\(digits)X", Int(value))
    }
    
    // MARK: Pure helpers (testable)
    
    // Parses a hex register value: optional "$" prefix, 1...maxDigits hex
    // digits, case-insensitive. Returns nil for invalid input.
    static func parseRegisterValue(_ text: String, maxDigits: Int) -> UInt16? {
        return DebuggerSupport.parseHexValue(text, prefixes: ["$"], maxDigits: maxDigits)
    }
    
    // Flag bit values of the F register, in S Z 5 H 3 P/V N C order
    // (bits 7 down to 0).
    static func flagBits(_ f: UInt8) -> [UInt8] {
        return [
            (f >> 7) & 1,
            (f >> 6) & 1,
            (f >> 5) & 1,
            (f >> 4) & 1,
            (f >> 3) & 1,
            (f >> 2) & 1,
            (f >> 1) & 1,
            f & 1,
        ]
    }
    
    static func describePauseReason(_ reason: DebugPauseReason) -> String {
        switch reason {
        case .user:
            return "Paused"
        case .step:
            return "Paused (step)"
        case .breakpoint(let address):
            return String(format: "Paused (breakpoint $%04X)", address)
        }
    }
    
    // 16-bit registers by UI name, as key paths into the CPU debug state.
    // The 8-bit registers (I, R) are handled separately by the accessors.
    private static let registerKeyPaths: [String: WritableKeyPath<CpuDebugState, UInt16>] = [
        "AF": \.af,
        "BC": \.bc,
        "DE": \.de,
        "HL": \.hl,
        "AF'": \.afAlt,
        "BC'": \.bcAlt,
        "DE'": \.deAlt,
        "HL'": \.hlAlt,
        "IX": \.ix,
        "IY": \.iy,
        "SP": \.sp,
        "PC": \.pc,
    ]
    
    static func registerValue(for name: String, state: CpuDebugState) -> UInt16 {
        if let keyPath = registerKeyPaths[name] {
            return state[keyPath: keyPath]
        }
        switch name {
        case "I": return UInt16(state.i)
        case "R": return UInt16(state.r)
        default: return 0
        }
    }
    
    static func applyRegisterValue(_ value: UInt16, to state: inout CpuDebugState, name: String) {
        if let keyPath = registerKeyPaths[name] {
            state[keyPath: keyPath] = value
            return
        }
        switch name {
        case "I": state.i = UInt8(truncatingIfNeeded: value)
        case "R": state.r = UInt8(truncatingIfNeeded: value)
        default: break
        }
    }
}

extension DebuggerViewController: NSTextFieldDelegate {
}