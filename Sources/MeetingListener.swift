import AppKit
import AVFoundation
import ScreenCaptureKit
import Speech
@preconcurrency import CoreMedia

// All mutable capture/recognition state is confined to the main queue.
@MainActor final class MeetingListener: NSObject, SCStreamOutput, SCStreamDelegate {
    var onText: ((Int, Date, [RecognizedToken]) -> Void)?
    var onStatus: ((String) -> Void)?
    var onFailure: ((String) -> Void)?
    var onAudio: (() -> Void)?
    private var stream: SCStream?
    private var request: SFSpeechAudioBufferRecognitionRequest?
    private var task: SFSpeechRecognitionTask?
    private var recognizer: SFSpeechRecognizer?
    private var timer: Timer?
    private var running = false
    private var generation = 0
    private var runID = UUID()
    private var chunkStart = Date()
    private var hints: [String] = []
    private var failures = 0
    private var whisper: LocalWhisper?
    private var audioTap: ZoomAudioTap?

    func start(locale: String, aliases: [String], bundleID: String, useWhisper: Bool, muteMeeting: Bool = false, modelOverride: URL? = nil) async throws {
        guard !running else { return }
        running = true
        let token = UUID(); runID = token
        do {
            if useWhisper {
                let local = LocalWhisper()
                local.onText = { [weak self] start, tokens in self?.onText?(100000, start, tokens) }
                local.onStatus = { [weak self] in self?.onStatus?($0) }
                local.onFailure = { [weak self] message in
                    self?.onFailure?(message)
                    Task { await self?.stop() }
                }
                try local.start(locale: locale, aliases: aliases, modelOverride: modelOverride)
                whisper = local
            } else {
                let auth = await withCheckedContinuation { continuation in
                    SFSpeechRecognizer.requestAuthorization { continuation.resume(returning: $0) }
                }
                guard running && runID == token else { throw CancellationError() }
                guard auth == .authorized else { throw failure("请在系统设置 → 隐私与安全性 → 语音识别中允许 Cue Watch。") }
                guard let speech = SFSpeechRecognizer(locale: Locale(identifier: locale)), speech.supportsOnDeviceRecognition else {
                    throw failure("此语言的本地语音识别不可用。请使用本地 Whisper，或配置系统听写语言资源后重试。")
                }
                recognizer = speech; hints = aliases
            }
            if muteMeeting {
                if !useWhisper { startAppleRecognition() }
                let tap = ZoomAudioTap()
                tap.onPCM = { [weak self] pcm in
                    if let whisper = self?.whisper { whisper.appendPCM(pcm) }
                    else { self?.request?.append(pcm) }
                    self?.onAudio?()
                }
                try tap.start()
                audioTap = tap
                onStatus?("Zoom 静音监听已连接；其他应用声音不变")
                return
            }
            let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: false)
            guard running && runID == token else { throw CancellationError() }
            guard let display = content.displays.first else { throw failure("没有找到可用显示器。") }
            let apps = content.applications.filter { $0.bundleIdentifier == bundleID }
            guard !apps.isEmpty else { throw failure("没有找到 Zoom。请先启动 Zoom 桌面版并加入会议。") }
            let filter = SCContentFilter(display: display, including: apps, exceptingWindows: [])
            let config = SCStreamConfiguration()
            config.capturesAudio = true
            config.excludesCurrentProcessAudio = true
            config.sampleRate = 16000
            config.channelCount = 1
            // ScreenCaptureKit needs a display filter; only the audio output is attached.
            config.width = 2; config.height = 2
            config.minimumFrameInterval = CMTime(value: 1, timescale: 1)
            let capture = SCStream(filter: filter, configuration: config, delegate: self)
            try capture.addStreamOutput(self, type: .audio, sampleHandlerQueue: .main)
            stream = capture
            failures = 0
            if !useWhisper { startAppleRecognition() }
            try await capture.startCapture()
            guard running && runID == token else { try? await capture.stopCapture(); throw CancellationError() }
            onStatus?(useWhisper ? "Zoom 音频已连接；等待 Whisper 就绪和转录" : "正在监听 Zoom · 本地识别")

        } catch {
            if runID == token { await stop() }
            throw error
        }
    }

    func stop() async {
        running = false; runID = UUID(); generation += 1
        timer?.invalidate(); timer = nil
        request?.endAudio(); request = nil
        task?.cancel(); task = nil
        audioTap?.stop(); audioTap = nil
        whisper?.stop(); whisper = nil
        let old = stream; stream = nil
        try? await old?.stopCapture()
    }

    func setMeetingMuted(_ muted: Bool) throws { try audioTap?.setMuted(muted) }

    private func startAppleRecognition() {
        failures = 0
        beginRecognition()
        timer = Timer.scheduledTimer(withTimeInterval: 45, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.beginRecognition() }
        }
    }

    private func beginRecognition() {
        guard running, let recognizer else { return }
        generation += 1
        let current = generation
        request?.endAudio(); task?.cancel()
        let req = SFSpeechAudioBufferRecognitionRequest()
        req.requiresOnDeviceRecognition = true
        req.shouldReportPartialResults = true
        req.contextualStrings = hints
        request = req
        chunkStart = Date()
        let started = chunkStart
        task = recognizer.recognitionTask(with: req) { [weak self] result, error in
            DispatchQueue.main.async {
                guard let self, self.running, self.generation == current else { return }
                if let result {
                    self.failures = 0
                    self.onText?(current, started, result.bestTranscription.segments.map { RecognizedToken(substring: $0.substring, timestamp: $0.timestamp) })
                }
                if error != nil || result?.isFinal == true {
                    self.failures += error == nil ? 0 : 1
                    if self.failures >= 3 {
                        self.onFailure?("本地识别连续失败：\(error?.localizedDescription ?? "未知错误")。请停止后重试，或检查本地语言资源。")
                        Task { await self.stop() }
                        return
                    }
                    self.onStatus?(error == nil ? "正在续接本地识别" : "识别重连中：\(error!.localizedDescription)")
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) { [weak self] in
                        guard let self, self.running, self.generation == current else { return }
                        self.beginRecognition()
                    }
                }
            }
        }
    }

    nonisolated func stream(_ stream: SCStream, didOutputSampleBuffer buffer: CMSampleBuffer, of type: SCStreamOutputType) {
        guard type == .audio, buffer.isValid, CMSampleBufferDataIsReady(buffer) else { return }
        // addStreamOutput explicitly delivers on DispatchQueue.main. Consume the
        // immutable buffer synchronously rather than transferring it across actors.
        MainActor.assumeIsolated {
            guard running, self.stream === stream else { return }
            if let whisper { whisper.append(buffer) }
            else { request?.appendAudioSampleBuffer(buffer) }
            onAudio?()
        }
    }

    nonisolated func stream(_ stream: SCStream, didStopWithError error: Error) {
        let stoppedID = ObjectIdentifier(stream)
        DispatchQueue.main.async { [weak self] in
            guard let self, self.running, let active = self.stream, ObjectIdentifier(active) == stoppedID else { return }
            self.onFailure?("Zoom 音频采集已中断：\(error.localizedDescription)")
            Task { await self.stop() }
        }
    }
    private func failure(_ text: String) -> Error { NSError(domain: "CueWatch", code: 1, userInfo: [NSLocalizedDescriptionKey: text]) }
}
