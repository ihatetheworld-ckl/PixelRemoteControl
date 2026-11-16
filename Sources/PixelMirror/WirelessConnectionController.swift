import AppKit
import PixelMirrorCore

@MainActor
final class WirelessConnectionController: NSWindowController, NSWindowDelegate {
    private let mode = NSSegmentedControl(labels: ["已配对连接", "首次配对"], trackingMode: .selectOne, target: nil, action: nil)
    private let discovered = NSPopUpButton()
    private let connectionAddress = NSTextField()
    private let pairingAddress = NSTextField()
    private let pairingCode = NSSecureTextField()
    private let explanation = NSTextField(wrappingLabelWithString: "")
    private let status = NSTextField(wrappingLabelWithString: "")
    private let scanButton = NSButton(title: "重新发现", target: nil, action: nil)
    private let connectButton = NSButton(title: "连接镜像", target: nil, action: nil)
    private let cancelButton = NSButton(title: "取消", target: nil, action: nil)
    private let progress = NSProgressIndicator()
    private let onConnected: (WirelessConnection) -> Void
    private var services: [ADBWirelessService] = []
    private var token = CancellationToken()
    private var task: Task<Void, Never>?
    private var busy = false

    init(onConnected: @escaping (WirelessConnection) -> Void) {
        self.onConnected = onConnected
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 580, height: 520),
            styleMask: [.titled, .closable], backing: .buffered, defer: false)
        window.title = "无线连接 Pixel"
        window.isReleasedWhenClosed = false
        super.init(window: window)
        window.delegate = self
        window.center()
        mode.selectedSegment = 0
        mode.target = self; mode.action = #selector(modeChanged)
        discovered.target = self; discovered.action = #selector(serviceChanged)
        discovered.addItem(withTitle: "手动输入手机显示的地址")
        connectionAddress.placeholderString = "例如 192.168.1.20:37000"
        pairingAddress.placeholderString = "手机配对弹窗中的 IP 地址和端口"
        pairingCode.placeholderString = "6 位配对码"
        connectionAddress.setAccessibilityLabel("无线连接地址")
        pairingAddress.setAccessibilityLabel("无线配对地址")
        pairingCode.setAccessibilityLabel("无线配对码")
        explanation.textColor = .secondaryLabelColor
        explanation.font = .systemFont(ofSize: 12)
        status.font = .systemFont(ofSize: 12)
        status.maximumNumberOfLines = 4
        progress.style = .spinning; progress.controlSize = .small; progress.isDisplayedWhenStopped = false
        for (button, action) in [(scanButton, #selector(scan)), (connectButton, #selector(connect)), (cancelButton, #selector(cancel))] {
            button.target = self; button.action = action; button.bezelStyle = .rounded
        }
        connectButton.keyEquivalent = "\r"; cancelButton.keyEquivalent = "\u{1b}"
        let form = NSGridView(views: [
            [NSTextField(labelWithString: "发现的设备"), discovered],
            [NSTextField(labelWithString: "连接地址"), connectionAddress],
            [NSTextField(labelWithString: "配对地址"), pairingAddress],
            [NSTextField(labelWithString: "配对码"), pairingCode]
        ])
        form.rowSpacing = 12; form.columnSpacing = 14
        form.column(at: 0).xPlacement = .trailing
        form.column(at: 1).xPlacement = .fill
        let buttons = NSStackView(views: [progress, scanButton, NSView(), cancelButton, connectButton])
        buttons.orientation = .horizontal; buttons.spacing = 10
        let stack = NSStackView(views: [mode, explanation, form, status, buttons])
        stack.orientation = .vertical; stack.alignment = .leading; stack.spacing = 18
        guard let content = window.contentView else { return }
        content.addSubview(stack); stack.translatesAutoresizingMaskIntoConstraints = false
        for view in [explanation, form, status, buttons] {
            view.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true
        }
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 24),
            stack.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -24),
            stack.topAnchor.constraint(equalTo: content.topAnchor, constant: 24),
            stack.bottomAnchor.constraint(lessThanOrEqualTo: content.bottomAnchor, constant: -24),
            status.heightAnchor.constraint(greaterThanOrEqualToConstant: 54),
            discovered.widthAnchor.constraint(greaterThanOrEqualToConstant: 350)
        ])
        modeChanged()
        scan()
    }
    required init?(coder: NSCoder) { nil }

    @objc private func modeChanged() {
        let pair = mode.selectedSegment == 1
        explanation.stringValue = pair
            ? "手机与 Mac 连接同一 Wi-Fi。在 Pixel「开发者选项 → 无线调试 → 使用配对码配对设备」查看配对地址和六位码。连接地址请使用无线调试主页显示的地址，两个端口通常不同。"
            : "手机与 Mac 连接同一 Wi-Fi，并开启「开发者选项 → 无线调试」。已配对的手机可直接连接；首次使用请选择「首次配对」。成功后会切换当前镜像。"
        pairingAddress.isEnabled = pair && !busy
        pairingCode.isEnabled = pair && !busy
        connectButton.title = pair ? "配对并连接" : "连接镜像"
        if !pair { pairingCode.stringValue = "" }
    }

    private func setBusy(_ busy: Bool) {
        self.busy = busy
        mode.isEnabled = !busy; discovered.isEnabled = !busy
        scanButton.isEnabled = !busy; connectButton.isEnabled = !busy; connectionAddress.isEnabled = !busy
        modeChanged()
        if busy { progress.startAnimation(nil) } else { progress.stopAnimation(nil) }
    }

    @objc private func serviceChanged() {
        guard discovered.indexOfSelectedItem > 0 else { return }
        let connections = services.filter { $0.kind == .connect }
        let index = discovered.indexOfSelectedItem - 1
        guard connections.indices.contains(index) else { return }
        let endpoint = connections[index].endpoint
        connectionAddress.stringValue = endpoint.address
        if let pair = services.first(where: { $0.kind == .pairing && $0.endpoint.host == endpoint.host }) {
            pairingAddress.stringValue = pair.endpoint.address
        }
    }

    @objc private func scan() {
        guard !busy else { return }
        token = CancellationToken(); let operationToken = token
        setBusy(true); status.stringValue = "正在发现无线 Pixel…"
        task = Task { [weak self] in
            guard let self else { return }
            defer { self.setBusy(false) }
            do {
                let found = try await Task.detached {
                    try ADBTools.discover().wirelessServices(token: operationToken)
                }.value
                guard !Task.isCancelled else { return }
                services = found
                discovered.removeAllItems(); discovered.addItem(withTitle: "手动输入手机显示的地址")
                for service in found where service.kind == .connect {
                    discovered.addItem(withTitle: "\(service.name) · \(service.endpoint.address)")
                }
                if connectionAddress.stringValue.isEmpty, discovered.numberOfItems > 1 {
                    discovered.selectItem(at: 1); serviceChanged()
                }
                if pairingAddress.stringValue.isEmpty, let pair = found.first(where: { $0.kind == .pairing }) {
                    pairingAddress.stringValue = pair.endpoint.address
                }
                status.stringValue = found.contains(where: { $0.kind == .connect })
                    ? "已发现无线服务。请选择对应设备并连接。" : "暂未发现无线服务，可手动填写手机显示的地址。"
            } catch {
                if !Task.isCancelled { status.stringValue = "自动发现暂不可用，可手动输入地址。\n\(error.localizedDescription)" }
            }
        }
    }

    @objc private func connect() {
        guard !busy else { return }
        do {
            let endpoint = try WirelessEndpoint(connectionAddress.stringValue)
            let pairEndpoint = mode.selectedSegment == 1 ? try WirelessEndpoint(pairingAddress.stringValue) : nil
            let code = pairingCode.stringValue
            pairingCode.stringValue = ""
            token = CancellationToken(); let operationToken = token
            setBusy(true); status.stringValue = pairEndpoint == nil ? "正在连接无线 Pixel…" : "正在配对并连接…"
            task = Task { [weak self] in
                guard let self else { return }
                defer { self.setBusy(false) }
                do {
                    let adb = try await Task.detached { try ADBTools.discover() }.value
                    if let pairEndpoint {
                        try await Task.detached { try adb.pairWireless(pairEndpoint, code: code, token: operationToken) }.value
                        guard !Task.isCancelled else { return }
                        mode.selectedSegment = 0; modeChanged()
                        status.stringValue = "配对成功，正在连接无线 Pixel…"
                    }
                    let result = try await Task.detached {
                        try operationToken.check()
                        return try adb.connectWireless(endpoint, token: operationToken)
                    }.value
                    guard !Task.isCancelled else { return }
                    onConnected(result)
                    close()
                } catch {
                    if !Task.isCancelled { status.stringValue = error.localizedDescription }
                }
            }
        } catch { status.stringValue = error.localizedDescription }
    }
    @objc private func cancel() { close() }
    func windowWillClose(_ notification: Notification) {
        task?.cancel(); token.cancel(); pairingCode.stringValue = ""
    }
}
