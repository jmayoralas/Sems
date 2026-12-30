//
//  ViewController.swift
//  Sems
//
//  Created by Jose Luis Fernandez-Mayoralas on 27/6/16.
//  Copyright © 2016 Jose Luis Fernandez-Mayoralas. All rights reserved.
//

import Cocoa
import JMZeta80
import QuartzCore
import UniformTypeIdentifiers

private let kInstantLoadEnabled = "(Instant load enabled)"
private let kInstantLoadDisabled = "(Instant load disabled)"

/// Coalesces screen presentations requested by the emulation thread so that
/// warp mode does not flood the main queue with intermediate frames.
final class ScreenPresentationGate {
    private let lock = NSLock()
    private let minInterval: CFTimeInterval
    private var lastPresentationTime: CFTimeInterval = -.infinity
    private var presentationPending = false
    private var windowVisible = true

    init(minInterval: CFTimeInterval = 1.0 / 60.0) {
        self.minInterval = minInterval
    }

    func shouldPresent(at time: CFTimeInterval) -> Bool {
        return lock.withLock {
            guard windowVisible, !presentationPending,
                  time - lastPresentationTime >= minInterval else {
                return false
            }

            lastPresentationTime = time
            presentationPending = true
            return true
        }
    }

    func completePresentation() -> Bool {
        return lock.withLock {
            presentationPending = false
            return windowVisible
        }
    }

    func setWindowVisible(_ visible: Bool) {
        lock.withLock {
            windowVisible = visible
        }
    }
}

class ViewController: NSViewController, VirtualMachineStatus, NSMenuItemValidation, NSWindowDelegate {
    private static let minZoomFactor = 1
    private static let maxZoomFactor = 4
    private var zoomFactor = 2
    private let presentationGate = ScreenPresentationGate()
    private let screenColorSpace = NSScreen.main?.colorSpace?.cgColorSpace ?? CGColorSpaceCreateDeviceRGB()
    private var windowVisibilityObservers: [NSObjectProtocol] = []

    private let open_dialog = NSOpenPanel()
    
    // Debugger window (single instance, reused across opens)
    private var debuggerSession: DebuggerSession?
    private var debuggerWindowController: NSWindowController?
    
    @IBOutlet weak var screenView: NSImageView!
    
    @objc var screen: VmScreen!
    var vm: VirtualMachine!
    let appVersionString = String(
        format: "Sems v%@.%@",
        Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as! String,
        Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as! String
    )
    
    override func viewDidLoad() {
        super.viewDidLoad()

        // Do any additional setup after loading the view.
        setup()
        
        vm.run()
    }
    
    override func viewDidAppear() {
        super.viewDidAppear()
        self.view.window!.title = String(format: "%@ %@", appVersionString, kInstantLoadDisabled)
        self.observeWindowVisibility()
    }

    deinit {
        for observer in windowVisibilityObservers {
            NotificationCenter.default.removeObserver(observer)
        }
    }

    // MARK: Initialization
    func setup() {
        self.setupOpenDialog()
        self.screenView.imageScaling = .scaleProportionallyUpOrDown
        self.screenView.image = nil
        self.screenView.wantsLayer = true
        self.screenView.layer?.contentsGravity = .resizeAspect
        self.screenView.layer?.magnificationFilter = .nearest
        self.screenView.layer?.minificationFilter = .nearest
        // Let the image view shrink with the window instead of keeping the
        // intrinsic size of the previous image as a minimum.
        self.screenView.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        self.screenView.setContentCompressionResistancePriority(.defaultLow, for: .vertical)
        self.screen = VmScreen(zoomFactor: 2)
        self.zoomFactor = self.screen.zoomFactor
        
        configureVM()
        
        self.loadSpeccyRom()
        
        NSEvent.addLocalMonitorForEvents(matching: NSEvent.EventTypeMask.keyDown) {(theEvent: NSEvent) -> NSEvent? in return self.onKeyDown(theEvent: theEvent)}
        NSEvent.addLocalMonitorForEvents(matching: NSEvent.EventTypeMask.keyUp) {(theEvent: NSEvent) -> NSEvent? in return self.onKeyUp(theEvent: theEvent)}
        NSEvent.addLocalMonitorForEvents(matching: NSEvent.EventTypeMask.flagsChanged) {(theEvent: NSEvent) -> NSEvent? in return self.onFlagsChanged(theEvent: theEvent)}
    }
    
    private func setupOpenDialog() {
        open_dialog.showsHiddenFiles = false
        open_dialog.canChooseDirectories = true
        open_dialog.canCreateDirectories = true
        open_dialog.allowsMultipleSelection = false
    }
    
    private func loadSpeccyRom() {
        loadRomData(data: NSDataAsset(name: "Rom48k")!.data as NSData)
    }
    
    private func loadRomFile(path: String) {
        loadRomData(data: NSData(contentsOfFile: path)!)
    }
    
    private func loadRomData(data: NSData) {
        var buffer = [UInt8](repeating: 0, count: data.length)
        (data as NSData).getBytes(&buffer, length: data.length)
        
        try! self.vm.loadRomAtAddress(0x0000, data: buffer)
    }
    
    private func configureVM() {
        let clock = Clock()
        let bus = Bus16(clock: clock, screen: screen)
        let cpu = Cpu(bus: bus, clock: clock)
        let ula = Ula(screen: screen, clock: clock)
        
        vm = VirtualMachine(bus: bus, cpu: cpu, ula: ula, clock: clock, screen: screen)
        vm.delegate = self
    }
    private func errorShow(messageText: String) {
        let alert = NSAlert()
        alert.alertStyle = NSAlert.Style.critical
        alert.addButton(withTitle: "OK")
        
        alert.messageText = messageText
        alert.runModal()
    }
    
    // MARK: Keyboard handling
    
    // True when the main emulation window is the key window, i.e. when
    // keyboard events belong to the emulator. When another window is key
    // (e.g. the debugger), events are returned untouched so its text fields
    // work and no keystroke leaks into the emulation.
    private func isEmulationWindowKey() -> Bool {
        return self.view.window?.isKeyWindow == true
    }
    
    private func onKeyDown(theEvent: NSEvent) -> NSEvent? {
        guard isEmulationWindowKey() else {
            return theEvent
        }
        
        if !theEvent.modifierFlags.contains(NSEvent.ModifierFlags.command) {
            if self.vm.isRunning() {
                self.vm.keyDown(char: KeyEventHandler.getChar(event: theEvent))
                return nil
            }
        }
        
        return theEvent
    }
    
    private func onKeyUp(theEvent: NSEvent) -> NSEvent? {
        guard isEmulationWindowKey() else {
            return theEvent
        }
        
        if self.vm.isRunning() {
            self.vm.keyUp(char: KeyEventHandler.getChar(event: theEvent))
            return nil
        }
        return theEvent
    }
    
    private func onFlagsChanged(theEvent: NSEvent) -> NSEvent? {
        guard isEmulationWindowKey() else {
            return theEvent
        }
        
        if self.vm.isRunning() {
            self.vm.specialKeyUpdate(special_keys: KeyEventHandler.getSpecialKeys(event: theEvent))
            return nil
        }
        return theEvent
    }
    
    // MARK: Screen handling
    func Z80VMScreenRefresh() {
        guard presentationGate.shouldPresent(at: CACurrentMediaTime()) else {
            return
        }

        let snapshot = self.screen.snapshot()
        let image = imageFromARGB32Bitmap(
            pixels: snapshot.buffer,
            width: snapshot.width,
            height: snapshot.height
        )

        DispatchQueue.main.async { [weak self] in
            guard let self = self else {
                return
            }

            if self.presentationGate.completePresentation() {
                CATransaction.begin()
                CATransaction.setDisableActions(true)
                self.screenView.layer?.contents = image
                CATransaction.commit()
            }
        }
    }

    private func observeWindowVisibility() {
        updateWindowVisibility()

        guard windowVisibilityObservers.isEmpty else {
            return
        }

        guard let window = view.window else {
            return
        }

        let notificationNames: [Notification.Name] = [
            NSWindow.didChangeOcclusionStateNotification,
            NSWindow.didMiniaturizeNotification,
            NSWindow.didDeminiaturizeNotification
        ]
        let center = NotificationCenter.default

        for name in notificationNames {
            let observer = center.addObserver(forName: name, object: window, queue: .main) { [weak self] _ in
                self?.updateWindowVisibility()
            }
            windowVisibilityObservers.append(observer)
        }
    }

    private func updateWindowVisibility() {
        let visible = view.window?.occlusionState.contains(.visible) ?? false
        presentationGate.setWindowVisible(visible)
    }
    
    // MARK: Zoom handling
    @IBAction func changeZoomFactor(_ sender: NSMenuItem) {
        setZoomFactor(sender.tag)
    }

    @IBAction func cycleZoom(_ sender: AnyObject) {
        let nextZoomFactor = zoomFactor < ViewController.maxZoomFactor
            ? zoomFactor + 1
            : ViewController.minZoomFactor
        setZoomFactor(nextZoomFactor)
    }

    private func setZoomFactor(_ newZoomFactor: Int) {
        guard ViewController.minZoomFactor...ViewController.maxZoomFactor ~= newZoomFactor,
              zoomFactor != newZoomFactor,
              let vm = vm else {
            return
        }

        zoomFactor = newZoomFactor
        vm.setZoomFactor(newZoomFactor)
        resizeWindowForCurrentZoom()
    }

    private func resizeWindowForCurrentZoom() {
        guard let window = view.window else {
            return
        }

        let width = kBaseWidth * zoomFactor
        let height = width * 3 / 4
        window.setContentSize(NSSize(width: width, height: height))
        window.center()
    }

    func validateMenuItem(_ menuItem: NSMenuItem) -> Bool {
        if menuItem.action == #selector(changeZoomFactor(_:)) {
            menuItem.state = menuItem.tag == zoomFactor ? .on : .off
        }

        return true
    }

    func imageFromARGB32Bitmap(pixels:[PixelData], width:Int, height:Int) -> CGImage {
        let bitsPerComponent = 8
        let bitsPerPixel = 32
        
        assert(pixels.count == Int(width * height))
        
        var data = pixels // Copy to mutable []
        let providerRef = CGDataProvider.init(data: NSData(bytes: &data, length: data.count * MemoryLayout<PixelData>.size))
        
        let cgim = CGImage.init(
            width: width,
            height: height,
            bitsPerComponent: bitsPerComponent,
            bitsPerPixel: bitsPerPixel,
            bytesPerRow: width * MemoryLayout<PixelData>.size,
            space: self.screenColorSpace,
            bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipFirst.rawValue | CGBitmapInfo.byteOrder32Big.rawValue),
            provider: providerRef!,
            decode: nil,
            shouldInterpolate: true,
            intent: CGColorRenderingIntent.defaultIntent
        )
        
        return cgim!
    }
    
    // MARK: Menu selectors
    @IBAction func showDebugger(_ sender: AnyObject) {
        // Reuse the existing debugger window when it is still open
        if let window = debuggerWindowController?.window, window.isVisible {
            window.makeKeyAndOrderFront(sender)
            return
        }
        
        // Drop any stale reference from a previously closed session
        debuggerSession = nil
        debuggerWindowController = nil
        
        // New session + window (the session pauses the VM by default)
        let session = DebuggerSession(virtualMachine: vm)
        session.activate()
        
        let debuggerViewController = DebuggerViewController(session: session)
        
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 1000, height: 700),
            styleMask: [.titled, .closable, .miniaturizable, .resizable],
            backing: .buffered,
            defer: false
        )
        window.title = "Sems Debugger"
        window.contentViewController = debuggerViewController
        // Assigning the contentViewController makes AppKit resize the window
        // to the view controller's fitting size, which collapses here (the
        // scroll views have no intrinsic height); force the intended initial
        // content size afterwards.
        window.setContentSize(NSSize(width: 1000, height: 700))
        window.isReleasedWhenClosed = false
        window.delegate = self
        window.contentMinSize = NSSize(width: 900, height: 600)
        
        let windowController = NSWindowController(window: window)
        
        debuggerSession = session
        debuggerWindowController = windowController
        
        window.center()
        window.makeKeyAndOrderFront(sender)
    }
    
    // MARK: NSWindowDelegate
    
    func windowWillClose(_ notification: Notification) {
        guard let window = notification.object as? NSWindow,
              let closingController = debuggerWindowController,
              window === closingController.window else {
            return
        }
        
        let closingSession = debuggerSession
        
        // Stop the VM and clear the breakpoints immediately
        closingSession?.deactivate()
        
        // Release the references once the window's close sequence has
        // finished, so AppKit does not keep using a deallocated window. Only
        // clear them if they have not been replaced by a newer session (e.g.
        // the debugger was reopened right after closing this window).
        DispatchQueue.main.async { [weak self] in
            guard let self = self else {
                return
            }
            if self.debuggerWindowController === closingController {
                self.debuggerWindowController = nil
            }
            if self.debuggerSession === closingSession {
                self.debuggerSession = nil
            }
        }
    }

    @IBAction func loadCustomRom(_ sender: AnyObject) {
        open_dialog.title = "Choose ROM file"
        open_dialog.allowedContentTypes = ["rom", "bin"].compactMap { UTType(filenameExtension: $0) }
        
        if open_dialog.runModal() == NSApplication.ModalResponse.OK {
            if let result = open_dialog.url {
                self.loadRomFile(path: result.path)
                self.resetMachine(sender)
            }
        }
    }
    
    @IBAction func openTape(_ sender: AnyObject) {
        open_dialog.title = "Choose a file"
        open_dialog.allowedContentTypes = ["tap", "tzx"].compactMap { UTType(filenameExtension: $0) }
        
        if open_dialog.runModal() == NSApplication.ModalResponse.OK {
            if let result = open_dialog.url {
                let path = result.path

                do {
                    try self.vm.openTape(path: path)
                } catch let error as TapeLoaderError {
                    self.handleTapeError(error: error)
                } catch {
                    self.handleUnknownError()
                }
            }
        }
    }
    
    @IBAction func playTape(_ sender: AnyObject) {
        guard !self.vm.instantLoadEnabled() else {
            self.errorShow(messageText: "Cannot play a tape when instant load is enabled")
            return
        }
        
        if self.vm.tapeIsPlaying() {
            self.vm.stopTape()
        } else {
            do {
                try vm.startTape()
            } catch let error as TapeLoaderError {
                self.handleTapeError(error: error)
            } catch {
                self.errorShow(messageText: "Unknown error")
            }
        }
    }
    
    @IBAction func resetMachine(_ sender: AnyObject) {
        self.vm.reset()
    }
    
    @IBAction func warpEmulation(_ sender: AnyObject) {
        self.vm.toggleWarp()
    }
    
    @IBAction func toggleInstantLoad(_ sender: AnyObject) {
        if self.vm.instantLoadEnabled() {
            self.view.window!.title = String(format: "%@ %@", self.appVersionString, kInstantLoadDisabled)
            self.vm.disableInstantLoad()
        } else {
            self.view.window!.title = String(format: "%@ %@", self.appVersionString, kInstantLoadEnabled)
            self.vm.enableInstantLoad()
        }
    }
    
    @IBAction func showTapeBlockSelector(_ sender: AnyObject) {
        // do some validations here
        do {
            let tapeBlockDirectory = try self.vm.getBlockDirectory()
            
            let storyBoard = NSStoryboard(name: "Main", bundle: nil)
            
            let tapeBlockSelectorWindowController = storyBoard.instantiateController(withIdentifier: "TapeBlockSelectorWindowController") as! NSWindowController
            
            if let tapeBlockSelectorWindow = tapeBlockSelectorWindowController.window {
                let tapeBlockSelectorViewController = tapeBlockSelectorWindowController.contentViewController as! TapeBlockSelectorViewController
                
                tapeBlockSelectorViewController.setBlockDirectory(blockDirectory: tapeBlockDirectory)
                
                let application = NSApplication.shared
                let modalResult = application.runModal(for: tapeBlockSelectorWindow)
                // runModal(for:) does not order out the window when the modal session stops,
                // so close it explicitly or it stays visible after Choose/Cancel.
                tapeBlockSelectorWindow.close()
                
                self.view.window!.makeMain()
                self.view.window!.makeKey()
                
                if modalResult == NSApplication.ModalResponse.OK {
                    do {
                        try self.vm.setCurrentTapeBlock(index: tapeBlockSelectorViewController.getSelectedTapeBlockIndex())
                    } catch let error as TapeLoaderError {
                        self.handleTapeError(error: error)
                    } catch {
                        self.handleUnknownError()
                    }
                }
            }
        } catch let error as TapeLoaderError {
            self.handleTapeError(error: error)
        } catch {
            self.handleUnknownError()
        }
    }
    
    // MARK: Error handlers
    func handleTapeError(error: TapeLoaderError) {
        self.errorShow(messageText: error.description)
    }
    
    func handleUnknownError() {
        self.errorShow(messageText: "Unknown error!")
    }
}

