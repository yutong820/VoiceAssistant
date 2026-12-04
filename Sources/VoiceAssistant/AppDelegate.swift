import AppKit
import AVFoundation
import ServiceManagement

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate {
    private var config = AppConfig.load()
    private let hotkey = HotkeyMonitor()
    private let recorder = AudioRecorder()
    private let transcriber = Transcriber()
    private let overlay = OverlayController()

    private var statusItem: NSStatusItem!
    private var statusText = ""
    private var launchAtLoginItem: NSMenuItem?
    private var modelReady = false
    private var accessibilityTimer: Timer?
    private var dictation: DictationSession?
    private static let recordingFormatter: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "yyyyMMdd-HHmmss"
        return f
    }()

    /// The listening overlay appears only after the key has been held this long, so that using the
    /// hotkey for normal typing (e.g. Option+G for @ on Swiss keyboards) doesn't flash it.
    private let overlayDelay: TimeInterval = 0.25

    func applicationDidFinishLaunching(_ notification: Notification) {
        UILanguage.apply(config)
        Log.write("Launch v\(AppInfo.version). Config: model=\(config.model) languages=\(config.languages) hotkey=\(config.hotkey) mode=\(config.mode)")
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        setIcon("mic")
        rebuildMenu()
        setUpHotkey()
        recorder.onLevel = { [weak self] level in
            Task { @MainActor in self?.overlay.model.level = level }
        }
        checkPermissions(prompt: true)
        if AVCaptureDevice.authorizationStatus(for: .audio) == .authorized { recorder.warmUp() }
        loadModel()
    }

    // MARK: - Menu bar

    private func rebuildMenu() {
        let menu = NSMenu()
        menu.delegate = self
        let status = NSMenuItem(title: statusText, action: nil, keyEquivalent: "")
        status.isEnabled = false
        menu.addItem(status)
        menu.addItem(.separator())
        menu.addItem(item(tr("打开配置文件", "Open Settings File"), #selector(openConfig)))
        menu.addItem(item(tr("重新加载配置", "Reload Settings"), #selector(reloadConfig)))
        menu.addItem(item(tr("检查权限", "Check Permissions"), #selector(checkPermissionsFromMenu)))
        let login = item(tr("开机自动启动", "Launch at Login"), #selector(toggleLaunchAtLogin))
        launchAtLoginItem = login
        menu.addItem(login)
        menu.addItem(item(tr("打开日志", "Open Log"), #selector(openLog)))
        menu.addItem(.separator())
        let version = NSMenuItem(title: "VoiceAssistant \(AppInfo.version)", action: nil, keyEquivalent: "")
        version.isEnabled = false
        menu.addItem(version)
        menu.addItem(item(tr("退出", "Quit"), #selector(quit), key: "q"))
        statusItem.menu = menu
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.items.first?.title = statusText
        launchAtLoginItem?.state = SMAppService.mainApp.status == .enabled ? .on : .off
    }

    private func item(_ title: String, _ action: Selector, key: String = "") -> NSMenuItem {
        let item = NSMenuItem(title: title, action: action, keyEquivalent: key)
        item.target = self
        return item
    }

    private func setIcon(_ symbol: String) {
        statusItem.button?.image = NSImage(systemSymbolName: symbol, accessibilityDescription: "VoiceAssistant")
    }

    private func setStatus(_ text: String) {
        statusText = text
        statusItem.menu?.items.first?.title = text
    }

    private var hotkeyName: String {
        switch config.hotkey {
        case "rightCommand": return tr("右 ⌘", "right ⌘")
        case "fn": return "fn"
        default: return tr("右 ⌥", "right ⌥")
        }
    }

    private var readyText: String {
        if config.mode == "toggle" {
            return tr("就绪：按一下\(hotkeyName)开始，再按一下结束", "Ready: press \(hotkeyName) to start, again to stop")
        }
        return tr("就绪：按住\(hotkeyName)说话，松开插入", "Ready: hold \(hotkeyName), speak, release to insert")
    }

    private var accessibilityHint: String {
        tr("需要辅助功能权限：系统设置 → 隐私与安全性 → 辅助功能",
           "Needs Accessibility: System Settings → Privacy & Security → Accessibility")
    }

    // MARK: - Model

    private func loadModel() {
        modelReady = false
        setStatus(tr("正在加载模型…", "Loading model…"))
        setIcon("arrow.down.circle")
        let config = self.config
        let started = Date()
        let lastShown = LockedValue(-1)
        Task {
            do {
                try await transcriber.load(config: config) { [weak self] fraction in
                    let percent = Int(fraction * 100)
                    guard lastShown.exchange(percent) != percent else { return }
                    Task { @MainActor in self?.showDownloadProgress(percent) }
                }
                Log.write(String(format: "Model loaded in %.1fs", Date().timeIntervalSince(started)))
                modelReady = true
                setIcon("mic")
                if AXIsProcessTrusted() {
                    setStatus(readyText)
                    overlay.show(.message(tr("语音输入已就绪", "Voice input is ready"), isError: false), autoHideAfter: 1.5)
                } else {
                    setStatus(accessibilityHint)
                    overlay.show(.message(tr("模型已就绪，请开启辅助功能权限", "Model ready: please allow Accessibility"),
                                          isError: true), autoHideAfter: 3)
                }
            } catch {
                Log.write("Model load failed: \(error)")
                setStatus(tr("模型加载失败：", "Model failed to load: ") + error.localizedDescription)
                setIcon("exclamationmark.triangle")
            }
        }
    }

    private var announcedDownload = false

    private func showDownloadProgress(_ percent: Int) {
        guard !modelReady else { return }
        setStatus(tr("首次使用，正在下载语音模型（约 1.6 GB）… \(percent)%",
                     "First run: downloading the speech model (about 1.6 GB)… \(percent)%"))
        if !announcedDownload {
            announcedDownload = true
            overlay.show(.message(tr("首次使用：正在下载语音模型，进度见菜单栏图标",
                                     "First run: downloading the speech model, see the menu bar icon for progress"),
                                  isError: false), autoHideAfter: 4)
        }
    }

    // MARK: - Hotkey → record → transcribe → paste

    private func setUpHotkey() {
        hotkey.onPress = { [weak self] in
            guard let self else { return }
            if self.config.mode == "toggle" {
                self.recorder.isRecording ? self.finishRecording() : self.startRecording()
            } else {
                self.startRecording()
            }
        }
        hotkey.onRelease = { [weak self] in
            guard let self, self.config.mode != "toggle" else { return }
            self.finishRecording()
        }
        hotkey.onCancel = { [weak self] in
            guard let self, self.config.mode != "toggle", self.recorder.isRecording else { return }
            _ = self.recorder.stop()
            self.dictation?.cancel()
            self.dictation = nil
            self.overlay.hide()
            self.setIcon("mic")
            Log.write("Cancelled: another key was pressed with the hotkey")
        }
        hotkey.start(key: HotkeyMonitor.Key(rawValue: config.hotkey) ?? .rightOption)
    }

    private func startRecording() {
        guard !recorder.isRecording else { return }
        guard modelReady else {
            overlay.show(.message(tr("模型还在加载，请稍等", "The model is still loading, please wait"), isError: true),
                         autoHideAfter: 1.5)
            return
        }
        guard AVCaptureDevice.authorizationStatus(for: .audio) == .authorized else {
            requestMicrophone()
            overlay.show(.message(tr("需要麦克风权限", "Microphone permission needed"), isError: true), autoHideAfter: 2)
            return
        }
        do {
            let startCall = Date()
            try recorder.start()
            Log.write(String(format: "Recorder started in %.0f ms", Date().timeIntervalSince(startCall) * 1000))
            overlay.model.level = 0
            overlay.model.text = ""
            let session = DictationSession(recorder: recorder, transcriber: transcriber, config: config)
            session.onPreview = { [weak self] text in
                guard let self, self.recorder.isRecording, !text.isEmpty else { return }
                self.overlay.model.text = text
            }
            dictation = session
            session.start()
            DispatchQueue.main.asyncAfter(deadline: .now() + overlayDelay) { [weak self] in
                guard let self, self.dictation === session, self.recorder.isRecording else { return }
                self.overlay.show(.listening)
                self.setIcon("mic.fill")
            }
        } catch {
            Log.write("Recorder start failed: \(error)")
            overlay.show(.message(tr("录音失败：", "Recording failed: ") + error.localizedDescription, isError: true),
                         autoHideAfter: 2.5)
        }
    }

    private func finishRecording() {
        guard recorder.isRecording else { return }
        let samples = recorder.stop()
        setIcon("mic")
        let duration = Double(samples.count) / AudioRecorder.sampleRate
        if let delay = recorder.firstBufferDelay {
            Log.write(String(format: "Mic first buffer after %.0f ms", delay * 1000))
        }
        guard let session = dictation else { return }
        dictation = nil

        if TextCleaner.isSilent(samples) {
            session.cancel()
            overlay.hide()
            Log.write(String(format: "Skipped silent/short clip (%.2fs)", duration))
            return
        }

        overlay.show(.transcribing)
        let config = self.config
        let started = Date()
        let recordingName = Self.recordingFormatter.string(from: started) + ".wav"
        if config.saveRecordings {
            let url = AppConfig.recordingsDirectory.appendingPathComponent(recordingName)
            DispatchQueue.global(qos: .utility).async {
                try? FileManager.default.createDirectory(at: AppConfig.recordingsDirectory, withIntermediateDirectories: true)
                do { try AudioRecorder.writeWAV(samples, to: url) } catch { Log.write("Saving recording failed: \(error)") }
            }
        }

        Task {
            do {
                let (text, source) = try await session.finish(samples: samples)
                let latency = Date().timeIntervalSince(started)
                let file = config.saveRecordings ? " file=\(recordingName)" : ""
                Log.write(String(format: "audio=%.2fs wait=%.2fs via=%@%@ text=%@", duration, latency, source, file, text))
                guard !text.isEmpty else {
                    overlay.hide()
                    return
                }
                switch TextInserter.insert(text, restoreClipboard: config.restoreClipboard) {
                case .pasted:
                    overlay.hide()
                case .leftOnClipboard:
                    overlay.show(.message(tr("密码框不能自动输入，文字已复制到剪贴板",
                                             "Password fields block typing: the text is on the clipboard"),
                                          isError: true), autoHideAfter: 2.5)
                }
            } catch {
                Log.write("Transcription failed: \(error)")
                overlay.show(.message(tr("识别失败：", "Transcription failed: ") + error.localizedDescription, isError: true),
                             autoHideAfter: 2.5)
            }
        }
    }

    // MARK: - Permissions

    @discardableResult
    private func checkPermissions(prompt: Bool) -> Bool {
        let options = [kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: prompt] as CFDictionary
        let accessibility = AXIsProcessTrustedWithOptions(options)
        let mic = AVCaptureDevice.authorizationStatus(for: .audio)
        if mic == .notDetermined && prompt { requestMicrophone() }
        Log.write("Permissions: accessibility=\(accessibility) microphone=\(mic.rawValue)")
        if !accessibility {
            setStatus(accessibilityHint)
            waitForAccessibility()
        }
        return accessibility && mic == .authorized
    }

    /// Global key monitors only receive events once the app is trusted, so re-register them
    /// as soon as the user flips the switch instead of requiring a relaunch.
    private func waitForAccessibility() {
        guard accessibilityTimer == nil else { return }
        accessibilityTimer = Timer.scheduledTimer(withTimeInterval: 1.5, repeats: true) { [weak self] timer in
            guard AXIsProcessTrusted() else { return }
            timer.invalidate()
            Task { @MainActor in
                guard let self else { return }
                self.accessibilityTimer = nil
                Log.write("Accessibility granted, re-registering hotkey")
                self.hotkey.start(key: HotkeyMonitor.Key(rawValue: self.config.hotkey) ?? .rightOption)
                self.setStatus(self.modelReady ? self.readyText : tr("辅助功能已开启，等待模型加载…",
                                                                     "Accessibility allowed, waiting for the model…"))
                self.overlay.show(.message(tr("辅助功能权限已开启", "Accessibility allowed"), isError: false),
                                  autoHideAfter: 1.5)
            }
        }
    }

    private func requestMicrophone() {
        AVCaptureDevice.requestAccess(for: .audio) { [weak self] granted in
            Log.write("Microphone permission granted=\(granted)")
            if granted { Task { @MainActor in self?.recorder.warmUp() } }
        }
    }

    // MARK: - Menu actions

    @objc private func openConfig() {
        config.save() // make sure the file exists and shows every option
        NSWorkspace.shared.open(AppConfig.fileURL)
    }

    @objc private func reloadConfig() {
        let old = config
        config = AppConfig.load()
        UILanguage.apply(config)
        rebuildMenu()
        hotkey.start(key: HotkeyMonitor.Key(rawValue: config.hotkey) ?? .rightOption)
        if old.model != config.model || old.encoderCompute != config.encoderCompute {
            loadModel()
        } else if modelReady {
            setStatus(AXIsProcessTrusted() ? readyText : accessibilityHint)
        }
        overlay.show(.message(tr("配置已重新加载", "Settings reloaded"), isError: false), autoHideAfter: 1.2)
    }

    @objc private func checkPermissionsFromMenu() {
        let ok = checkPermissions(prompt: true)
        if ok {
            overlay.show(.message(tr("权限都已开启", "All permissions granted"), isError: false), autoHideAfter: 1.5)
            if modelReady { setStatus(readyText) }
        } else {
            NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility")!)
        }
    }

    @objc private func toggleLaunchAtLogin() {
        let service = SMAppService.mainApp
        do {
            if service.status == .enabled {
                try service.unregister()
            } else {
                try service.register()
            }
            Log.write("Launch at login: \(service.status == .enabled)")
        } catch {
            Log.write("Launch at login change failed: \(error)")
            overlay.show(.message(tr("设置开机启动失败：", "Could not change Launch at Login: ") + error.localizedDescription,
                                  isError: true), autoHideAfter: 3)
        }
    }

    @objc private func openLog() {
        NSWorkspace.shared.open(Log.url)
    }

    @objc private func quit() {
        NSApp.terminate(nil)
    }
}

/// Minimal lock-protected value for callbacks that arrive on background threads.
final class LockedValue<T>: @unchecked Sendable {
    private let lock = NSLock()
    private var value: T
    init(_ value: T) { self.value = value }
    /// Stores `newValue` and returns the previous value.
    func exchange(_ newValue: T) -> T {
        lock.withLock {
            let old = value
            value = newValue
            return old
        }
    }
}
