import SwiftUI
import AppKit
import UserNotifications
import Speech

@MainActor final class AppLifecycle: NSObject, NSApplicationDelegate {
    static var showMainWindow: (() -> Void)?
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        Self.showMainWindow?()
        return true
    }
}

enum RecognitionEngine: String, CaseIterable, Identifiable {
    case apple, whisperBundled, whisperCustom
    var id: String { rawValue }
    var title: String {
        switch self {
        case .apple: return "苹果系统语音识别（本地）"
        case .whisperBundled: return "Whisper small（内置）"
        case .whisperCustom: return "Whisper（自选 MLX 模型）"
        }
    }
}

@MainActor final class WatchModel: NSObject, ObservableObject, UNUserNotificationCenterDelegate {
    @Published var aliases = UserDefaults.standard.string(forKey: "aliases") ?? ""
    @Published var locale = UserDefaults.standard.string(forKey: "locale") ?? "zh-CN"
    @Published var engine = RecognitionEngine(rawValue: UserDefaults.standard.string(forKey: "recognitionEngine") ?? "apple") ?? .apple {
        didSet { UserDefaults.standard.set(engine.rawValue, forKey: "recognitionEngine") }
    }
    @Published var customModelPath = UserDefaults.standard.string(forKey: "customModelPath") ?? "" {
        didSet { UserDefaults.standard.set(customModelPath, forKey: "customModelPath") }
    }
    var useWhisper: Bool { engine != .apple }

    func chooseModelDirectory() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false; panel.canChooseDirectories = true
        panel.allowsMultipleSelection = false
        panel.message = "选择含 config.json 与 weights.npz 或 weights.safetensors 的 MLX Whisper 模型目录"
        panel.begin { [weak self] result in
            guard result == .OK, let url = panel.url else { return }
            self?.customModelPath = url.path
        }
    }
    @Published var muteMeeting = false
    @Published var meetingMuted = false
    @Published var running = false
    @Published var busy = false
    @Published var status = "尚未监听"
    @Published var context = ""
    @Published var cueText = "还没有点名提醒"
    @Published var cueContext = ""
    @Published var strongCue = false
    @Published var popupActive = false
    @Published var audioSeen: Date?
    @Published var textSeen: Date?
    @Published var testText = "Alex，你方便说一下进度吗？"
    @Published var sound = true
    @Published var notifyMentions = true
    @Published var frontOnCue = UserDefaults.standard.object(forKey: "frontOnCue") as? Bool ?? true {
        didSet { UserDefaults.standard.set(frontOnCue, forKey: "frontOnCue") }
    }
    @Published var notificationStatus = "测试提醒时会申请通知权限"
    @Published var selfTestStatus = "此自检仅测试内置 Whisper；不入会、不采集声音。"
    private let listener = MeetingListener()
    private var buffer = ContextBuffer()
    private var gate = CueGate()
    private var timer: Timer?
    private var lastAudioUI = Date.distantPast
    private var activeAliases: [String] = []
    var aliasList: [String] { aliases.components(separatedBy: CharacterSet(charactersIn: ",，\n")).map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty } }

    override init() {
        super.init()
        UNUserNotificationCenter.current().delegate = self
        Task { await refreshNotificationStatus() }
        listener.onStatus = { [weak self] in self?.status = $0 }
        listener.onFailure = { [weak self] in self?.status = $0; self?.running = false; self?.meetingMuted = false }
        listener.onAudio = { [weak self] in
            guard let self, Date().timeIntervalSince(self.lastAudioUI) > 1 else { return }
            self.lastAudioUI = Date(); self.audioSeen = Date()
        }
        listener.onText = { [weak self] generation, start, segments in self?.consume(generation: generation, start: start, segments: segments) }
        timer = Timer.scheduledTimer(withTimeInterval: 2, repeats: true) { [weak self] _ in
            Task { @MainActor in
                guard let self else { return }
                self.buffer.prune(now: Date()); self.context = self.buffer.text
                if self.running, let last = self.audioSeen, Date().timeIntervalSince(last) > 15 {
                    self.status = "15 秒未收到 Zoom 音频：请检查会议连接；此时无法可靠提醒"
                }
            }
        }
    }

    func refreshNotificationStatus() async {
        let settings = await UNUserNotificationCenter.current().notificationSettings()
        notificationStatus = settings.authorizationStatus == .authorized ? "系统通知已允许（勿扰模式仍可能拦截）" : "系统通知未允许；前台弹窗仍可用"
    }

    func requestNotifications() async {
        do {
            let allowed = try await UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound])
            notificationStatus = allowed ? "系统通知已允许（勿扰模式仍可能拦截）" : "系统通知未允许；应用内仍显示提醒"
        } catch { notificationStatus = "通知不可用：\(error.localizedDescription)" }
    }

    func selfTest() {
        guard !busy, !running else { return }
        busy = true
        Task { @MainActor in
            defer { busy = false }
            guard let resources = Bundle.main.resourceURL else { selfTestStatus = "找不到应用资源。"; return }
            for (name, locale, label) in [("cue.wav", "zh-CN", "中文"), ("cue-en.wav", "en-US", "英文")] {
                selfTestStatus = "正在测试\(label)音频 → 本地识别 → 点名检测…"
                if let error = await AudioSelfTest.runCase(file: resources.appendingPathComponent("SelfTest/\(name)"), locale: locale) {
                    selfTestStatus = "\(label)自检失败：\(error)"; return
                }
            }
            selfTestStatus = "✓ 中英文离线自检通过。下一步：测试系统通知，然后在 Zoom 测试会议验证采集。"
        }
    }

    func start() {
        guard !busy, !running else { return }
        guard !aliasList.isEmpty else { status = "请至少填写一个称呼。"; return }
        if engine == .whisperCustom && customModelPath.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            status = "请先选择 MLX Whisper 模型目录。"; return
        }
        let modelURL = engine == .whisperCustom ? URL(fileURLWithPath: NSString(string: customModelPath).expandingTildeInPath) : nil
        busy = true; status = "正在申请权限并连接 Zoom…"
        activeAliases = aliasList
        UserDefaults.standard.set(aliases, forKey: "aliases")
        UserDefaults.standard.set(locale, forKey: "locale")
        buffer = ContextBuffer(); gate.reset(); context = ""; audioSeen = nil; textSeen = nil
        Task { @MainActor in
            await requestNotifications()
            do {
                try await listener.start(locale: locale, aliases: activeAliases, bundleID: "us.zoom.xos", useWhisper: useWhisper, muteMeeting: muteMeeting, modelOverride: modelURL)
                running = true; meetingMuted = muteMeeting
                audioSeen = Date()
            } catch { status = error.localizedDescription; running = false }
            busy = false
        }
    }

    func stop() {
        guard !busy else { return }
        busy = true
        Task { @MainActor in
            await listener.stop(); running = false; meetingMuted = false; busy = false; status = "已停止监听"
        }
    }

    private func consume(generation: Int, start: Date, segments: [RecognizedToken]) {
        guard !segments.isEmpty else { return }
        let now = Date(); textSeen = now
        status = "正在监听 Zoom · 本地识别"
        for s in segments {
            buffer.put(id: "\(generation):\(Int(s.timestamp * 100))", date: start.addingTimeInterval(s.timestamp), text: s.substring, now: now)
        }
        context = buffer.text
        let latest = segments.last!.timestamp
        let recent = segments.filter { latest - $0.timestamp <= 12 }
        let stitched = stitchTranscript(recent.map(\.substring))
        let text = stitched.text
        // Examine every occurrence, newest first; an already delivered older name
        // must not hide a new name in the same rolling transcript.
        for match in CueDetector(aliases: activeAliases).matches(text) {
            var cueTime = recent.first!.timestamp
            for (i, s) in recent.enumerated() {
                let length = (s.substring as NSString).length
                if match.range.location < stitched.offsets[i] + length { cueTime = s.timestamp; break }
            }
            // Timestamp, rather than alias spelling, deduplicates overlapping aliases.
            let key = "\(generation):\(Int(cueTime * 10))"
            guard gate.accept(key: key, level: match.level, now: now) else { continue }
            alert(text: text, level: match.level, context: context, demo: false)
            break
        }
    }

    func demo() {
        Task { @MainActor in
            await requestNotifications()
            guard let match = CueDetector(aliases: aliasList).detect(testText) else {
                cueText = "测试：未匹配到称呼"; strongCue = false; cueContext = ""; return
            }
            alert(text: testText, level: match.level, context: "测试输入，不是会议实录。", demo: true)
        }
    }

    func preview() {
        guard let match = CueDetector(aliases: aliasList).detect(testText) else {
            cueText = "测试：未匹配到称呼"; strongCue = false; cueContext = ""; return
        }
        alert(text: testText, level: match.level, context: "测试输入，不是会议实录。", demo: true, deliver: false)
    }

    func testForeground() {
        guard let match = CueDetector(aliases: aliasList).detect(testText) else {
            cueText = "测试：未匹配到称呼"; return
        }
        selfTestStatus = "3 秒后测试弹窗；现在可以切到其他应用。"
        let text = testText
        DispatchQueue.main.asyncAfter(deadline: .now() + 3) { [weak self] in
            self?.alert(text: text, level: match.level, context: "前台弹窗测试，不是会议实录。", demo: true, systemNotification: false)
            self?.selfTestStatus = "前台弹窗测试已触发。点击“知道了”可取消置顶。"
        }
    }

    private func alert(text: String, level: CueLevel, context: String, demo: Bool, deliver: Bool = true, systemNotification: Bool = true) {
        strongCue = level == .question; cueText = text; cueContext = context
        guard deliver else { return }
        if !strongCue && !notifyMentions { return }
        let title = (demo ? "测试 · " : "") + (strongCue ? "可能正在等你回答" : "会议提到了你")
        let content = UNMutableNotificationContent()
        content.title = title
        content.body = String(text.prefix(220))
        content.userInfo = ["cue": true]
        if sound && strongCue { content.sound = .default; NSSound(named: "Glass")?.play() }
        if systemNotification {
            UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: UUID().uuidString, content: content, trigger: nil)) { [weak self] error in
                if let error { DispatchQueue.main.async { self?.notificationStatus = "通知发送失败：\(error.localizedDescription)" } }
            }
        }
        if strongCue || (notifyMentions && frontOnCue) {
            NSApp.requestUserAttention(.informationalRequest)
            if frontOnCue {
                popupActive = true
                AppLifecycle.showMainWindow?()
                DispatchQueue.main.async {
                    for window in NSApp.windows where window.title == "Cue Watch" && window.canBecomeMain {
                        window.collectionBehavior = [.moveToActiveSpace, .fullScreenAuxiliary]
                        window.level = .floating
                        window.makeKeyAndOrderFront(nil)
                        window.orderFrontRegardless()
                    }
                    NSApp.activate(ignoringOtherApps: true)
                }
            }
        }
    }

    func acknowledge() {
        for window in NSApp.windows where window.title == "Cue Watch" { window.level = .normal }
        strongCue = false; popupActive = false
    }

    func setMeetingMuted(_ muted: Bool) {
        do { try listener.setMeetingMuted(muted); meetingMuted = muted }
        catch { status = error.localizedDescription }
    }

    func focusZoom() {
        setMeetingMuted(false)
        acknowledge()
        guard let app = NSRunningApplication.runningApplications(withBundleIdentifier: "us.zoom.xos").first else { status = "Zoom 未运行，请先打开 Zoom 并入会。"; return }
        app.activate(options: [.activateAllWindows])
    }

    func clear() {
        acknowledge()
        buffer = ContextBuffer(); gate.reset(); context = ""; cueText = "还没有点名提醒"; cueContext = ""; strongCue = false
        UNUserNotificationCenter.current().removeAllDeliveredNotifications()
    }

    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification, withCompletionHandler completion: @escaping (UNNotificationPresentationOptions) -> Void) {
        completion([.banner, .sound])
    }
    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse, withCompletionHandler completion: @escaping () -> Void) {
        DispatchQueue.main.async { AppLifecycle.showMainWindow?() }
        completion()
    }
}

struct MainView: View {
    @ObservedObject var model: WatchModel
    @StateObject private var downloads = ModelDownloads()
    @Environment(\.openWindow) private var openWindow
    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            HStack {
                Image(systemName: "ear.badge.waveform").font(.system(size: 32)).foregroundStyle(.teal)
                VStack(alignment: .leading) {
                    Text("Cue Watch").font(.largeTitle.bold())
                    Text("被点名时，带着上下文回来。").foregroundStyle(.secondary)
                }
                Spacer()
                Label(model.running ? "监听中" : "未监听", systemImage: model.running ? "waveform" : "pause.circle").foregroundStyle(model.running ? .green : .secondary)
            }
            GroupBox {
                VStack(alignment: .leading, spacing: 12) {
                    TextField("你的称呼，用逗号分隔", text: $model.aliases).textFieldStyle(.roundedBorder).disabled(model.running || model.busy)
                    HStack {
                        Picker("会议语言", selection: $model.locale) {
                            Text("中文（普通话）").tag("zh-CN")
                            Text("English").tag("en-US")
                        }.frame(width: 240).disabled(model.running || model.busy)
                        Toggle("提到名字也提醒", isOn: $model.notifyMentions)
                        Toggle("提示音", isOn: $model.sound)
                    }
                    Toggle("识别到称呼就弹到桌面最前", isOn: $model.frontOnCue)
                    Toggle("静音 Zoom 并继续识别（音乐照常播放）", isOn: $model.muteMeeting).disabled(model.running || model.busy)
                    if model.running && model.muteMeeting {
                        HStack {
                            Text(model.meetingMuted ? "会议声音已静音，后台持续识别。" : "会议声音已恢复，后台持续识别。")
                            Button(model.meetingMuted ? "恢复会议声音" : "静音会议声音") { model.setMeetingMuted(!model.meetingMuted) }
                        }
                    }
                    Picker("识别引擎", selection: $model.engine) {
                        ForEach(RecognitionEngine.allCases) { engine in Text(engine.title).tag(engine) }
                    }.disabled(model.running || model.busy || downloads.downloading)
                    if model.engine == .whisperCustom {
                        HStack {
                            TextField("MLX Whisper 模型目录", text: $model.customModelPath).textFieldStyle(.roundedBorder)
                            Button("选择文件夹…") { model.chooseModelDirectory() }
                        }.disabled(model.running || model.busy)
                        HStack {
                            TextField("Hugging Face 模型名，例如 mlx-community/whisper-large-v3-turbo", text: $downloads.repo)
                                .textFieldStyle(.roundedBorder).disabled(downloads.downloading)
                            if downloads.downloading {
                                Button("取消下载") { downloads.cancel() }
                            } else {
                                Button("下载并选用") {
                                    downloads.start { directory in
                                        model.customModelPath = directory.path
                                        model.engine = .whisperCustom
                                    }
                                }.disabled(model.running || model.busy)
                            }
                        }
                        if downloads.downloading { ProgressView(value: downloads.progress) }
                        Text(downloads.status).font(.caption).foregroundStyle(.secondary).textSelection(.enabled)
                        if !downloads.models.isEmpty {
                            Menu("已下载模型（\(downloads.models.count)）") {
                                ForEach(downloads.models) { entry in
                                    Button("\(entry.record.repo) · \(entry.record.revision.prefix(7))") {
                                        model.customModelPath = entry.directory.path
                                    }
                                }
                            }.disabled(model.running || model.busy || downloads.downloading)
                        }
                        Text("支持 MLX Whisper 格式；不支持直接加载 GGUF、whisper.cpp 或 faster-whisper 模型。模型仅从所选本地目录加载。")
                            .font(.caption).foregroundStyle(.secondary)
                    } else if model.engine == .apple {
                        Text("使用系统本地语音识别，需要该语言的本地资源及语音识别权限；不可用时提示错误，不切换到云端。")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                    HStack {
                        Button(model.running ? "停止监听" : "开始监听 Zoom") { model.running ? model.stop() : model.start() }.buttonStyle(.borderedProminent).disabled(model.busy || downloads.downloading)
                        Button("切回 Zoom") { model.focusZoom() }
                        Spacer()
                        Button("清空记录") { model.clear() }.disabled(model.running || model.busy)
                    }
                    Text(model.status).font(.callout).textSelection(.enabled)
                    if model.running || model.busy {
                        Text(model.notificationStatus).font(.caption).foregroundStyle(.secondary)
                    }
                    Text("只监听 Zoom 桌面版。请先入会并保持电脑唤醒；使用前确认会议允许转录。音频不落盘，识别仅在本机运行。").font(.caption).foregroundStyle(.secondary)
                }.padding(6)
            }
            GroupBox(model.strongCue ? "可能需要你回答" : "最近一次提及") {
                VStack(alignment: .leading, spacing: 8) {
                    Text(model.cueText).font(.title3).textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading)
                    if model.popupActive || model.strongCue {
                        HStack {
                            Button("切回 Zoom") { model.focusZoom() }
                            Button("知道了 · 取消置顶") { model.acknowledge() }
                        }
                    }
                    if !model.cueContext.isEmpty {
                        ScrollView { Text(model.cueContext).font(.callout).foregroundStyle(.secondary).textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading) }.frame(maxHeight: 110)
                    }
                }.padding(8)
            }.tint(model.strongCue ? .orange : .teal)
            GroupBox("最近 90 秒 · 实时原文（没有说话人识别）") {
                ScrollView {
                    Text(model.context.isEmpty ? "开始监听后，这里会显示实时转录。" : model.context)
                        .textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading).padding(8)
                }.frame(minHeight: 130)
            }
            DisclosureGroup("测试点名提醒（不采集音频）") {
                HStack {
                    Button("内置 Whisper 自检") { model.selfTest() }.disabled(model.running || model.busy)
                    Text(model.selfTestStatus).font(.caption).textSelection(.enabled)
                }.padding(.vertical, 6)
                HStack {
                    TextField("输入一句话", text: $model.testText).textFieldStyle(.roundedBorder)
                    Button("仅预览") { model.preview() }
                    Button("测试前台弹窗") { model.testForeground() }
                    Button("测试提醒") { model.demo() }
                }.padding(.top, 6)
                Text(model.notificationStatus).font(.caption).foregroundStyle(.secondary)
            }
            Text("提醒由规则判断，可能误报或漏报；中英混说、姓名识别和系统勿扰模式会影响效果。").font(.caption).foregroundStyle(.secondary)
        }.padding(24).frame(minWidth: 740, minHeight: 690)
            .onAppear {
                AppLifecycle.showMainWindow = {
                    openWindow(id: "main")
                    NSApp.activate(ignoringOtherApps: true)
                }
            }
    }
}

@main struct CueWatchApp: App {
    @NSApplicationDelegateAdaptor(AppLifecycle.self) private var appDelegate
    @StateObject private var model = WatchModel()
    var body: some Scene {
        Window("Cue Watch", id: "main") { MainView(model: model) }
        MenuBarExtra("Cue Watch", systemImage: model.running ? "ear.badge.waveform" : "ear") {
            Text(model.status)
            Button("切回 Zoom") { model.focusZoom() }
            Button("显示 Cue Watch") { AppLifecycle.showMainWindow?() }
            if model.running { Button("停止监听") { model.stop() } }
            Divider()
            Button("退出") { NSApp.terminate(nil) }
        }
    }
}
