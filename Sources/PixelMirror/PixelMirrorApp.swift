import AppKit
import Combine
import QuartzCore
import PixelMirrorCore
import PixelMirrorMac

@main
enum PixelMirrorApp {
    @MainActor static func main() {
        let app = NSApplication.shared
        let delegate = MirrorAppDelegate()
        app.setActivationPolicy(.regular)
        app.delegate = delegate
        withExtendedLifetime(delegate) { app.run() }
    }
}

@MainActor
final class MirrorAppDelegate: NSObject, NSApplicationDelegate {
    private var controller: MirrorWindowController?
    private var adaptiveIcon: AdaptiveAppIcon?
    func applicationDidFinishLaunching(_ notification: Notification) {
        adaptiveIcon = AdaptiveAppIcon()
        let controller = MirrorWindowController()
        self.controller = controller
        installMenus(controller)
        controller.showWindow(nil)
        NSApp.activate(ignoringOtherApps: true)
    }
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply { .terminateNow }
    func applicationWillTerminate(_ notification: Notification) { controller?.model.disconnect() }

    private func installMenus(_ controller: MirrorWindowController) {
        let bar = NSMenu()
        let app = NSMenuItem(); bar.addItem(app)
        let application = NSMenu(title: "Pixel Mirror")
        application.addItem(withTitle: "关于 Pixel Mirror", action: #selector(NSApplication.orderFrontStandardAboutPanel(_:)), keyEquivalent: "")
        application.addItem(.separator())
        application.addItem(withTitle: "隐藏 Pixel Mirror", action: #selector(NSApplication.hide(_:)), keyEquivalent: "h")
        application.addItem(withTitle: "退出 Pixel Mirror", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        for item in application.items where item.action != nil { item.target = NSApp }
        app.submenu = application
        let device = NSMenuItem(title: "设备", action: nil, keyEquivalent: "")
        device.submenu = controller.deviceMenu()
        bar.addItem(device)
        let view = NSMenuItem(title: "窗口", action: nil, keyEquivalent: "")
        let menu = NSMenu(title: "窗口")
        for (title, action, key) in [
            ("主页", #selector(MirrorWindowController.home), "1"),
            ("多任务", #selector(MirrorWindowController.recents), "2"),
            ("返回", #selector(MirrorWindowController.back), "["),
            ("旋转", #selector(MirrorWindowController.rotatePhone), "r"),
            ("最小化", #selector(MirrorWindowController.minimize), "m"),
            ("关闭窗口", #selector(MirrorWindowController.closeWindow), "w")
        ] {
            let item = NSMenuItem(title: title, action: action, keyEquivalent: key); item.target = controller; menu.addItem(item)
        }
        view.submenu = menu; bar.addItem(view)
        let help = NSMenuItem(title: "帮助", action: nil, keyEquivalent: "")
        let helpMenu = NSMenu(title: "帮助")
        let gestures = NSMenuItem(title: "触摸板手势", action: #selector(MirrorWindowController.gestureHelp), keyEquivalent: "")
        gestures.target = controller; helpMenu.addItem(gestures)
        help.submenu = helpMenu; bar.addItem(help)
        NSApp.mainMenu = bar
    }
}

final class PhoneWindow: NSWindow {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { true }
}

@MainActor
final class MirrorWindowController: NSWindowController, NSWindowDelegate, NSUserInterfaceValidations, NSMenuDelegate {
    let model = MirrorModel()
    private let shell: PhoneShellView
    private var observation: AnyCancellable?
    private var lastSize: ScrcpyScreenSize?
    private var resizeAxis = LiveResizeAxis()
    private var wirelessController: WirelessConnectionController?
    private let bezel = PhoneShellView.bezel
    private let toolbarSpace = PhoneShellView.toolbarSpace

    init() {
        shell = PhoneShellView()
        let window = PhoneWindow(contentRect: NSRect(x: 0, y: 0, width: 356, height: 782),
            styleMask: [.borderless, .resizable, .closable, .miniaturizable], backing: .buffered, defer: false)
        window.backgroundColor = .clear
        window.isOpaque = false
        window.hasShadow = true
        window.isReleasedWhenClosed = false
        window.acceptsMouseMovedEvents = true
        window.isMovableByWindowBackground = false
        window.animationBehavior = .documentWindow
        super.init(window: window)
        window.contentView = shell
        window.delegate = self
        window.center()
        shell.controller = self
        model.canvas = shell.canvas
        shell.canvas.send = { [weak model] message in model?.send(message) }
        shell.canvas.onVideoSizeChanged = { [weak self] size in
            guard let self else { return }
            self.applySize(size)
            if self.model.size != size { self.model.size = size }
        }
        observation = model.objectWillChange.sink { [weak self] _ in
            DispatchQueue.main.async { self?.render() }
        }
        render()
    }
    required init?(coder: NSCoder) { nil }
    private func render() {
        window?.title = model.active && !model.replaying ? "\(model.title) · \(model.connectionLabel)" : model.title
        shell.update(model)
        if !model.hasFrame { applySize(model.size) }
    }
    private func fitted(width: CGFloat, size: ScrcpyScreenSize) -> NSSize {
        let ratio = CGFloat(max(1, size.width)) / CGFloat(max(1, size.height))
        let visible = window?.screen?.visibleFrame ?? NSScreen.main?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1200, height: 900)
        let maximumWidth = min(visible.width - 40, (visible.height - 40 - toolbarSpace - 2 * bezel) * ratio + 2 * bezel)
        let minimumWidth: CGFloat = ratio < 1 ? 260 : 430
        let w = max(min(minimumWidth, maximumWidth), min(maximumWidth, width))
        return NSSize(width: w, height: (w - 2 * bezel) / ratio + 2 * bezel + toolbarSpace)
    }
    private func applySize(_ size: ScrcpyScreenSize) {
        guard let window, size.width > 0, size.height > 0, size != lastSize else { return }
        let old = window.frame
        let rotated = lastSize.map { ($0.width > $0.height) != (size.width > size.height) } ?? false
        let proposedWidth = rotated ? old.height - toolbarSpace : old.width
        lastSize = size
        let dimensions = fitted(width: proposedWidth, size: size)
        let visible = window.screen?.visibleFrame ?? NSScreen.main!.visibleFrame
        var frame = NSRect(x: old.midX - dimensions.width / 2, y: old.midY - dimensions.height / 2,
                           width: dimensions.width, height: dimensions.height)
        frame.origin.x = max(visible.minX + 8, min(frame.minX, visible.maxX - frame.width - 8))
        frame.origin.y = max(visible.minY + 8, min(frame.minY, visible.maxY - frame.height - 8))
        window.minSize = fitted(width: size.width > size.height ? 430 : 260, size: size)
        window.setFrame(frame, display: true, animate: false)
        window.invalidateShadow()
    }
    func windowWillResize(_ sender: NSWindow, to frameSize: NSSize) -> NSSize {
        let size = lastSize ?? model.size
        let ratio = CGFloat(max(1, size.width)) / CGFloat(max(1, size.height))
        if !sender.inLiveResize { resizeAxis.reset() }
        let width = resizeAxis.width(proposed: frameSize, current: sender.frame.size,
            ratio: ratio, toolbar: toolbarSpace, bezel: bezel)
        return fitted(width: width, size: size)
    }
    func windowWillStartLiveResize(_ notification: Notification) {
        resizeAxis.reset()
        shell.canvas.cancelPointer()
        shell.setLiveResizing(true)
    }
    func windowDidEndLiveResize(_ notification: Notification) {
        resizeAxis.reset()
        shell.setLiveResizing(false)
    }
    func windowDidResignKey(_ notification: Notification) { shell.canvas.cancelPointer() }
    func windowWillClose(_ notification: Notification) { wirelessController?.close(); model.disconnect() }

    @objc func closeWindow() { window?.close() }
    @objc func minimize() { window?.miniaturize(nil) }
    @objc func zoom() { window?.zoom(nil) }
    @objc func refresh() { model.refresh() }
    @objc func connect() { if model.active { model.disconnect() } else { model.connect() } }
    @objc func disconnect() { model.disconnect() }
    @objc func wireless() {
        if let wirelessController, wirelessController.window?.isVisible == true {
            wirelessController.window?.makeKeyAndOrderFront(nil); return
        }
        let controller = WirelessConnectionController { [weak self] result in self?.model.connectWireless(result) }
        wirelessController = controller
        controller.showWindow(nil)
    }
    @objc func home() { model.key(3) }
    @objc func recents() { model.key(187) }
    @objc func back() { model.key(4) }
    @objc func rotatePhone() { shell.canvas.cancelPointer(); model.send(.rotateDevice) }
    @objc func displayOff() { model.send(.setDisplayPower(on: false)) }
    @objc func displayOn() { model.send(.setDisplayPower(on: true)) }
    @objc func demo() { if !model.active { model.demo() } }
    @objc func gestureHelp() {
        shell.canvas.cancelPointer()
        let alert = NSAlert()
        alert.messageText = "用触摸板操作 Pixel"
        alert.informativeText = "双指上下或左右滑动：滑动手机页面\n双指捏合：缩放照片、地图或网页\n双指旋转：在支持的手机应用中旋转内容\n双指轻点（右键）：返回\n双指双轻点（智能缩放）：在手机上双击\n按住 Shift 滑动：横向滑动\n\n手势作用于鼠标所在位置；系统手势按 macOS 设置生效。"
        alert.addButton(withTitle: "知道了")
        if let window { alert.beginSheetModal(for: window) }
    }
    @objc func chooseDevice(_ sender: NSPopUpButton) { model.selected = sender.selectedItem?.representedObject as? String ?? "" }
    @objc func more(_ sender: NSButton) {
        let menu = deviceMenu()
        shell.withToolbarPinned {
            menu.popUp(positioning: nil, at: NSPoint(x: 0, y: sender.bounds.minY - 5), in: sender)
        }
    }
    func deviceMenu() -> NSMenu {
        let menu = NSMenu(title: "设备")
        menu.delegate = self
        let entries: [(String, Selector)] = [
            ("刷新设备", #selector(refresh)), ("连接所选 Pixel", #selector(connect)), ("无线连接…", #selector(wireless)), ("断开连接", #selector(disconnect)),
            ("返回", #selector(back)), ("主页", #selector(home)), ("多任务", #selector(recents)),
            ("旋转屏幕", #selector(rotatePhone)), ("关闭手机屏幕显示（未锁屏）", #selector(displayOff)),
            ("点亮手机屏幕", #selector(displayOn)), ("播放离线样本", #selector(demo))
        ]
        for (title, action) in entries {
            let item = NSMenuItem(title: title, action: action, keyEquivalent: "")
            item.target = self; menu.addItem(item)
        }
        menu.addItem(.separator())
        let status = NSMenuItem(title: model.status, action: nil, keyEquivalent: ""); status.isEnabled = false; menu.addItem(status)
        return menu
    }
    func menuNeedsUpdate(_ menu: NSMenu) { menu.items.last?.title = model.status }
    func validateUserInterfaceItem(_ item: any NSValidatedUserInterfaceItem) -> Bool {
        switch item.action {
        case #selector(home), #selector(recents), #selector(back), #selector(rotatePhone), #selector(displayOff), #selector(displayOn):
            return model.active && model.hasFrame && !model.replaying
        case #selector(refresh): return !model.active && !model.refreshing
        case #selector(connect): return !model.active && !model.selected.isEmpty
        case #selector(disconnect): return model.active
        case #selector(demo): return !model.active
        default: return true
        }
    }
}

@MainActor
final class PhoneShellView: NSView {
    static let toolbarSpace: CGFloat = 44
    static let bezel: CGFloat = 3
    weak var controller: MirrorWindowController? { didSet { configureActions() } }
    let canvas = MirrorCanvas()
    private let canvasMask = CAShapeLayer()
    private let phoneFrame = ShellChromeView()
    private let placeholder = NSView()
    private let glyph = NSImageView()
    private let title = NSTextField(labelWithString: "Pixel 镜像")
    private let detail = NSTextField(wrappingLabelWithString: "连接 Pixel 以开始。")
    private let devices = NSPopUpButton()
    private let refresh = ToolbarButton()
    private let connect = NSButton(title: "连接", target: nil, action: nil)
    private let wireless = NSButton(title: "通过 Wi-Fi 连接…", target: nil, action: nil)
    private let progress = NSProgressIndicator()
    private let toolbarClip = NSView()
    private let toolbar = DragToolbar()
    private let deviceTitle = NSTextField(labelWithString: "Pixel Mirror")
    private let home = ToolbarButton()
    private let recents = ToolbarButton()
    private let more = ToolbarButton()
    private var traffic: [NSButton] = []
    private var tracking: NSTrackingArea?
    private var listedDevices: [ADBDevice] = []
    private var toolbarRequested = false
    private var toolbarPinned = false
    private var toolbarMotion = ToolbarMotion()
    private var toolbarTimer: Timer?
    private var lastAnimationTime: CFTimeInterval = 0
    private var toolbarRevealTask: Task<Void, Never>?
    private var liveResizing = false

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layerContentsRedrawPolicy = .duringViewResize
        layer?.backgroundColor = NSColor.clear.cgColor
        addSubview(phoneFrame)
        // The outer shell may extend upwards; the phone image itself never moves or scales with it.
        canvas.layer?.mask = canvasMask
        addSubview(canvas)
        addSubview(placeholder)
        glyph.image = NSImage(systemSymbolName: "iphone.gen3", accessibilityDescription: "Pixel")
        glyph.contentTintColor = NSColor(calibratedRed: 0.42, green: 0.71, blue: 0.98, alpha: 1)
        glyph.symbolConfiguration = NSImage.SymbolConfiguration(pointSize: 72, weight: .regular)
        glyph.imageScaling = .scaleProportionallyUpOrDown
        title.font = .systemFont(ofSize: 22, weight: .semibold)
        title.textColor = .white; title.alignment = .center
        detail.font = .systemFont(ofSize: 13)
        detail.textColor = NSColor.white.withAlphaComponent(0.8)
        detail.alignment = .center; detail.maximumNumberOfLines = 4
        devices.font = .systemFont(ofSize: 12)
        devices.setAccessibilityLabel("选择 Pixel")
        refresh.image = NSImage(systemSymbolName: "arrow.clockwise", accessibilityDescription: "刷新设备")
        refresh.toolTip = "刷新设备"; refresh.setAccessibilityLabel("刷新设备")
        connect.bezelStyle = .rounded
        wireless.bezelStyle = .inline
        connect.contentTintColor = .controlAccentColor
        progress.style = .spinning; progress.controlSize = .small; progress.isDisplayedWhenStopped = false
        for view in [glyph, title, detail, devices, refresh, connect, wireless, progress] { placeholder.addSubview(view) }
        toolbar.wantsLayer = true
        toolbar.layer?.backgroundColor = NSColor.clear.cgColor
        toolbarClip.wantsLayer = true
        toolbarClip.layer?.masksToBounds = true
        toolbarClip.isHidden = true
        toolbar.alphaValue = 0
        addSubview(toolbarClip)
        toolbarClip.addSubview(toolbar)
        toolbar.interactionChanged = { [weak self] active in
            self?.toolbarPinned = active
            if active { self?.toolbarRevealTask?.cancel() }
            else { self?.updateHover(nil) }
        }
        for type in [NSWindow.ButtonType.closeButton, .miniaturizeButton, .zoomButton] {
            if let button = NSWindow.standardWindowButton(type, for: .titled) { traffic.append(button); toolbar.addSubview(button) }
        }
        deviceTitle.font = .systemFont(ofSize: 11, weight: .medium)
        deviceTitle.textColor = .white
        deviceTitle.alignment = .center
        deviceTitle.lineBreakMode = .byTruncatingTail
        toolbar.addSubview(deviceTitle)
        for (button, symbol, label) in [(home, "house", "主页"), (recents, "square.stack", "多任务"), (more, "ellipsis", "更多")] {
            button.image = NSImage(systemSymbolName: symbol, accessibilityDescription: label)
            button.toolTip = label; button.setAccessibilityLabel(label)
            toolbar.addSubview(button)
        }
    }
    required init?(coder: NSCoder) { nil }
    override var mouseDownCanMoveWindow: Bool { false }

    private func configureActions() {
        guard let controller else { return }
        let actions: [(NSControl, Selector)] = [
            (refresh, #selector(MirrorWindowController.refresh)), (connect, #selector(MirrorWindowController.connect)),
            (wireless, #selector(MirrorWindowController.wireless)),
            (devices, #selector(MirrorWindowController.chooseDevice(_:))),
            (home, #selector(MirrorWindowController.home)), (recents, #selector(MirrorWindowController.recents)),
            (more, #selector(MirrorWindowController.more(_:)))
        ]
        for (control, action) in actions { control.target = controller; control.action = action }
        for (button, action) in zip(traffic, [#selector(MirrorWindowController.closeWindow), #selector(MirrorWindowController.minimize), #selector(MirrorWindowController.zoom)]) {
            button.target = controller; button.action = action
        }
    }
    func update(_ model: MirrorModel) {
        let showingVideo = model.hasFrame && (model.active || model.replaying)
        canvas.isHidden = !showingVideo
        placeholder.isHidden = showingVideo
        deviceTitle.stringValue = model.active && !model.replaying ? "\(model.title) · \(model.connectionLabel)" : model.title
        title.stringValue = model.active ? "正在连接 Pixel…" : "Pixel 镜像"
        detail.stringValue = model.status
        if listedDevices != model.devices {
            listedDevices = model.devices
            devices.removeAllItems()
            if listedDevices.isEmpty { devices.addItem(withTitle: "选择 Pixel") }
            for device in listedDevices {
                devices.addItem(withTitle: "\(device.model) · \(device.connectionLabel)" + (device.isReady ? "" : " · \(device.state)"))
                devices.lastItem?.representedObject = device.serial
            }
        }
        if let index = devices.itemArray.firstIndex(where: { ($0.representedObject as? String) == model.selected }) { devices.selectItem(at: index) }
        devices.isEnabled = !model.active
        refresh.isEnabled = !model.active && !model.refreshing
        connect.title = model.active ? "取消" : "连接"
        connect.isEnabled = model.active || !model.selected.isEmpty
        home.isEnabled = model.active && !model.replaying
        recents.isEnabled = home.isEnabled
        if model.active && !showingVideo { progress.startAnimation(nil) } else { progress.stopAnimation(nil) }
        needsLayout = true
    }
    override func layout() {
        super.layout()
        // Commit the video, mask, rim and controls together, with no implicit layer animation.
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }
        canvas.frame = phoneBodyRect.insetBy(dx: Self.bezel, dy: Self.bezel)
        canvas.layoutSubtreeIfNeeded()
        let innerRadius = max(0, ShellChromeView.radius(for: phoneBodyRect.size) - Self.bezel)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        canvasMask.frame = canvas.bounds
        canvasMask.path = ShellChromeView.outline(canvas.bounds, top: innerRadius, bottom: innerRadius)
        CATransaction.commit()
        placeholder.frame = phoneBodyRect
        let width = min(260, bounds.width - 32), left = (bounds.width - width) / 2, center = phoneBodyRect.midY
        glyph.frame = NSRect(x: bounds.midX - 34, y: center + 66, width: 68, height: 82)
        title.frame = NSRect(x: left, y: center + 24, width: width, height: 28)
        detail.frame = NSRect(x: left, y: center - 42, width: width, height: 58)
        devices.frame = NSRect(x: left, y: center - 91, width: width - 35, height: 27)
        refresh.frame = NSRect(x: left + width - 28, y: center - 91, width: 28, height: 27)
        connect.frame = NSRect(x: bounds.midX - 70, y: center - 135, width: 140, height: 32)
        wireless.frame = NSRect(x: bounds.midX - 100, y: center - 170, width: 200, height: 24)
        progress.frame = NSRect(x: bounds.midX - 8, y: center - 200, width: 16, height: 16)
        toolbarClip.frame = NSRect(x: 8, y: phoneBodyRect.maxY + 1, width: bounds.width - 16, height: 41)
        applyToolbarProgress()
        for (i, button) in traffic.enumerated() { button.setFrameOrigin(NSPoint(x: 11 + CGFloat(i) * 20, y: 11)) }
        more.frame = NSRect(x: toolbar.bounds.width - 33, y: 4, width: 28, height: 28)
        recents.frame = more.frame.offsetBy(dx: -30, dy: 0)
        home.frame = recents.frame.offsetBy(dx: -30, dy: 0)
        deviceTitle.frame = NSRect(x: 77, y: 10, width: max(0, toolbar.bounds.width - 180), height: 17)
    }
    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let tracking { removeTrackingArea(tracking) }
        let area = NSTrackingArea(rect: .zero, options: [.activeAlways, .inVisibleRect, .mouseMoved, .mouseEnteredAndExited], owner: self)
        tracking = area; addTrackingArea(area)
    }
    override func mouseMoved(with event: NSEvent) { updateHover(event) }
    override func mouseEntered(with event: NSEvent) { updateHover(event) }
    override func mouseExited(with event: NSEvent) { updateHover(event) }
    private func updateHover(_ event: NSEvent?) {
        guard !toolbarPinned, !liveResizing else { return }
        let windowPoint = window?.convertPoint(fromScreen: NSEvent.mouseLocation) ?? event?.locationInWindow ?? .zero
        let point = convert(windowPoint, from: nil)
        setToolbarVisible(bounds.contains(point) && point.y >= phoneBodyRect.maxY - 18)
    }
    private func setToolbarVisible(_ visible: Bool) {
        guard visible != toolbarRequested else { return }
        toolbarRequested = visible
        toolbarRevealTask?.cancel()
        toolbarRevealTask = Task { [weak self] in
            // A short exit grace period makes moving between the rim, buttons and menu forgiving.
            try? await Task.sleep(for: .milliseconds(visible ? 100 : 180))
            guard !Task.isCancelled, let self, self.toolbarRequested == visible else { return }
            self.animateToolbar(visible: visible)
        }
    }

    func withToolbarPinned(_ action: () -> Void) {
        toolbarPinned = true
        toolbarRevealTask?.cancel()
        action()
        toolbarPinned = false
        updateHover(nil)
    }
    func setLiveResizing(_ resizing: Bool) {
        liveResizing = resizing
        if resizing {
            toolbarRevealTask?.cancel()
            stopToolbarTimer()
            toolbarMotion.setExpanded(toolbarRequested)
            toolbarMotion.finish()
            applyToolbarProgress()
        } else {
            needsLayout = true
            updateHover(nil)
        }
    }
    private var phoneBodyRect: NSRect {
        NSRect(x: 0, y: 0, width: bounds.width, height: max(0, bounds.height - Self.toolbarSpace))
    }
    private func animateToolbar(visible: Bool) {
        toolbarMotion.setExpanded(visible)
        if NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
            toolbarMotion.finish()
            stopToolbarTimer()
            applyToolbarProgress()
            return
        }
        guard toolbarTimer == nil, !toolbarMotion.isSettled else { return }
        lastAnimationTime = CACurrentMediaTime()
        let timer = Timer(timeInterval: 1.0 / 120, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.advanceToolbar() }
        }
        timer.tolerance = 0.001
        toolbarTimer = timer
        RunLoop.main.add(timer, forMode: .common)
    }

    private func advanceToolbar() {
        let now = CACurrentMediaTime()
        toolbarMotion.advance(by: now - lastAnimationTime)
        lastAnimationTime = now
        applyToolbarProgress()
        if toolbarMotion.isSettled { stopToolbarTimer() }
    }

    private func applyToolbarProgress() {
        let progress = CGFloat(min(1, max(0, toolbarMotion.position)))
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        phoneFrame.frame = NSRect(x: 0, y: 0, width: bounds.width,
            height: phoneBodyRect.height + Self.toolbarSpace * progress)
        phoneFrame.bodyRadius = ShellChromeView.radius(for: phoneBodyRect.size)
        phoneFrame.reveal = progress
        phoneFrame.updateOutline()
        toolbarClip.setFrameSize(NSSize(width: max(0, bounds.width - 16),
            height: max(0, Self.toolbarSpace * progress - 3)))
        // Controls travel with the new surface and fade in after it starts opening.
        toolbar.frame = NSRect(x: 0, y: -15 + 20 * progress, width: toolbarClip.bounds.width, height: 36)
        let opacity = max(0, min(1, (progress - 0.18) / 0.72))
        toolbar.alphaValue = opacity * opacity * (3 - 2 * opacity)
        toolbarClip.isHidden = progress == 0
        CATransaction.commit()
        if !liveResizing { window?.invalidateShadow() }
    }

    private func stopToolbarTimer() {
        toolbarTimer?.invalidate()
        toolbarTimer = nil
    }

    override func viewWillMove(toWindow newWindow: NSWindow?) {
        if newWindow == nil {
            toolbarRevealTask?.cancel()
            stopToolbarTimer()
        }
        super.viewWillMove(toWindow: newWindow)
    }
}

final class DragToolbar: NSView {
    var interactionChanged: ((Bool) -> Void)?
    override var mouseDownCanMoveWindow: Bool { true }
    override func mouseDown(with event: NSEvent) {
        interactionChanged?(true)
        window?.performDrag(with: event)
        interactionChanged?(false)
    }
}

final class ToolbarButton: NSButton {
    override init(frame: NSRect) {
        super.init(frame: frame)
        isBordered = false
        bezelStyle = .inline
        contentTintColor = .white
        imagePosition = .imageOnly
    }
    required init?(coder: NSCoder) { nil }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}
