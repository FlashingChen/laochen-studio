import AppKit
import LaochenCapture
import LaochenCore
import LaochenIPC
import Observation
import SwiftUI

/// A borderless panel that can still take clicks without activating the app.
private final class HUDPanel: NSPanel {
    override var canBecomeKey: Bool { true }
}

private final class OverlayWindow: NSWindow {
    override var canBecomeKey: Bool { true }
}

/// Owns the host (model, IPC server) and every window. Windowless (accessory) until a person opens the app.
@MainActor
@Observable
final class StudioController {
    static let shared = StudioController()

    let model = AppModel()
    private(set) var editors: [String: EditorModel] = [:]
    private(set) var recordModel: RecordModel?

    @ObservationIgnored private var server: IPCServer?
    @ObservationIgnored private var signalSources: [DispatchSourceSignal] = []
    @ObservationIgnored private var editorWindow: NSWindow?
    @ObservationIgnored private var hudPanel: HUDPanel?
    @ObservationIgnored private var cameraPanel: HUDPanel?
    @ObservationIgnored private var overlayWindow: OverlayWindow?
    @ObservationIgnored private var highlightWindow: NSWindow?
    @ObservationIgnored private var hudMoveObserver: NSObjectProtocol?
    @ObservationIgnored private var keyMonitor: Any?
    @ObservationIgnored private(set) var launchedInBackground = false

    var currentEditor: EditorModel? { model.currentPath.flatMap { editors[$0] } }

    // MARK: Launch

    func launch(arguments: [String]) {
        launchedInBackground = arguments.contains("--background")
        model.onOpen = { [weak self] key, session in guard let self else { return }; self.editors[key] = EditorModel(session: session, host: self.model) }
        model.uiProvider = { [weak self] in self?.currentUIStatus() ?? AppModel.UIStatus() }
        model.onClose = { [weak self] key in self?.editors[key]?.shutdown(); self?.editors[key] = nil }
        startServer()
        installKeyMonitor()
        for path in arguments where path.hasSuffix(".laochen") {
            _ = try? model.open(path: path)
        }
        if launchedInBackground {
            NSApp.setActivationPolicy(.accessory)
        } else {
            showEditor()
        }
    }

    private func startServer() {
        let router = Router(model: model, quit: { NSApplication.shared.terminate(nil) })
        let server = IPCServer { request in await router.handle(request) }
        do { try server.start() } catch {
            FileHandle.standardError.write(Data("laochen host: \(error)\n".utf8))
            exit(IPCClient.isServing() ? 0 : 1)
        }
        self.server = server
        for sig in [SIGTERM, SIGINT] {
            signal(sig, SIG_IGN)
            let source = DispatchSource.makeSignalSource(signal: sig, queue: .main)
            source.setEventHandler { MainActor.assumeIsolated { NSApplication.shared.terminate(nil) } }
            source.resume()
            signalSources.append(source)
        }
        FileHandle.standardError.write(Data("laochen host \(Router.version) listening on \(IPCPaths.socketURL.path)\n".utf8))
    }

    func shutdown() {
        server?.stop()
        CameraCapture.shared.shutdown() // the camera light goes off on every way out
    }

    private func currentUIStatus() -> AppModel.UIStatus {
        let visible = [editorWindow, hudPanel].compactMap { $0 }.filter(\.isVisible).count
        let regular = NSApp.activationPolicy() == .regular
        return AppModel.UIStatus(showsWindows: regular, windowCount: visible, activationPolicy: regular ? "regular" : "accessory",
                                 menuTitles: NSApp.mainMenu?.items.map(\.title) ?? [])
    }

    // MARK: Editor window

    /// Becomes a normal app (Dock icon, menu bar) and shows the editor window.
    func showEditor() {
        NSApp.setActivationPolicy(.regular)
        if editorWindow == nil {
            let w = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1440, height: 900),
                             styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
                             backing: .buffered, defer: false)
            w.appearance = NSAppearance(named: .aqua)
            w.titlebarAppearsTransparent = true
            w.titleVisibility = .hidden
            // An empty unified toolbar makes the title bar 52 pt, so the traffic lights sit centred in the
            // editor's own toolbar row (EditorView.toolbarH). Clicks still reach the SwiftUI content under it.
            let toolbar = NSToolbar(identifier: "LaochenEditor")
            toolbar.showsBaselineSeparator = false
            w.toolbar = toolbar
            w.toolbarStyle = .unified
            w.isMovableByWindowBackground = true
            w.isReleasedWhenClosed = false
            w.minSize = NSSize(width: 1100, height: 720)
            w.setFrameAutosaveName("LaochenEditor")
            w.contentView = NSHostingView(rootView: WindowRoot(controller: self).preferredColorScheme(.light))
            if !w.setFrameUsingName("LaochenEditor") {
                if let screen = NSScreen.main {
                    let f = screen.visibleFrame
                    w.setFrame(NSRect(x: f.minX + (f.width - min(1440, f.width)) / 2, y: f.minY + (f.height - min(900, f.height)) / 2,
                                      width: min(1440, f.width), height: min(900, f.height)), display: false)
                }
            }
            editorWindow = w
        }
        editorWindow?.title = currentEditor?.project.name ?? "Laochen Studio"
        editorWindow?.makeKeyAndOrderFront(nil)
        NSApp.activate()
    }

    func open(url: URL) {
        do {
            _ = try model.open(path: url.path)
            showEditor()
        } catch {
            let alert = NSAlert()
            alert.messageText = (error as? LaochenError)?.message ?? error.localizedDescription
            alert.runModal()
        }
    }

    func openPanel() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = false
        panel.treatsFilePackagesAsDirectories = false
        panel.message = ""
        showEditor()
        if panel.runModal() == .OK, let url = panel.url { open(url: url) }
    }

    // MARK: Menu actions

    func undo() { currentEditor?.undo() }
    func redo() { currentEditor?.redo() }
    func split() { currentEditor?.split() }
    func export() { currentEditor?.openExport() }
    func togglePlay() { currentEditor?.playback.togglePlay() }

    // MARK: Record HUD

    func showRecord() {
        if recordModel == nil {
            let rm = RecordModel(host: model)
            rm.onFinished = { [weak self] session in
                self?.hideRecord()
                self?.showEditor()
                _ = session
            }
            rm.onSourceChanged = { [weak self] s in self?.sourceChanged(s) }
            rm.onDisplayChanged = { [weak self] id in self?.displayChosen(id) }
            rm.onCameraPreview = { [weak self] on in if on { self?.showCameraPreview() } else { self?.hideCameraPreview() } }
            recordModel = rm
        }
        guard let rm = recordModel else { return }
        if hudPanel == nil {
            let p = HUDPanel(contentRect: NSRect(x: 0, y: 0, width: 700, height: 460),
                             styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
            p.appearance = NSAppearance(named: .aqua)
            p.title = "LaochenRecordHUD"
            p.level = .floating
            p.isOpaque = false
            p.backgroundColor = .clear
            p.hasShadow = false
            p.isMovableByWindowBackground = true
            p.hidesOnDeactivate = false
            p.isReleasedWhenClosed = false
            p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
            p.contentView = NSHostingView(rootView: RecordHUD(model: rm).preferredColorScheme(.light))
            hudPanel = p
            // Dragging the HUD to another screen picks that screen.
            hudMoveObserver = NotificationCenter.default.addObserver(forName: NSWindow.didMoveNotification, object: p, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated {
                    guard let self, let rm = self.recordModel, rm.phase == .idle, let s = self.hudPanel?.screen else { return }
                    let id = Self.displayID(of: s)
                    if id != rm.selectedDisplay { rm.selectedDisplay = id }
                }
            }
        }
        // The HUD opens where the person is working (the screen with the pointer), and that screen is recorded.
        let mouse = NSEvent.mouseLocation
        let screen = NSScreen.screens.first { $0.frame.contains(mouse) } ?? NSScreen.main
        if let screen, let p = hudPanel {
            place(p, on: screen)
            p.orderFrontRegardless()
            if rm.phase == .idle { rm.selectedDisplay = Self.displayID(of: screen) }
        }
        rm.poll()
        rm.updateMeter()
        Task { await rm.refreshTargets() }
    }

    /// The floating live camera picture, draggable; placed once in the bottom right of the screen the HUD is on.
    private func showCameraPreview() {
        let size = CameraPreviewBubble.panelSize
        if cameraPanel == nil {
            let p = HUDPanel(contentRect: NSRect(x: 0, y: 0, width: size, height: size),
                             styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
            p.title = "LaochenCameraPreview"   // excluded from recordings, like the HUD
            p.level = .floating
            p.isOpaque = false
            p.backgroundColor = .clear
            p.hasShadow = false
            p.isMovableByWindowBackground = true
            p.hidesOnDeactivate = false
            p.isReleasedWhenClosed = false
            p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
            p.contentView = NSHostingView(rootView: CameraPreviewBubble(content: .live))
            cameraPanel = p
            let screen = hudPanel?.screen ?? NSScreen.main
            if let f = screen?.visibleFrame {
                p.setFrameOrigin(NSPoint(x: f.maxX - size - 24, y: f.minY + 24))
            }
        }
        cameraPanel?.orderFrontRegardless()
    }

    private func hideCameraPreview() {
        cameraPanel?.orderOut(nil)
        cameraPanel?.contentView = nil
        cameraPanel = nil
    }

    func hideRecord() {
        recordModel?.releaseCamera()
        hudPanel?.orderOut(nil)
        overlayWindow?.orderOut(nil)
        recordModel?.stopPolling()
    }

    static func displayID(of screen: NSScreen) -> UInt32? {
        (screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value
    }

    private func place(_ p: NSWindow, on screen: NSScreen) {
        let f = screen.visibleFrame
        p.setFrame(NSRect(x: f.midX - 350, y: f.minY + 46, width: 700, height: 460), display: true)
    }

    /// A display was picked: the HUD moves to it and the screen is outlined for a moment, so it is obvious
    /// which one will be recorded.
    private func displayChosen(_ id: UInt32?) {
        guard let id, let screen = NSScreen.screens.first(where: { Self.displayID(of: $0) == id }) else { return }
        if let p = hudPanel, p.screen != screen { place(p, on: screen) }
        flash(screen)
    }

    private func flash(_ screen: NSScreen) {
        let w = highlightWindow ?? NSWindow(contentRect: screen.frame, styleMask: [.borderless], backing: .buffered, defer: false)
        w.title = "LaochenAreaOverlay"   // excluded from recordings, like the area overlay
        w.isOpaque = false
        w.backgroundColor = .clear
        w.hasShadow = false
        w.ignoresMouseEvents = true
        w.isReleasedWhenClosed = false
        w.level = NSWindow.Level(rawValue: NSWindow.Level.floating.rawValue - 1)
        w.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        w.contentView = NSHostingView(rootView:
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .strokeBorder(Palette.accent, lineWidth: 4)
                .background(Palette.accent.opacity(0.06))
                .padding(2)
                .ignoresSafeArea())
        w.setFrame(screen.frame, display: true)
        w.alphaValue = 1
        w.orderFrontRegardless()
        highlightWindow = w
        NSAnimationContext.runAnimationGroup { ctx in
            ctx.duration = 0.9
            ctx.timingFunction = CAMediaTimingFunction(name: .easeIn)
            w.animator().alphaValue = 0
        } completionHandler: {
            MainActor.assumeIsolated { if w.alphaValue < 0.01 { w.orderOut(nil) } }
        }
    }

    private func sourceChanged(_ s: RecordModel.Source) {
        if s == .area { showAreaOverlay() } else { overlayWindow?.orderOut(nil) }
    }

    private func showAreaOverlay() {
        guard let rm = recordModel else { return }
        let mouse = NSEvent.mouseLocation
        guard let screen = NSScreen.screens.first(where: { $0.frame.contains(mouse) }) ?? NSScreen.main else { return }
        rm.areaDisplay = (screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value
        let w = overlayWindow ?? OverlayWindow(contentRect: screen.frame, styleMask: [.borderless], backing: .buffered, defer: false)
        w.title = "LaochenAreaOverlay"
        w.setFrame(screen.frame, display: true)
        w.level = NSWindow.Level(rawValue: NSWindow.Level.floating.rawValue - 1)
        w.isOpaque = false
        w.backgroundColor = .clear
        w.hasShadow = false
        w.isReleasedWhenClosed = false
        w.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        w.contentView = NSHostingView(rootView: AreaOverlayView(model: rm, onDone: { [weak self] in self?.overlayWindow?.orderOut(nil) }).preferredColorScheme(.light))
        w.orderFront(nil)
        overlayWindow = w
    }

    // MARK: Keys

    /// Space plays, S splits, Delete cuts the selection. Only when no text field is being edited, so the
    /// agent message and checkpoint name fields still take typing.
    private func installKeyMonitor() {
        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard let self, event.window === self.editorWindow else { return event }
            if event.window?.firstResponder is NSText { return event }
            guard event.modifierFlags.intersection([.command, .control, .option]).isEmpty else { return event }
            guard let editor = self.currentEditor else { return event }
            if event.keyCode == 53 {
                var handled = false
                withAnimation(Motion.spring) { handled = editor.escape() }
                return handled ? nil : event
            }
            // The export sheet and history float over the editor: its keys must not edit what is behind them.
            if editor.exportModel != nil || editor.overlay != .none { return event }
            switch event.keyCode {
            case 49: self.togglePlay(); return nil
            case 1: self.split(); return nil
            case 51, 117: self.currentEditor?.deleteSelection(); return nil
            default: return event
            }
        }
    }
}

/// The editor window's content: the open project, or a welcome with Record and Open.
struct WindowRoot: View {
    var controller: StudioController

    var body: some View {
        ZStack {
            if let editor = controller.currentEditor {
                EditorView(model: editor).id(editor.session.package.url)
            } else {
                ZStack {
                    Wallpaper()
                    HStack(spacing: 10) {
                        Button { controller.showRecord() } label: {
                            Label("Record", systemImage: "record.circle").font(.system(size: 13, weight: .semibold)).foregroundStyle(.white)
                                .padding(.horizontal, 18).frame(height: 34)
                                .background(RoundedRectangle(cornerRadius: Radius.control + 1, style: .continuous).fill(Palette.ink))
                        }.buttonStyle(PressScale(scale: 0.97))
                        Button { controller.openPanel() } label: {
                            Label("Open", systemImage: "folder").font(.system(size: 13, weight: .medium)).foregroundStyle(Palette.ink)
                                .padding(.horizontal, 18).frame(height: 34)
                                .background(RoundedRectangle(cornerRadius: Radius.control + 1, style: .continuous).fill(Palette.control))
                        }.buttonStyle(PressScale(scale: 0.97))
                    }
                }
            }
        }
    }
}

public final class StudioAppDelegate: NSObject, NSApplicationDelegate {
    public func applicationDidFinishLaunching(_ notification: Notification) {
        MainActor.assumeIsolated {
            StudioController.shared.launch(arguments: Array(CommandLine.arguments.dropFirst()))
        }
    }

    public func applicationWillTerminate(_ notification: Notification) {
        MainActor.assumeIsolated { StudioController.shared.shutdown() }
    }

    public func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }

    public func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        MainActor.assumeIsolated { StudioController.shared.showEditor() }
        return true
    }

    public func application(_ application: NSApplication, open urls: [URL]) {
        MainActor.assumeIsolated { for u in urls { StudioController.shared.open(url: u) } }
    }
}

public struct LaochenStudioApp: App {
    @NSApplicationDelegateAdaptor(StudioAppDelegate.self) private var delegate

    public init() {}

    public var body: some Scene {
        MenuBarExtra("Laochen Studio", systemImage: "record.circle") {
            Button("Record") { StudioController.shared.showRecord() }.keyboardShortcut("r", modifiers: .command)
            Button("Open…") { StudioController.shared.openPanel() }.keyboardShortcut("o", modifiers: .command)
            Button("Show Editor") { StudioController.shared.showEditor() }
            Divider()
            Button("Quit") { NSApp.terminate(nil) }.keyboardShortcut("q", modifiers: .command)
        }
        .menuBarExtraStyle(.menu)
        .commands {
            CommandGroup(replacing: .undoRedo) {
                Button("Undo") { StudioController.shared.undo() }.keyboardShortcut("z", modifiers: .command)
                Button("Redo") { StudioController.shared.redo() }.keyboardShortcut("z", modifiers: [.command, .shift])
            }
            CommandGroup(replacing: .newItem) {
                Button("Record") { StudioController.shared.showRecord() }.keyboardShortcut("r", modifiers: .command)
                Button("Open…") { StudioController.shared.openPanel() }.keyboardShortcut("o", modifiers: .command)
                Button("Export…") { StudioController.shared.export() }.keyboardShortcut("e", modifiers: .command)
            }
            CommandMenu("Edit Timeline") {
                Button("Split at Playhead") { StudioController.shared.split() }.keyboardShortcut("b", modifiers: .command)
            }
        }
    }
}
