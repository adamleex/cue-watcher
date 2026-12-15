import Foundation
import AVFoundation
import CoreMedia

@MainActor enum AudioSelfTest {
    static func runCase(file: URL, locale: String) async -> String? {
        await withCheckedContinuation { continuation in
            let engine = LocalWhisper()
            var finished = false
            var timeout: Timer?
            @MainActor func finish(_ error: String?) {
                guard !finished else { return }; finished = true
                timeout?.invalidate()
                engine.onText = nil; engine.onFailure = nil
                engine.stop()
                continuation.resume(returning: error)
            }
            engine.onFailure = { finish($0) }
            engine.onText = { _, tokens in
                let text = stitchTranscript(tokens.map(\.substring)).text
                let match = CueDetector(aliases: ["Adam", "Adam Lee"]).detect(text)
                finish(match?.level == .question ? nil : "没有识别为点名提问：\(text)")
            }
            timeout = Timer.scheduledTimer(withTimeInterval: 60, repeats: false) { _ in
                Task { @MainActor in finish("离线自检超时，请重新启动应用后重试。") }
            }
            do {
                try engine.start(locale: locale, aliases: ["Adam", "Adam Lee"])
                let audioFile = try AVAudioFile(forReading: file)
                let capacity = max(AVAudioFrameCount(audioFile.length), AVAudioFrameCount(audioFile.processingFormat.sampleRate * 4.5))
                guard let pcm = AVAudioPCMBuffer(pcmFormat: audioFile.processingFormat, frameCapacity: capacity), let floats = pcm.floatChannelData else {
                    finish("无法读取内置测试音频。"); return
                }
                for channel in 0..<Int(pcm.format.channelCount) { memset(floats[channel], 0, Int(capacity) * MemoryLayout<Float>.size) }
                try audioFile.read(into: pcm); pcm.frameLength = capacity
                var description: CMAudioFormatDescription?
                var sample: CMSampleBuffer?
                var timing = CMSampleTimingInfo(duration: CMTime(value: 1, timescale: Int32(pcm.format.sampleRate)), presentationTimeStamp: .zero, decodeTimeStamp: .invalid)
                guard CMAudioFormatDescriptionCreate(allocator: kCFAllocatorDefault, asbd: pcm.format.streamDescription, layoutSize: 0, layout: nil, magicCookieSize: 0, magicCookie: nil, extensions: nil, formatDescriptionOut: &description) == noErr,
                      CMSampleBufferCreate(allocator: kCFAllocatorDefault, dataBuffer: nil, dataReady: false, makeDataReadyCallback: nil, refcon: nil, formatDescription: description, sampleCount: Int(pcm.frameLength), sampleTimingEntryCount: 1, sampleTimingArray: &timing, sampleSizeEntryCount: 0, sampleSizeArray: nil, sampleBufferOut: &sample) == noErr,
                      let sample,
                      CMSampleBufferSetDataBufferFromAudioBufferList(sample, blockBufferAllocator: kCFAllocatorDefault, blockBufferMemoryAllocator: kCFAllocatorDefault, flags: 0, bufferList: pcm.audioBufferList) == noErr else {
                    finish("测试音频转换失败。"); return
                }
                CMSampleBufferSetDataReady(sample)
                engine.append(sample)
            } catch { finish(error.localizedDescription) }
        }
    }
}
