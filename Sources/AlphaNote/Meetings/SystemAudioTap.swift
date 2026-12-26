#if os(macOS)
import AVFoundation
import CoreAudio

/// Le son que joue le Mac (Zoom, Meet, Teams, un navigateur), sans bot ni
/// pilote : une « prise » Core Audio (macOS 14.4), lue par un périphérique
/// privé que les autres apps ne voient pas. Le son continue de sortir
/// normalement. macOS demande l'autorisation la première fois ; refusée, il ne
/// donne que du silence, sans erreur : l'enregistreur le remarque et le dit.
final class SystemAudioTap: @unchecked Sendable {
    struct Failure: LocalizedError {
        let status: OSStatus
        var errorDescription: String? { "Le son du Mac n'est pas accessible (code \(status))." }
    }

    static var isSupported: Bool {
        if #available(macOS 14.4, *) { return true }
        return false
    }

    private let queue = DispatchQueue(label: "be.cobaltfilms.alphanote.system-audio.control", qos: .userInitiated)
    /// Le son arrive sur sa propre file : arrêter le périphérique peut attendre
    /// la fin d'un tampon, qui attendrait alors la file qui l'arrête.
    private let audio = DispatchQueue(label: "be.cobaltfilms.alphanote.system-audio.io", qos: .userInteractive)
    private let onAudio: @Sendable (AVAudioPCMBuffer, UInt64) -> Void
    private var tap = AudioObjectID(kAudioObjectUnknown)
    private var device = AudioObjectID(kAudioObjectUnknown)
    private var reader: AudioDeviceIOProcID?
    private var outputListener: AudioObjectPropertyListenerBlock?
    private var running = false

    /// `onAudio` : un tampon, et l'heure machine de son premier échantillon.
    init(onAudio: @escaping @Sendable (AVAudioPCMBuffer, UInt64) -> Void) {
        self.onAudio = onAudio
    }

    deinit { close() }

    func start() throws {
        try queue.sync {
            running = true
            do { try open() } catch { running = false; close(); throw error }
            // Casque branché, autre sortie : la prise est refaite, son format a pu changer.
            let listener: AudioObjectPropertyListenerBlock = { [weak self] _, _ in
                guard let self, self.running else { return }
                self.close()
                try? self.open()
            }
            var address = Self.defaultOutput
            if AudioObjectAddPropertyListenerBlock(AudioObjectID(kAudioObjectSystemObject), &address, queue, listener) == noErr {
                outputListener = listener
            }
        }
    }

    func stop() {
        queue.sync {
            running = false
            if let outputListener {
                var address = Self.defaultOutput
                AudioObjectRemovePropertyListenerBlock(AudioObjectID(kAudioObjectSystemObject), &address, queue, outputListener)
            }
            outputListener = nil
            close()
        }
    }

    private static let defaultOutput = AudioObjectPropertyAddress(
        mSelector: kAudioHardwarePropertyDefaultOutputDevice, mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)

    private func open() throws {
        guard #available(macOS 14.4, *) else { throw Failure(status: kAudioHardwareUnsupportedOperationError) }
        let description = CATapDescription(stereoGlobalTapButExcludeProcesses: [])
        description.name = "AlphaNote — réunion"
        description.isPrivate = true
        description.muteBehavior = .unmuted
        try check(AudioHardwareCreateProcessTap(description, &tap))

        var address = AudioObjectPropertyAddress(mSelector: kAudioTapPropertyFormat, mScope: kAudioObjectPropertyScopeGlobal,
                                                 mElement: kAudioObjectPropertyElementMain)
        var stream = AudioStreamBasicDescription()
        var size = UInt32(MemoryLayout<AudioStreamBasicDescription>.size)
        try check(AudioObjectGetPropertyData(tap, &address, 0, nil, &size, &stream))
        guard let format = AVAudioFormat(streamDescription: &stream) else { throw Failure(status: kAudioHardwareUnspecifiedError) }

        let aggregate: [String: Any] = [
            kAudioAggregateDeviceNameKey: "AlphaNote — réunion",
            kAudioAggregateDeviceUIDKey: "be.cobaltfilms.alphanote.meeting.\(UUID().uuidString)",
            kAudioAggregateDeviceIsPrivateKey: true,
            kAudioAggregateDeviceIsStackedKey: false,
            kAudioAggregateDeviceTapAutoStartKey: true,
            kAudioAggregateDeviceTapListKey: [[kAudioSubTapUIDKey: description.uuid.uuidString, kAudioSubTapDriftCompensationKey: true]]
        ]
        try check(AudioHardwareCreateAggregateDevice(aggregate as CFDictionary, &device))
        let onAudio = self.onAudio
        try check(AudioDeviceCreateIOProcIDWithBlock(&reader, device, audio) { _, input, time, _, _ in
            guard let buffer = AVAudioPCMBuffer(pcmFormat: format, bufferListNoCopy: input, deallocator: nil), buffer.frameLength > 0 else { return }
            onAudio(buffer, time.pointee.mHostTime)
        })
        try check(AudioDeviceStart(device, reader))
    }

    private func check(_ status: OSStatus) throws {
        if status != noErr { throw Failure(status: status) }
    }

    private func close() {
        if device != kAudioObjectUnknown {
            if let reader {
                AudioDeviceStop(device, reader)
                AudioDeviceDestroyIOProcID(device, reader)
            }
            AudioHardwareDestroyAggregateDevice(device)
        }
        if tap != kAudioObjectUnknown, #available(macOS 14.4, *) { AudioHardwareDestroyProcessTap(tap) }
        reader = nil
        device = AudioObjectID(kAudioObjectUnknown)
        tap = AudioObjectID(kAudioObjectUnknown)
    }
}
#endif
