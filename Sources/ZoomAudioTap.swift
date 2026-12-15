import AppKit
import AVFoundation
import CoreAudio

/// Private, Zoom-only process tap. Muting lasts only while its IO client is reading.
@MainActor final class ZoomAudioTap {
    var onPCM: ((AVAudioPCMBuffer) -> Void)?
    private var tap: AudioObjectID = 0
    private var device: AudioObjectID = 0
    private var io: AudioDeviceIOProcID?
    private var description: CATapDescription?
    private var active = false

    private func check(_ status: OSStatus, _ operation: String) throws {
        if status != noErr { throw NSError(domain: "CueWatchAudio", code: Int(status), userInfo: [NSLocalizedDescriptionKey: "\(operation)失败（\(status)），会议静音未启用。请检查系统音频录制权限。"] ) }
    }
    private func address(_ selector: AudioObjectPropertySelector) -> AudioObjectPropertyAddress {
        AudioObjectPropertyAddress(mSelector: selector, mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
    }

    func start() throws {
        guard #available(macOS 14.2, *) else {
            throw NSError(domain: "CueWatchAudio", code: 1, userInfo: [NSLocalizedDescriptionKey: "静音监听需要 macOS 14.2 或更新系统。"])
        }
        do {
            let zoomPIDs = Set(NSRunningApplication.runningApplications(withBundleIdentifier: "us.zoom.xos").map(\.processIdentifier))
            var prop = address(kAudioHardwarePropertyProcessObjectList)
            var size: UInt32 = 0
            try check(AudioObjectGetPropertyDataSize(AudioObjectID(kAudioObjectSystemObject), &prop, 0, nil, &size), "读取音频进程")
            var objects = [AudioObjectID](repeating: 0, count: Int(size) / MemoryLayout<AudioObjectID>.size)
            try objects.withUnsafeMutableBytes { bytes in
                try check(AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &prop, 0, nil, &size, bytes.baseAddress!), "读取音频进程")
            }
            let selected = objects.filter { object in
                var pid: pid_t = 0
                var bytes = UInt32(MemoryLayout<pid_t>.size)
                var key = address(kAudioProcessPropertyPID)
                return AudioObjectGetPropertyData(object, &key, 0, nil, &bytes, &pid) == noErr && zoomPIDs.contains(pid)
            }
            guard !selected.isEmpty else { throw NSError(domain: "CueWatchAudio", code: 2, userInfo: [NSLocalizedDescriptionKey: "找不到 Zoom 音频进程。请先加入会议并连接电脑音频。"] ) }
            let desc = CATapDescription(stereoMixdownOfProcesses: selected)
            desc.name = "Cue Watch — Zoom only"
            desc.isPrivate = true
            desc.muteBehavior = .mutedWhenTapped
            description = desc
            try check(AudioHardwareCreateProcessTap(desc, &tap), "建立 Zoom 音频通道")
            var asbd = AudioStreamBasicDescription()
            var formatSize = UInt32(MemoryLayout<AudioStreamBasicDescription>.size)
            var formatAddress = address(kAudioTapPropertyFormat)
            try check(AudioObjectGetPropertyData(tap, &formatAddress, 0, nil, &formatSize, &asbd), "读取 Zoom 音频格式")
            guard let format = AVAudioFormat(streamDescription: &asbd) else { throw NSError(domain: "CueWatchAudio", code: 3) }
            let config: [String: Any] = [
                kAudioAggregateDeviceNameKey: "Cue Watch Private Audio",
                kAudioAggregateDeviceUIDKey: UUID().uuidString,
                kAudioAggregateDeviceIsPrivateKey: true,
                kAudioAggregateDeviceTapAutoStartKey: true,
                kAudioAggregateDeviceTapListKey: [[kAudioSubTapUIDKey: desc.uuid.uuidString, kAudioSubTapDriftCompensationKey: true]]
            ]
            try check(AudioHardwareCreateAggregateDevice(config as CFDictionary, &device), "建立私有采集设备")
            active = true
            // Main queue consumption avoids transferring transient audio buffers between actors.
            try check(AudioDeviceCreateIOProcIDWithBlock(&io, device, DispatchQueue.main) { [weak self] _, input, _, _, _ in
                MainActor.assumeIsolated {
                    guard let self, self.active,
                          let pcm = AVAudioPCMBuffer(pcmFormat: format, bufferListNoCopy: input, deallocator: nil), pcm.frameLength > 0 else { return }
                    self.onPCM?(pcm)
                }
            }, "连接采集回调")
            try check(AudioDeviceStart(device, io), "启动静音监听")
        } catch { stop(); throw error }
    }

    func setMuted(_ muted: Bool) throws {
        guard #available(macOS 14.2, *), tap != 0, let description else { return }
        let previous = description.muteBehavior
        description.muteBehavior = muted ? .mutedWhenTapped : .unmuted
        var value = Unmanaged.passUnretained(description).toOpaque()
        var key = address(kAudioTapPropertyDescription)
        let result = AudioObjectSetPropertyData(tap, &key, 0, nil, UInt32(MemoryLayout<UnsafeMutableRawPointer>.size), &value)
        if result != noErr { description.muteBehavior = previous }
        try check(result, muted ? "静音 Zoom" : "恢复 Zoom 声音")
    }

    func stop() {
        active = false
        if #available(macOS 14.2, *) {
            if device != 0, let io { AudioDeviceStop(device, io); AudioDeviceDestroyIOProcID(device, io) }
            io = nil
            if device != 0 { AudioHardwareDestroyAggregateDevice(device); device = 0 }
            if tap != 0 { AudioHardwareDestroyProcessTap(tap); tap = 0 }
        }
        description = nil
    }
}
