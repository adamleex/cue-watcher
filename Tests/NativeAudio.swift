import Foundation
import AVFoundation
import CoreMedia

@main struct NativeAudioTest {
    @MainActor static func main() throws {
        let root = URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
        let engine = LocalWhisper()
        let detector = CueDetector(aliases: ["Adam", "Adam Lee"])
        engine.onFailure = { message in print("FAIL: \(message)"); engine.stop(); exit(1) }
        engine.onText = { _, tokens in
            let text = stitchTranscript(tokens.map(\.substring)).text
            print("Native PCM → Python pipe → Whisper → Swift detector: \(text)")
            guard detector.detect(text)?.level == .question else { engine.stop(); exit(1) }
            print("PASS: production native audio bridge")
            engine.stop(); exit(0)
        }
        try engine.start(locale: "en-US", aliases: ["Adam"], rootOverride: root)
        let file = try AVAudioFile(forReading: root.appendingPathComponent("build/fixtures/cue-en.wav"))
        let pcm = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: 80000)!
        memset(pcm.floatChannelData![0], 0, 80000 * MemoryLayout<Float>.size)
        try file.read(into: pcm)
        pcm.frameLength = max(pcm.frameLength, 68000)
        var description: CMAudioFormatDescription?
        precondition(CMAudioFormatDescriptionCreate(allocator: kCFAllocatorDefault, asbd: pcm.format.streamDescription, layoutSize: 0, layout: nil, magicCookieSize: 0, magicCookie: nil, extensions: nil, formatDescriptionOut: &description) == noErr)
        var timing = CMSampleTimingInfo(duration: CMTime(value: 1, timescale: 16000), presentationTimeStamp: .zero, decodeTimeStamp: .invalid)
        var sample: CMSampleBuffer?
        precondition(CMSampleBufferCreate(allocator: kCFAllocatorDefault, dataBuffer: nil, dataReady: false, makeDataReadyCallback: nil, refcon: nil, formatDescription: description, sampleCount: Int(pcm.frameLength), sampleTimingEntryCount: 1, sampleTimingArray: &timing, sampleSizeEntryCount: 0, sampleSizeArray: nil, sampleBufferOut: &sample) == noErr)
        precondition(CMSampleBufferSetDataBufferFromAudioBufferList(sample!, blockBufferAllocator: kCFAllocatorDefault, blockBufferMemoryAllocator: kCFAllocatorDefault, flags: 0, bufferList: pcm.audioBufferList) == noErr)
        CMSampleBufferSetDataReady(sample!)
        engine.append(sample!)
        DispatchQueue.main.asyncAfter(deadline: .now() + 60) { print("FAIL: native bridge timeout"); engine.stop(); exit(1) }
        RunLoop.main.run()
    }
}
