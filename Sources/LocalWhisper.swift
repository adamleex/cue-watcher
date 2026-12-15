import Foundation
import AVFoundation
import CoreMedia

@MainActor final class LocalWhisper {
    var onText: ((Date, [RecognizedToken]) -> Void)?
    var onStatus: ((String) -> Void)?
    var onFailure: ((String) -> Void)?
    private var process: Process?
    private var input: FileHandle?
    private var output: FileHandle?
    private var outputData = Data()
    private var audio: [Float] = []
    private var frameCount = 0
    private var busy = true
    private var ready = false
    private var firstAudio: Date?
    private var lastSubmit = 0
    private var tokens: [RecognizedToken] = []
    private var converter: AVAudioConverter?
    private var converterFormat: AVAudioFormat?
    private var lastResponse = Date()
    private var watchdog: Timer?
    private var language = "zh"
    private var prompt = ""

    func start(locale: String, aliases: [String], rootOverride: URL? = nil, modelOverride: URL? = nil) throws {
        let bundled = Bundle.main.resourceURL?.appendingPathComponent("runtime")
        let root = rootOverride ?? (bundled.flatMap { FileManager.default.fileExists(atPath: $0.path) ? $0 : nil }) ?? Bundle.main.bundleURL.deletingLastPathComponent().deletingLastPathComponent()
        let packaged = FileManager.default.fileExists(atPath: root.appendingPathComponent("python/bin/python3.12").path)
        let python = root.appendingPathComponent(packaged ? "python/bin/python3.12" : ".venv/bin/python")
        let script = root.appendingPathComponent("whisper_worker.py")
        let model = modelOverride ?? root.appendingPathComponent("models/whisper-small")
        let hasWeights = ["weights.npz", "weights.safetensors"].contains { FileManager.default.fileExists(atPath: model.appendingPathComponent($0).path) }
        guard hasWeights, FileManager.default.fileExists(atPath: model.appendingPathComponent("config.json").path) else {
            throw NSError(domain: "CueWatch", code: 3, userInfo: [NSLocalizedDescriptionKey: "模型目录无效：需要 MLX Whisper 的 config.json 和 weights.npz 或 weights.safetensors。"])
        }
        guard FileManager.default.fileExists(atPath: python.path) else {
            throw NSError(domain: "CueWatch", code: 2, userInfo: [NSLocalizedDescriptionKey: "应用的本地识别组件缺失，请重新安装完整的 Cue Watch 应用。"])
        }
        language = locale.hasPrefix("zh") ? "zh" : "en"
        prompt = aliases.joined(separator: ", ")
        let p = Process(); let stdin = Pipe(); let stdout = Pipe(); let stderr = Pipe()
        p.executableURL = python
        p.arguments = ["-u", script.path, "--model", model.path]
        p.standardInput = stdin; p.standardOutput = stdout; p.standardError = stderr
        var env = ProcessInfo.processInfo.environment
        for key in ["PYTHONHOME", "PYTHONPATH", "PYTHONEXECUTABLE", "__PYVENV_LAUNCHER__"] { env.removeValue(forKey: key) }
        if packaged { env["PYTHONHOME"] = root.appendingPathComponent("python").path }
        env["PYTHONNOUSERSITE"] = "1"; env["PYTHONDONTWRITEBYTECODE"] = "1"; env["PYTHONSAFEPATH"] = "1"
        env["HF_HUB_OFFLINE"] = "1"; env["TOKENIZERS_PARALLELISM"] = "false"
        let cache = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first!.appendingPathComponent("local.adam.cuewatch")
        try FileManager.default.createDirectory(at: cache, withIntermediateDirectories: true)
        env["HF_HOME"] = cache.appendingPathComponent("huggingface").path
        env["NUMBA_CACHE_DIR"] = cache.appendingPathComponent("numba").path
        env["XDG_CACHE_HOME"] = cache.path
        p.environment = env
        output = stdout.fileHandleForReading; input = stdin.fileHandleForWriting
        stdout.fileHandleForReading.readabilityHandler = { [weak self] handle in
            let data = handle.availableData
            guard !data.isEmpty else { handle.readabilityHandler = nil; return }
            DispatchQueue.main.async { self?.receive(data) }
        }
        // Drain diagnostics without logging meeting content or blocking the child.
        stderr.fileHandleForReading.readabilityHandler = { handle in
            if handle.availableData.isEmpty { handle.readabilityHandler = nil }
        }
        p.terminationHandler = { [weak self] p in
            let code = p.terminationStatus
            DispatchQueue.main.async {
                guard let self, self.process != nil else { return }
                self.onFailure?("本地 Whisper 已退出（\(code)）。请检查模型和依赖。")
            }
        }
        try p.run(); process = p
        onStatus?("正在加载本地 Whisper…")
        watchdog = Timer.scheduledTimer(withTimeInterval: 5, repeats: true) { [weak self] _ in
            Task { @MainActor in
                guard let self, self.busy, Date().timeIntervalSince(self.lastResponse) > 90 else { return }
                self.onFailure?("本地 Whisper 超过 90 秒未响应，已停止。请重试。")
            }
        }
    }

    func stop() {
        watchdog?.invalidate(); watchdog = nil
        output?.readabilityHandler = nil
        let p = process; process = nil
        try? input?.close(); input = nil
        if p?.isRunning == true { p?.terminate() }
        audio.removeAll(); tokens.removeAll()
    }

    func append(_ sample: CMSampleBuffer) {
        guard let desc = CMSampleBufferGetFormatDescription(sample),
              let asbd = CMAudioFormatDescriptionGetStreamBasicDescription(desc),
              let format = AVAudioFormat(streamDescription: asbd),
              let pcm = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(CMSampleBufferGetNumSamples(sample))) else { return }
        pcm.frameLength = pcm.frameCapacity
        guard CMSampleBufferCopyPCMDataIntoAudioBufferList(sample, at: 0, frameCount: Int32(pcm.frameLength), into: pcm.mutableAudioBufferList) == noErr else { return }
        appendPCM(pcm)
    }

    func appendPCM(_ pcm: AVAudioPCMBuffer) {
        let format = pcm.format
        let target = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: 16000, channels: 1, interleaved: false)!
        if converterFormat != format { converter = AVAudioConverter(from: format, to: target); converterFormat = format }
        guard let converter, let converted = AVAudioPCMBuffer(pcmFormat: target, frameCapacity: AVAudioFrameCount(Double(pcm.frameLength) * 16000 / format.sampleRate) + 64) else { return }
        var supplied = false
        var error: NSError?
        converter.convert(to: converted, error: &error) { _, status in
            if supplied { status.pointee = .noDataNow; return nil }
            supplied = true; status.pointee = .haveData; return pcm
        }
        guard error == nil, let samples = converted.floatChannelData?[0], converted.frameLength > 0 else { return }
        if firstAudio == nil { firstAudio = Date() }
        let n = Int(converted.frameLength)
        audio.append(contentsOf: UnsafeBufferPointer(start: samples, count: n)); frameCount += n
        if audio.count > 16000 * 8 { audio.removeFirst(audio.count - 16000 * 8) }
        submitIfReady()
    }

    private func submitIfReady() {
        guard ready, !busy, frameCount - lastSubmit >= 32000, audio.count >= 32000, let input else { return }
        let start = Double(frameCount - audio.count) / 16000
        let bytes = audio.withUnsafeBytes { Data($0) }
        let payload: [String: Any] = ["audio": bytes.base64EncodedString(), "start": start, "language": language, "prompt": prompt]
        guard var data = try? JSONSerialization.data(withJSONObject: payload) else { return }
        data.append(10); busy = true; lastSubmit = frameCount; lastResponse = Date()
        // Writing a chunk is handled off the UI thread; only one request is in flight.
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            do { try input.write(contentsOf: data) }
            catch { DispatchQueue.main.async { self?.onFailure?("无法向本地 Whisper 发送音频。") } }
        }
    }

    private func receive(_ data: Data) {
        guard process != nil else { return }
        outputData.append(data)
        while let end = outputData.firstIndex(of: 10) {
            let line = outputData[..<end]; outputData.removeSubrange(...end)
            guard let message = try? JSONSerialization.jsonObject(with: Data(line)) as? [String: Any] else { continue }
            lastResponse = Date()
            if let error = message["error"] as? String { onFailure?("Whisper：\(error)"); return }
            if message["ready"] as? Bool == true { ready = true; busy = false; onStatus?("Whisper 已就绪，等待 Zoom 音频") }
            if let words = message["tokens"] as? [[String: Any]] {
                busy = false
                for word in words {
                    if let text = word["text"] as? String, let start = word["start"] as? Double { tokens.append(RecognizedToken(substring: text, timestamp: start)) }
                }
                let latest = tokens.last?.timestamp ?? 0
                tokens.removeAll { latest - $0.timestamp > 15 }
                if let firstAudio, !words.isEmpty { onText?(firstAudio, tokens) }
                if let lag = message["seconds"] as? Double { onStatus?("正在监听 Zoom · 本次识别耗时 \(String(format: "%.1f", lag)) 秒 · 每 2 秒检查新音频") }
            }
            submitIfReady()
        }
    }
}
