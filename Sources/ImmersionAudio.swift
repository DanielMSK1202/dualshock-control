import CoreAudio
import Foundation
import Synchronization

// Single producer (HAL) and single consumer (analysis queue). A full ring drops
// incoming audio instead of blocking HAL or delivering an old combat cue.
final class ImmersionAudioRing: @unchecked Sendable {
    private struct Packet {
        var count = 0
        var hostTime: UInt64 = 0
        var arrival: UInt64 = 0
    }

    private static let slots = 8
    private static let frames = 4096
    private let storage = UnsafeMutablePointer<Float>.allocate(capacity: slots * frames)
    private let packets = UnsafeMutablePointer<Packet>.allocate(capacity: slots)
    private let write = Atomic(0)
    private let read = Atomic(0)
    private let dropped = Atomic(false)

    init() {
        packets.initialize(repeating: Packet(), count: Self.slots)
        storage.initialize(repeating: 0, count: Self.slots * Self.frames)
    }

    deinit {
        packets.deallocate()
        storage.deallocate()
    }

    func enqueue(_ buffers: UnsafePointer<AudioBufferList>, at time: AudioTimeStamp) -> Bool {
        let buffer = buffers.pointee.mBuffers
        guard buffers.pointee.mNumberBuffers == 1, buffer.mNumberChannels == 1,
              let raw = buffer.mData else { return false }
        let length = Int(buffer.mDataByteSize) / MemoryLayout<Float>.stride
        guard length > 0 else { return false }
        let index = write.load(ordering: .relaxed)
        if length > Self.frames || index - read.load(ordering: .acquiring) >= Self.slots {
            dropped.store(true, ordering: .releasing)
            return false
        }
        let slot = index % Self.slots
        storage.advanced(by: slot * Self.frames).update(from: raw.assumingMemoryBound(to: Float.self), count: length)
        packets[slot] = Packet(count: length,
                               hostTime: time.mFlags.contains(.hostTimeValid) ? time.mHostTime : 0,
                               arrival: mach_absolute_time())
        write.store(index + 1, ordering: .releasing)
        return true
    }

    func drain(_ receive: (UnsafeBufferPointer<Float>, UInt64, UInt64) -> Void) {
        var index = read.load(ordering: .relaxed)
        let end = write.load(ordering: .acquiring)
        while index < end {
            let slot = index % Self.slots
            let packet = packets[slot]
            receive(UnsafeBufferPointer(start: storage.advanced(by: slot * Self.frames), count: packet.count),
                    packet.hostTime, packet.arrival)
            index += 1
            read.store(index, ordering: .releasing)
        }
    }

    func takeDrop() -> Bool { dropped.exchange(false, ordering: .acquiringAndReleasing) }
}

final class ImmersionAudioTap {
    enum Failure: LocalizedError {
        case waiting
        case audio(String, OSStatus)
        case format

        var errorDescription: String? {
            switch self {
            case .waiting: "Waiting for ZZZ’s audio process"
            case let .audio(stage, status): "\(stage) failed (\(status)). Check System Audio Recording permission, then retry."
            case .format: "The game audio format is unsupported."
            }
        }
    }

    let sampleRate: Double
    private let tap: AudioObjectID
    private let device: AudioObjectID
    private let proc: AudioDeviceIOProcID

    init(pid: pid_t, ring: ImmersionAudioRing, ready: @escaping () -> Void) throws {
        var process = AudioObjectID(kAudioObjectUnknown)
        var game = pid
        var size = UInt32(MemoryLayout<AudioObjectID>.size)
        var address = Self.address(kAudioHardwarePropertyTranslatePIDToProcessObject)
        guard AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &address,
                                         UInt32(MemoryLayout<pid_t>.size), &game, &size, &process) == noErr,
              process != kAudioObjectUnknown else { throw Failure.waiting }

        let description = CATapDescription(monoMixdownOfProcesses: [process])
        description.name = "DualShock Control · Zenless Zone Zero"
        description.isPrivate = true
        description.muteBehavior = .unmuted
        if #available(macOS 26, *) { description.isProcessRestoreEnabled = false }

        var tapID = AudioObjectID(kAudioObjectUnknown)
        try Self.check(AudioHardwareCreateProcessTap(description, &tapID), "Game audio tap")
        var deviceID = AudioObjectID(kAudioObjectUnknown)
        var io: AudioDeviceIOProcID?
        do {
            var format = AudioStreamBasicDescription()
            address = Self.address(kAudioTapPropertyFormat)
            size = UInt32(MemoryLayout<AudioStreamBasicDescription>.size)
            try Self.check(AudioObjectGetPropertyData(tapID, &address, 0, nil, &size, &format), "Tap format")
            guard format.mFormatID == kAudioFormatLinearPCM, format.mFormatFlags & kAudioFormatFlagIsFloat != 0,
                  format.mFormatFlags & kAudioFormatFlagIsBigEndian == 0, format.mBitsPerChannel == 32,
                  format.mBytesPerFrame == 4, format.mChannelsPerFrame == 1,
                  (32_000...192_000).contains(format.mSampleRate) else { throw Failure.format }

            let aggregate: [String: Any] = [
                kAudioAggregateDeviceNameKey: "DualShock Control Audio",
                kAudioAggregateDeviceUIDKey: UUID().uuidString,
                kAudioAggregateDeviceIsPrivateKey: true,
                kAudioAggregateDeviceTapListKey: [[kAudioSubTapUIDKey: description.uuid.uuidString,
                                                   kAudioSubTapDriftCompensationKey: true]],
                kAudioAggregateDeviceTapAutoStartKey: false
            ]
            try Self.check(AudioHardwareCreateAggregateDevice(aggregate as CFDictionary, &deviceID), "Audio device")
            try Self.check(AudioDeviceCreateIOProcIDWithBlock(&io, deviceID, nil) { _, input, timestamp, _, _ in
                if ring.enqueue(input, at: timestamp.pointee) { ready() }
            }, "Audio callback")
            guard let io else { throw Failure.format }
            try Self.check(AudioDeviceStart(deviceID, io), "Audio capture")
            self.proc = io
            self.sampleRate = format.mSampleRate
        } catch {
            if let io { AudioDeviceDestroyIOProcID(deviceID, io) }
            if deviceID != kAudioObjectUnknown { AudioHardwareDestroyAggregateDevice(deviceID) }
            AudioHardwareDestroyProcessTap(tapID)
            throw error
        }
        self.tap = tapID
        self.device = deviceID
    }

    func close() {
        AudioDeviceStop(device, proc)
        AudioDeviceDestroyIOProcID(device, proc)
        AudioHardwareDestroyAggregateDevice(device)
        AudioHardwareDestroyProcessTap(tap)
    }

    static func address(_ selector: AudioObjectPropertySelector) -> AudioObjectPropertyAddress {
        AudioObjectPropertyAddress(mSelector: selector, mScope: kAudioObjectPropertyScopeGlobal,
                                   mElement: kAudioObjectPropertyElementMain)
    }

    private static func check(_ status: OSStatus, _ action: String) throws {
        guard status == noErr else { throw Failure.audio(action, status) }
    }
}
