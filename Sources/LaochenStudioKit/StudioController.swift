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

/// Non-activating borderless overlay panel for area selection and visual window picking.
/// Always uses title `"LaochenAreaOverlay"` so ScreenCaptureKit excludes it from recordings.
private final class OverlayPanel: NSPanel {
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
    @ObservationIgnored private var savedEditorFrame: NSRect?
    @ObservationIgnored private var savedEditorMinSize: NSSize?
    @ObservationIgnored private var savedEditorContentMinSize: NSSize?
    @ObservationIgnored private var savedHostingSizingOptions: NSHostingSizingOptions?
    @ObservationIgnored private var editorAnimState: EditorAnimState = .visible
    @ObservationIgnored private var editorAnimGeneration: UInt64 = 0
    @ObservationIgnored private var hudPanel: HUDPanel?
    @ObservationIgnored private var hudAnimGeneration: UInt64 = 0
    @ObservationIgnored private var hudResizeGeneration: UInt64 = 0
    @ObservationIgnored private var cameraPanel: HUDPanel?
    @ObservationIgnored private var overlayPanel: OverlayPanel?
    @ObservationIgnored private var windowPickerPanels: [OverlayPanel] = []
    @ObservationIgnored private var windowPickerRefreshTask: Task<Void, Never>?
    @ObservationIgnored private var displayPickerPanels: [OverlayPanel] = []
    @ObservationIgnored private var highlightWindow: NSWindow?
    @ObservationIgnored private var hudMoveObserver: NSObjectProtocol?
    @ObservationIgnored private var programmaticHUDMoveDepth = 0
    @ObservationIgnored private var keyMonitor: Any?
    @ObservationIgnored private(set) var launchedInBackground = false

    private enum EditorAnimState {
        case visible
        case morphingToHUD
        case hiddenForRecord
        case restoringFromHUD
    }

    private static let editorMinSize = NSSize(width: 1100, height: 720)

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
            w.isMovableByWindowBackground = true
            w.isReleasedWhenClosed = false
            w.minSize = Self.editorMinSize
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
        // Cancel any in-flight morph/hide/restore animation so the editor can never get stuck invisible or tiny.
        editorAnimGeneration &+= 1
        if let ew = editorWindow {
            restoreEditorGeometry(ew)
            savedEditorFrame = nil
            editorAnimState = .visible
        }
        updateTitle()
        if isLibraryVisible { library.activate() }
        editorWindow?.makeKeyAndOrderFront(nil)
        NSApp.activate()
    }

    private func restoreEditorGeometry(_ ew: NSWindow) {
        if let frame = savedEditorFrame {
            ew.setFrame(frame, display: false)
        }
        ew.minSize = savedEditorMinSize ?? Self.editorMinSize
        ew.contentMinSize = savedEditorContentMinSize ?? .zero
        if let sizing = savedHostingSizingOptions, let hosting = ew.contentView as? NSHostingView<WindowRoot> {
            hosting.sizingOptions = sizing
        }
        ew.alphaValue = 1
    }

    /// Target compact capsule frame matching the visible Record HUD bar at the bottom center of a screen.
    static func hudBarFrame(on screenVisibleFrame: NSRect) -> NSRect {
        NSRect(
            x: screenVisibleFrame.midX - RecordHUD.idleWidth / 2,
            y: screenVisibleFrame.minY + 60 + 16,
            width: RecordHUD.idleWidth,
            height: 56
        )
    }

    /// Smoothly shrinks and fades `editorWindow` down into the Record HUD capsule position.
    private func morphEditorToHUD(on screen: NSScreen) {
        guard let ew = editorWindow else { return }
        guard editorAnimState != .morphingToHUD && editorAnimState != .hiddenForRecord else { return }
        if editorAnimState == .visible {
            guard ew.isVisible, !ew.isMiniaturized else { return }
            savedEditorFrame = ew.frame
            savedEditorMinSize = ew.minSize
            savedEditorContentMinSize = ew.contentMinSize
            savedHostingSizingOptions = (ew.contentView as? NSHostingView<WindowRoot>)?.sizingOptions
        }
        editorAnimGeneration &+= 1
        let token = editorAnimGeneration
        editorAnimState = .morphingToHUD

        if Motion.reduced {
            ew.orderOut(nil)
            restoreEditorGeometry(ew)
            editorAnimState = .hiddenForRecord
            return
        }

        let targetBarFrame = Self.hudBarFrame(on: screen.visibleFrame)
        (ew.contentView as? NSHostingView<WindowRoot>)?.sizingOptions = []
        ew.minSize = NSSize(width: 1, height: 1)
        ew.contentMinSize = NSSize(width: 1, height: 1)

        NSAnimationContext.runAnimationGroup { ctx in
            ctx.duration = 0.28
            ctx.timingFunction = CAMediaTimingFunction(controlPoints: 0.22, 1.0, 0.36, 1.0)
            ctx.allowsImplicitAnimation = true
            ew.animator().setFrame(targetBarFrame, display: true)
            ew.animator().alphaValue = 0
        } completionHandler: {
            MainActor.assumeIsolated {
                guard token == self.editorAnimGeneration, let ew = self.editorWindow else { return }
                ew.orderOut(nil)
                self.restoreEditorGeometry(ew)
                self.editorAnimState = .hiddenForRecord
            }
        }
    }

    /// Smoothly restores `editorWindow` back to `savedEditorFrame` when returning from the Record HUD.
    private func restoreEditorFromRecord(activate: Bool) {
        guard let ew = editorWindow, let targetFrame = savedEditorFrame else {
            showEditor()
            return
        }
        NSApp.setActivationPolicy(.regular)
        editorAnimGeneration &+= 1
        let token = editorAnimGeneration

        updateTitle()
        if isLibraryVisible { library.activate() }

        if Motion.reduced {
            restoreEditorGeometry(ew)
            savedEditorFrame = nil
            editorAnimState = .visible
            ew.makeKeyAndOrderFront(nil)
            if activate { NSApp.activate() }
            return
        }

        let scale: CGFloat = 0.92
        let startW = targetFrame.width * scale
        let startH = targetFrame.height * scale
        let startFrame = NSRect(
            x: targetFrame.midX - startW / 2,
            y: targetFrame.midY - startH / 2 - 24,
            width: startW,
            height: startH
        )
        (ew.contentView as? NSHostingView<WindowRoot>)?.sizingOptions = []
        ew.minSize = NSSize(width: 1, height: 1)
        ew.contentMinSize = NSSize(width: 1, height: 1)
        ew.setFrame(startFrame, display: false)
        ew.alphaValue = 0
        editorAnimState = .restoringFromHUD
        ew.makeKeyAndOrderFront(nil)
        if activate { NSApp.activate() }

        NSAnimationContext.runAnimationGroup { ctx in
            ctx.duration = 0.24
            ctx.timingFunction = CAMediaTimingFunction(controlPoints: 0.22, 1.0, 0.36, 1.0)
            ctx.allowsImplicitAnimation = true
            ew.animator().setFrame(targetFrame, display: true)
            ew.animator().alphaValue = 1
        } completionHandler: {
            MainActor.assumeIsolated {
                guard token == self.editorAnimGeneration, let ew = self.editorWindow else { return }
                self.restoreEditorGeometry(ew)
                self.savedEditorFrame = nil
                self.editorAnimState = .visible
            }
        }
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

    /// Native confirmation (project name + destructive 移到废纸篓 / 取消), then trashes and returns to the library.
    func confirmDeleteCurrentProject() {
        guard let editor = currentEditor else { return }
        let alert = NSAlert()
        alert.messageText = "将「\(editor.projectName)」移到废纸篓？"
        alert.informativeText = "整个录制工程（含屏幕录像与剪辑信息）将被移到废纸篓，可在废纸篓中恢复。"
        let deleteButton = alert.addButton(withTitle: "移到废纸篓")
        deleteButton.hasDestructiveAction = true
        alert.addButton(withTitle: "取消")
        let handle: (NSApplication.ModalResponse) -> Void = { [weak self] response in
            guard response == .alertFirstButtonReturn, let self else { return }
            do { _ = try self.deleteCurrentProject() } catch { self.alert(error) }
        }
        if let window = editorWindow {
            alert.beginSheetModal(for: window) { response in
                Task { @MainActor in handle(response) }
            }
        } else {
            handle(alert.runModal())
        }
    }

    /// Deletes the open project through the host's safe trash path and cleanly returns to the project library.
    @discardableResult
    func deleteCurrentProject() throws -> Bool {
        guard let path = model.currentPath else { return false }
        try EditorDeleteFlow.perform(host: model, path: path, pausePlayback: { currentEditor?.playback.pause() })
        library.selection = nil
        withAnimation(Motion.fade) { showingLibrary = true }
        library.refresh()
        showEditor()
        updateTitle()
        return true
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
    func trimLeft() { currentEditor?.trimLeft() }
    func trimRight() { currentEditor?.trimRight() }
    func export() { currentEditor?.openExport() }
    func togglePlay() { currentEditor?.playback.togglePlay() }

    // MARK: Record HUD

    func showRecord() {
        if recordModel == nil {
            let rm = RecordModel(host: model)
            rm.onFinished = { [weak self] session in
                guard let self else { return }
                let shouldRestore = self.editorAnimState == .hiddenForRecord || self.editorAnimState == .morphingToHUD
                self.hideRecord(restoreEditor: false)
                self.showingLibrary = false
                self.library.deactivate()
                if shouldRestore {
                    self.restoreEditorFromRecord(activate: true)
                } else {
                    self.showEditor()
                }
                _ = session
            }
            rm.onSourceChanged = { [weak self] s in self?.sourceChanged(s) }
            rm.onDisplayChanged = { [weak self] id in self?.displayChosen(id) }
            rm.onPhaseChanged = { [weak self] phase in self?.phaseChanged(phase) }
            rm.onTargetsUpdated = { [weak self] in self?.targetsUpdated() }
            rm.onLayoutChanged = { [weak self] in self?.resizeHUDIfNeeded() }
            rm.onCameraPreview = { [weak self] on in if on { self?.showCameraPreview() } else { self?.hideCameraPreview() } }
            recordModel = rm
        }
        guard let rm = recordModel else { return }
        if rm.phase == .idle {
            currentEditor?.playback.pause()
            rm.prepareForShow()
        }
        if hudPanel == nil {
            let h = rm.hudPanelHeight()
            let p = HUDPanel(contentRect: NSRect(x: 0, y: 0, width: Self.hudPanelWidth, height: h),
                             styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
            p.appearance = NSAppearance(named: .aqua)
            p.title = "LaochenRecordHUD"
            p.sharingType = .none
            p.level = .floating
            p.isOpaque = false
            p.backgroundColor = .clear
            p.hasShadow = false
            p.isMovableByWindowBackground = true
            p.hidesOnDeactivate = false
            p.isReleasedWhenClosed = false
            p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
            p.contentView = NSHostingView(rootView: RecordHUD(model: rm, onClose: { [weak self] in self?.hideRecord() }).preferredColorScheme(.light))
            hudPanel = p
            // Dragging the HUD to another screen picks that screen.
            hudMoveObserver = NotificationCenter.default.addObserver(forName: NSWindow.didMoveNotification, object: p, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated {
                    guard let self, self.programmaticHUDMoveDepth == 0, let rm = self.recordModel, rm.phase == .idle, let s = self.hudPanel?.screen else { return }
                    let id = Self.displayID(of: s)
                    if id != rm.selectedDisplay { rm.selectedDisplay = id }
                }
            }
        }
        let hudWasVisible = hudPanel?.isVisible == true
        // The HUD opens where the person is working (the screen with the pointer), and that screen is recorded.
        let mouse = NSEvent.mouseLocation
        let screen = NSScreen.screens.first { $0.frame.contains(mouse) } ?? NSScreen.main
        if let screen, let p = hudPanel {
            hudAnimGeneration &+= 1
            let hudToken = hudAnimGeneration
            if rm.phase == .idle {
                morphEditorToHUD(on: screen)
            }
            place(p, on: screen, height: rm.hudPanelHeight())
            if !Motion.reduced && (!hudWasVisible || p.alphaValue < 0.99) {
                if !hudWasVisible { p.alphaValue = 0 }
                p.orderFrontRegardless()
                NSAnimationContext.runAnimationGroup { ctx in
                    ctx.duration = 0.28
                    ctx.timingFunction = CAMediaTimingFunction(controlPoints: 0.22, 1.0, 0.36, 1.0)
                    p.animator().alphaValue = 1
                } completionHandler: {
                    MainActor.assumeIsolated {
                        if hudToken == self.hudAnimGeneration {
                            p.alphaValue = 1
                        }
                    }
                }
            } else {
                p.alphaValue = 1
                p.orderFrontRegardless()
            }
            if rm.phase == .idle {
                rm.selectedDisplay = Self.displayID(of: screen)
                sourceChanged(rm.source)
                rm.resumeCameraPreviewIfNeeded()
            }
            p.orderFrontRegardless()
        } else if rm.phase == .idle {
            rm.resumeCameraPreviewIfNeeded()
        }
        rm.poll()
        rm.updateMeter()
        Task { await rm.refreshTargets() }
    }

    private static let hudPanelWidth: CGFloat = RecordHUD.idleWidth

    /// The floating live camera picture, draggable; placed once in the bottom right of the screen the HUD is on.
    private func showCameraPreview() {
        let size = CameraPreviewBubble.panelSize
        if cameraPanel == nil {
            let p = HUDPanel(contentRect: NSRect(x: 0, y: 0, width: size, height: size),
                             styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
            p.title = "LaochenCameraPreview"   // excluded from recordings, like the HUD
            p.sharingType = .none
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

    func hideRecord(restoreEditor: Bool = true) {
        recordModel?.cameraDrawerOpen = false
        recordModel?.suspendCameraPreview()
        recordModel?.hoveredWindow = nil
        hudResizeGeneration &+= 1
        hudAnimGeneration &+= 1
        let hudToken = hudAnimGeneration
        if let p = hudPanel, p.isVisible {
            if Motion.reduced {
                p.orderOut(nil)
                p.alphaValue = 1
            } else {
                NSAnimationContext.runAnimationGroup { ctx in
                    ctx.duration = 0.18
                    ctx.timingFunction = CAMediaTimingFunction(name: .easeOut)
                    p.animator().alphaValue = 0
                } completionHandler: {
                    MainActor.assumeIsolated {
                        guard hudToken == self.hudAnimGeneration else { return }
                        p.orderOut(nil)
                        p.alphaValue = 1
                    }
                }
            }
        }
        hideOverlays()
        recordModel?.stopPolling()
        if restoreEditor, editorAnimState == .hiddenForRecord || editorAnimState == .morphingToHUD {
            restoreEditorFromRecord(activate: true)
        }
    }

    private func hideOverlays() {
        windowPickerRefreshTask?.cancel()
        windowPickerRefreshTask = nil
        overlayPanel?.orderOut(nil)
        for p in windowPickerPanels {
            p.orderOut(nil)
        }
        for p in displayPickerPanels {
            p.orderOut(nil)
        }
    }

    static func displayID(of screen: NSScreen) -> UInt32? {
        (screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value
    }

    private func place(_ p: NSWindow, on screen: NSScreen, height: CGFloat, animated: Bool = false) {
        let f = screen.visibleFrame
        let targetFrame = NSRect(x: f.midX - Self.hudPanelWidth / 2, y: f.minY + 60, width: Self.hudPanelWidth, height: height)
        if animated && !Motion.reduced {
            programmaticHUDMoveDepth += 1
            NSAnimationContext.runAnimationGroup { ctx in
                ctx.duration = 0.22
                ctx.timingFunction = CAMediaTimingFunction(name: .easeOut)
                p.animator().setFrame(targetFrame, display: true)
            } completionHandler: {
                MainActor.assumeIsolated {
                    self.programmaticHUDMoveDepth = max(0, self.programmaticHUDMoveDepth - 1)
                }
            }
        } else {
            programmaticHUDMoveDepth += 1
            p.setFrame(targetFrame, display: true)
            programmaticHUDMoveDepth = max(0, programmaticHUDMoveDepth - 1)
        }
    }

    private func resizeHUDIfNeeded() {
        guard let p = hudPanel, let rm = recordModel else { return }
        let targetH = rm.hudPanelHeight()
        hudResizeGeneration &+= 1
        let token = hudResizeGeneration
        guard abs(p.frame.height - targetH) > 0.5 else { return }

        let applyHeight: (CGFloat) -> Void = { [weak self] h in
            guard let self, let p = self.hudPanel else { return }
            let newFrame = NSRect(x: p.frame.midX - Self.hudPanelWidth / 2, y: p.frame.minY, width: Self.hudPanelWidth, height: h)
            self.programmaticHUDMoveDepth += 1
            p.setFrame(newFrame, display: true)
            self.programmaticHUDMoveDepth = max(0, self.programmaticHUDMoveDepth - 1)
        }

        if targetH > p.frame.height || Motion.reduced {
            // Grow immediately so SwiftUI expand animations are never clipped.
            applyHeight(targetH)
        } else {
            // Trim invisible top space after the spring collapse settles so closing never clips.
            Task { @MainActor [weak self] in
                try? await Task.sleep(for: .milliseconds(280))
                guard let self, token == self.hudResizeGeneration, let rm = self.recordModel, let p = self.hudPanel else { return }
                let latestH = rm.hudPanelHeight()
                if abs(p.frame.height - latestH) > 0.5 {
                    applyHeight(latestH)
                }
            }
        }
    }

    /// A display was picked: the HUD moves to it and the screen is highlighted so it is obvious which one will be recorded.
    private func displayChosen(_ id: UInt32?) {
        guard let id, let screen = NSScreen.screens.first(where: { Self.displayID(of: $0) == id }) else { return }
        let hasDisplayPickers = recordModel?.shouldShowDisplayPickers == true && hudPanel?.isVisible == true && NSScreen.screens.count > 1
        if let p = hudPanel, p.screen != screen, let rm = recordModel {
            place(p, on: screen, height: rm.hudPanelHeight(), animated: hasDisplayPickers)
        }
        if hasDisplayPickers {
            for p in displayPickerPanels {
                p.contentView?.needsDisplay = true
            }
            hudPanel?.orderFrontRegardless()
        } else {
            flash(screen)
        }
        if let rm = recordModel, hudPanel?.isVisible == true, rm.phase == .idle, rm.source == .area, rm.areaDisplay != id {
            rm.areaRect = nil
            showAreaOverlay()
            hudPanel?.orderFrontRegardless()
        }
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

    private func phaseChanged(_ phase: RecordModel.Phase) {
        resizeHUDIfNeeded()
        guard let rm = recordModel else { return }
        if phase != .idle {
            rm.hoveredWindow = nil
            hideOverlays()
        } else if hudPanel?.isVisible == true {
            sourceChanged(rm.source)
        }
    }

    private func sourceChanged(_ s: RecordModel.Source) {
        guard let rm = recordModel, rm.phase == .idle, hudPanel?.isVisible == true else {
            hideOverlays()
            return
        }
        if s != .window {
            windowPickerRefreshTask?.cancel()
            windowPickerRefreshTask = nil
        }
        switch s {
        case .area:
            for p in windowPickerPanels { p.orderOut(nil) }
            for p in displayPickerPanels { p.orderOut(nil) }
            rm.hoveredWindow = nil
            showAreaOverlay()
        case .window:
            overlayPanel?.orderOut(nil)
            for p in displayPickerPanels { p.orderOut(nil) }
            showWindowPickers()
            if windowPickerRefreshTask == nil {
                windowPickerRefreshTask = Task { [weak self, weak rm] in
                    while !Task.isCancelled {
                        try? await Task.sleep(for: .seconds(1))
                        guard !Task.isCancelled, let self, let rm,
                              rm.phase == .idle, rm.source == .window, self.hudPanel?.isVisible == true else { break }
                        await rm.refreshTargets()
                    }
                }
            }
        case .display:
            overlayPanel?.orderOut(nil)
            for p in windowPickerPanels { p.orderOut(nil) }
            rm.hoveredWindow = nil
            if rm.shouldShowDisplayPickers {
                showDisplayPickers()
            } else {
                for p in displayPickerPanels { p.orderOut(nil) }
            }
        case .cameraOnly:
            hideOverlays()
        }
        hudPanel?.orderFrontRegardless()
    }

    private func makeOverlayPanel(frame: NSRect) -> OverlayPanel {
        let p = OverlayPanel(contentRect: frame, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        p.title = "LaochenAreaOverlay"   // excluded from recordings, like the HUD
        p.level = NSWindow.Level(rawValue: NSWindow.Level.floating.rawValue - 1)
        p.acceptsMouseMovedEvents = true
        p.isOpaque = false
        p.backgroundColor = .clear
        p.hasShadow = false
        p.hidesOnDeactivate = false
        p.isReleasedWhenClosed = false
        p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        return p
    }

    private func showAreaOverlay() {
        guard let rm = recordModel else { return }
        let mouse = NSEvent.mouseLocation
        let screen = rm.selectedDisplay.flatMap { id in NSScreen.screens.first(where: { Self.displayID(of: $0) == id }) }
            ?? NSScreen.screens.first(where: { $0.frame.contains(mouse) })
            ?? NSScreen.main
        guard let screen else { return }
        rm.areaDisplay = Self.displayID(of: screen)
        let p = overlayPanel ?? makeOverlayPanel(frame: screen.frame)
        p.title = "LaochenAreaOverlay"
        p.setFrame(screen.frame, display: true)
        p.level = NSWindow.Level(rawValue: NSWindow.Level.floating.rawValue - 1)
        p.acceptsMouseMovedEvents = true
        let view = AreaOverlayNSView(frame: NSRect(origin: .zero, size: screen.frame.size), model: rm,
                                     onCancel: { [weak self] in self?.hideRecord() })
        p.contentView = view
        p.makeKeyAndOrderFront(nil)
        p.orderFrontRegardless()
        p.makeFirstResponder(view)
        overlayPanel = p
        hudPanel?.orderFrontRegardless()
    }

    private func showWindowPickers() {
        guard let rm = recordModel else { return }
        let screens = NSScreen.screens
        guard !screens.isEmpty else { return }
        let mainHeight = screens.first(where: { $0.frame.origin == .zero })?.frame.height ?? screens[0].frame.height
        let mouse = NSEvent.mouseLocation
        let globalMouse = WindowPickerGeometry.cgPoint(fromAppKit: mouse, mainDisplayHeight: mainHeight)
        rm.hoveredWindow = WindowPickerGeometry.hitTest(globalPoint: globalMouse, windows: rm.windows)?.id

        // Reuse existing panels when screen count matches, otherwise rebuild.
        if windowPickerPanels.count != screens.count {
            for p in windowPickerPanels { p.orderOut(nil); p.contentView = nil }
            windowPickerPanels = screens.map { makeOverlayPanel(frame: $0.frame) }
        }

        var keyPanel: OverlayPanel?
        for (index, screen) in screens.enumerated() {
            let p = windowPickerPanels[index]
            p.title = "LaochenAreaOverlay"
            p.setFrame(screen.frame, display: true)
            p.level = NSWindow.Level(rawValue: NSWindow.Level.floating.rawValue - 1)
            p.acceptsMouseMovedEvents = true
            let cgFrame = WindowPickerGeometry.cgFrame(for: screen.frame, mainDisplayHeight: mainHeight)
            let view = WindowPickerNSView(
                frame: NSRect(origin: .zero, size: screen.frame.size),
                screenCGFrame: cgFrame,
                model: rm,
                onHover: { [weak self] id in
                    self?.recordModel?.hoveredWindow = id
                    self?.redrawWindowPickers()
                },
                onSelect: { [weak self] id in
                    self?.recordModel?.selectedWindow = id
                    self?.redrawWindowPickers()
                },
                onCancel: { [weak self] in self?.hideRecord() }
            )
            p.contentView = view
            p.orderFrontRegardless()
            if screen.frame.contains(mouse) { keyPanel = p }
        }
        (keyPanel ?? windowPickerPanels.first)?.makeKeyAndOrderFront(nil)
        hudPanel?.orderFrontRegardless()
    }

    private func targetsUpdated() {
        guard let rm = recordModel, rm.phase == .idle, hudPanel?.isVisible == true else { return }
        switch rm.source {
        case .window:
            let screens = NSScreen.screens
            if !screens.isEmpty {
                let mainHeight = screens.first(where: { $0.frame.origin == .zero })?.frame.height ?? screens[0].frame.height
                let point = WindowPickerGeometry.cgPoint(fromAppKit: NSEvent.mouseLocation, mainDisplayHeight: mainHeight)
                rm.hoveredWindow = WindowPickerGeometry.hitTest(globalPoint: point, windows: rm.windows)?.id
            }
            redrawWindowPickers()
        case .display:
            if rm.shouldShowDisplayPickers {
                showDisplayPickers()
            } else {
                for p in displayPickerPanels { p.orderOut(nil) }
            }
        case .area:
            break
        case .cameraOnly:
            hideOverlays()
        }
    }

    private func showDisplayPickers() {
        guard let rm = recordModel, rm.shouldShowDisplayPickers, hudPanel?.isVisible == true else {
            for p in displayPickerPanels { p.orderOut(nil) }
            return
        }
        let screens = NSScreen.screens
        guard screens.count > 1 else {
            for p in displayPickerPanels { p.orderOut(nil) }
            return
        }
        let mouse = NSEvent.mouseLocation
        let matches = displayPickerPanels.count == screens.count
            && zip(displayPickerPanels, screens).allSatisfy { p, s in
                (p.contentView as? DisplayPickerNSView)?.displayID == Self.displayID(of: s)
            }

        if matches {
            let wasHidden = displayPickerPanels.first?.isVisible != true
            var keyPanel: OverlayPanel?
            for (p, screen) in zip(displayPickerPanels, screens) {
                p.title = "LaochenAreaOverlay"
                p.setFrame(screen.frame, display: true)
                p.level = NSWindow.Level(rawValue: NSWindow.Level.floating.rawValue - 1)
                p.acceptsMouseMovedEvents = true
                if let view = p.contentView as? DisplayPickerNSView, let id = Self.displayID(of: screen) {
                    view.displayTarget = rm.displays.first(where: { $0.id == id })
                    view.needsDisplay = true
                }
                p.orderFrontRegardless()
                if screen.frame.contains(mouse) { keyPanel = p }
            }
            if wasHidden {
                (keyPanel ?? displayPickerPanels.first)?.makeKeyAndOrderFront(nil)
            }
            hudPanel?.orderFrontRegardless()
            return
        }

        for p in displayPickerPanels { p.orderOut(nil); p.contentView = nil }
        displayPickerPanels = screens.map { makeOverlayPanel(frame: $0.frame) }

        var keyPanel: OverlayPanel?
        for (index, screen) in screens.enumerated() {
            let p = displayPickerPanels[index]
            p.title = "LaochenAreaOverlay"
            p.setFrame(screen.frame, display: true)
            p.level = NSWindow.Level(rawValue: NSWindow.Level.floating.rawValue - 1)
            p.acceptsMouseMovedEvents = true
            let id = Self.displayID(of: screen) ?? UInt32(index)
            let scale = screen.backingScaleFactor
            let fallbackPixelSize = [Int((screen.frame.width * scale).rounded()), Int((screen.frame.height * scale).rounded())]
            let view = DisplayPickerNSView(
                frame: NSRect(origin: .zero, size: screen.frame.size),
                displayID: id,
                displayTarget: rm.displays.first(where: { $0.id == id }),
                fallbackName: screen.localizedName,
                fallbackPixelSize: fallbackPixelSize,
                isMainScreen: screen.frame.origin == .zero,
                initialHover: screen.frame.contains(mouse),
                model: rm,
                onSelect: { [weak self] chosen in
                    self?.recordModel?.selectedDisplay = chosen
                },
                onCancel: { [weak self] in self?.hideRecord() }
            )
            p.contentView = view
            p.orderFrontRegardless()
            if screen.frame.contains(mouse) { keyPanel = p }
        }
        (keyPanel ?? displayPickerPanels.first)?.makeKeyAndOrderFront(nil)
        hudPanel?.orderFrontRegardless()
    }

    private func redrawWindowPickers() {
        if let rm = recordModel, rm.phase == .idle, rm.source == .window, rm.hoveredWindow == nil {
            let screens = NSScreen.screens
            if !screens.isEmpty {
                let mainHeight = screens.first(where: { $0.frame.origin == .zero })?.frame.height ?? screens[0].frame.height
                let globalMouse = WindowPickerGeometry.cgPoint(fromAppKit: NSEvent.mouseLocation, mainDisplayHeight: mainHeight)
                rm.hoveredWindow = WindowPickerGeometry.hitTest(globalPoint: globalMouse, windows: rm.windows)?.id
            }
        }
        for p in windowPickerPanels {
            p.contentView?.needsDisplay = true
        }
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
            guard let self else { return event }
            if event.keyCode == 53,
               let win = event.window,
               win === self.hudPanel || win === self.overlayPanel
                   || self.windowPickerPanels.contains(where: { $0 === win })
                   || self.displayPickerPanels.contains(where: { $0 === win }) {
                if let rm = self.recordModel {
                    if case .countdown = rm.phase {
                        rm.cancelCountdown()
                        return nil
                    }
                    if rm.phase == .idle {
                        if rm.cameraDrawerOpen {
                            withAnimation(Motion.spring) {
                                rm.cameraDrawerOpen = false
                            }
                        } else if win === self.overlayPanel, let areaView = win.contentView as? AreaOverlayNSView {
                            areaView.cancelDragOrDismiss()
                        } else {
                            self.hideRecord()
                        }
                        return nil
                    }
                }
            }
            guard event.window === self.editorWindow else { return event }
            if event.window?.firstResponder is NSText { return event }
            if self.isLibraryVisible { return self.libraryKey(event) }
            guard let editor = self.currentEditor else { return event }
            let modifiers = event.modifierFlags.intersection([.command, .control, .option, .shift])
            if modifiers == .command, editor.exportModel == nil, editor.overlay == .none {
                switch event.keyCode {
                case 8 where editor.canCopyEffect: editor.copyEffect(); return nil
                case 9 where editor.hasEffectClipboard: editor.pasteEffect(); return nil
                case 2 where editor.canCopyEffect: editor.duplicateEffect(); return nil
                default: break
                }
            }
            guard modifiers.intersection([.command, .control, .option]).isEmpty else { return event }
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
            case 12: self.trimLeft(); return nil
            case 13: self.trimRight(); return nil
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
            CommandGroup(after: .appInfo) {
                Button("安装命令行工具 (laochen)…") {
                    CLIInstaller.presentInstaller()
                }
            }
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
