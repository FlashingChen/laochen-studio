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

    let model = AppModel(recentsURL: AppModel.defaultRecentsURL)
    private(set) var editors: [String: EditorModel] = [:]
    private(set) var recordModel: RecordModel?
    /// The window shows the project library instead of the current project.
    private(set) var showingLibrary = false
    @ObservationIgnored private(set) lazy var library: LibraryModel = {
        let lib = LibraryModel(host: model)
        lib.onOpen = { [weak self] url in self?.open(url: url) }
        lib.onError = { [weak self] error in self?.alert(error) }
        return lib
    }()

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
        model.relocationBlocker = { [weak self] key in
            self?.editors[key]?.agent.isRunning == true ? "助手正在编辑此项目，请先停止。" : nil
        }
        startServer()
        installKeyMonitor()
        launched = true
        for path in arguments where path.hasSuffix(".laochen") {
            _ = try? model.open(path: path)
        }
        let early = pendingURLs
        pendingURLs = []
        for url in early { open(url: url) }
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
        updateTitle()
        if isLibraryVisible { library.activate() }
        editorWindow?.makeKeyAndOrderFront(nil)
        NSApp.activate()
    }

    /// True when the window shows the library: asked for, or nothing is open.
    var isLibraryVisible: Bool { showingLibrary || currentEditor == nil }

    private func updateTitle() {
        editorWindow?.title = isLibraryVisible ? "Laochen Studio" : (currentEditor?.project.name ?? "Laochen Studio")
    }

    /// Files handed over before `launch` (AppKit delivers launch documents before didFinishLaunching, when the
    /// editor wiring does not exist yet); opened by `launch`.
    @ObservationIgnored private var launched = false
    @ObservationIgnored private var pendingURLs: [URL] = []

    func open(url: URL) {
        guard launched else { pendingURLs.append(url); return }
        do {
            _ = try model.open(path: url.path)
            showingLibrary = false
            library.deactivate()
            showEditor()
        } catch {
            alert(error)
        }
    }

    func alert(_ error: Error) {
        let alert = NSAlert()
        alert.messageText = (error as? LaochenError)?.message ?? error.localizedDescription
        if let hint = (error as? LaochenError)?.hint { alert.informativeText = hint }
        alert.runModal()
    }

    // MARK: Library

    /// Back to the project library. The open project stays open (an agent may keep editing it).
    func showLibrary() {
        currentEditor?.playback.pause()
        withAnimation(Motion.fade) { showingLibrary = true }
        library.selection = model.currentPath
        showEditor()
    }

    /// Back to the editor of the current project, if one is open.
    func showCurrentProject() {
        guard currentEditor != nil else { return }
        withAnimation(Motion.fade) { showingLibrary = false }
        library.deactivate()
        showEditor()
    }

    /// Closes the current project (its undo history goes) and shows the library.
    func closeProject() {
        guard let key = model.currentPath else { return }
        do { _ = try model.close(path: key) } catch { alert(error); return }
        showLibrary()
    }

    /// Renames a project from the editor title; the editor is rebuilt on the moved package at the same moment.
    func rename(path: String, to name: String) {
        let time = editors[path]?.playback.time
        do {
            let entry = try model.rename(path: path, to: name)
            if let time { editors[entry.path]?.playback.seek(to: time) }
            updateTitle()
        } catch {
            alert(error)
        }
    }

    var recentURLs: [URL] {
        model.recents.paths.filter { FileManager.default.fileExists(atPath: $0) }.prefix(10).map { URL(fileURLWithPath: $0) }
    }

    func dockMenu() -> NSMenu {
        let menu = NSMenu()
        for url in recentURLs.prefix(8) {
            let item = NSMenuItem(title: url.deletingPathExtension().lastPathComponent, action: #selector(DockMenuTarget.openRecent(_:)), keyEquivalent: "")
            item.target = DockMenuTarget.shared
            item.representedObject = url
            menu.addItem(item)
        }
        if !menu.items.isEmpty { menu.addItem(.separator()) }
        let projects = NSMenuItem(title: "项目", action: #selector(DockMenuTarget.showProjects(_:)), keyEquivalent: "")
        projects.target = DockMenuTarget.shared
        menu.addItem(projects)
        let record = NSMenuItem(title: "录制", action: #selector(DockMenuTarget.record(_:)), keyEquivalent: "")
        record.target = DockMenuTarget.shared
        menu.addItem(record)
        return menu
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
                self?.showingLibrary = false
                self?.library.deactivate()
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

    /// Library keys: arrows move the selection, Return opens, Cmd-Delete trashes, Esc clears the search, then
    /// the selection.
    private func libraryKey(_ event: NSEvent) -> NSEvent? {
        let lib = library
        let mods = event.modifierFlags.intersection([.command, .control, .option])
        switch event.keyCode {
        case 51 where mods == .command: lib.trashSelection(); return nil
        case 36 where mods.isEmpty && lib.renaming == nil, 76 where mods.isEmpty && lib.renaming == nil:
            lib.openSelection(); return nil
        case 123 where mods.isEmpty: lib.moveSelection(by: -1); return nil
        case 124 where mods.isEmpty: lib.moveSelection(by: 1); return nil
        case 53:
            if !lib.query.isEmpty { lib.query = "" } else { lib.selection = nil }
            return nil
        default: return event
        }
    }

    /// Space plays, S splits, Delete cuts the selection. Only when no text field is being edited, so the
    /// agent message and checkpoint name fields still take typing.
    private func installKeyMonitor() {
        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard let self, event.window === self.editorWindow else { return event }
            if event.window?.firstResponder is NSText { return event }
            if self.isLibraryVisible { return self.libraryKey(event) }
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

/// The editor window's content: the open project, or the project library.
struct WindowRoot: View {
    var controller: StudioController

    var body: some View {
        ZStack {
            if !controller.showingLibrary, let editor = controller.currentEditor {
                EditorView(model: editor).id(editor.session.package.url)
                    .transition(.opacity)
            } else {
                LibraryView(model: controller.library, onRecord: { controller.showRecord() }, onOpenPanel: { controller.openPanel() })
                    .transition(.opacity)
                    .onAppear { controller.library.activate() }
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

    @MainActor
    public func applicationDockMenu(_ sender: NSApplication) -> NSMenu? {
        StudioController.shared.dockMenu()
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
            Button("录制") { StudioController.shared.showRecord() }.keyboardShortcut("r", modifiers: .command)
            Button("打开…") { StudioController.shared.openPanel() }.keyboardShortcut("o", modifiers: .command)
            Button("项目") { StudioController.shared.showLibrary() }
            Divider()
            Button("退出") { NSApp.terminate(nil) }.keyboardShortcut("q", modifiers: .command)
        }
        .menuBarExtraStyle(.menu)
        .commands {
            CommandGroup(replacing: .undoRedo) {
                Button("撤销") { StudioController.shared.undo() }.keyboardShortcut("z", modifiers: .command)
                Button("重做") { StudioController.shared.redo() }.keyboardShortcut("z", modifiers: [.command, .shift])
            }
            CommandGroup(replacing: .newItem) {
                Button("录制") { StudioController.shared.showRecord() }.keyboardShortcut("r", modifiers: .command)
                Button("打开…") { StudioController.shared.openPanel() }.keyboardShortcut("o", modifiers: .command)
                Menu("打开最近使用") { RecentProjectsMenu() }
                Divider()
                Button("项目") { StudioController.shared.showLibrary() }.keyboardShortcut("l", modifiers: [.command, .shift])
                Button("关闭项目") { StudioController.shared.closeProject() }.keyboardShortcut("w", modifiers: [.command, .shift])
                Divider()
                Button("导出…") { StudioController.shared.export() }.keyboardShortcut("e", modifiers: .command)
            }
            CommandMenu("编辑时间轴") {
                Button("在播放头处分割") { StudioController.shared.split() }.keyboardShortcut("b", modifiers: .command)
            }
        }
    }
}

/// Recently opened projects for the File menu.
struct RecentProjectsMenu: View {
    var body: some View {
        let urls = StudioController.shared.recentURLs
        if urls.isEmpty {
            Text("没有最近使用的项目")
        } else {
            ForEach(urls, id: \.self) { url in
                Button(url.deletingPathExtension().lastPathComponent) { StudioController.shared.open(url: url) }
            }
        }
    }
}

/// Target of the Dock menu items (NSMenu needs an Objective-C target).
@MainActor
final class DockMenuTarget: NSObject {
    static let shared = DockMenuTarget()
    @objc func openRecent(_ sender: NSMenuItem) {
        if let url = sender.representedObject as? URL { StudioController.shared.open(url: url) }
    }
    @objc func showProjects(_ sender: NSMenuItem) { StudioController.shared.showLibrary() }
    @objc func record(_ sender: NSMenuItem) { StudioController.shared.showRecord() }
}
