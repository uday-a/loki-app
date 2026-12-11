@preconcurrency import AVFoundation
import CoreAudio
import os

final class CaptureStartCancellation: @unchecked Sendable {
    private let lock = NSLock()
    private var cancelled = false

    var isCancelled: Bool {
        lock.lock()
        defer { lock.unlock() }
        return cancelled
    }

    func cancel() {
        lock.lock()
        cancelled = true
        lock.unlock()
    }

    func cancel(on queue: DispatchQueue, cleanup: @escaping @Sendable () -> Void) {
        cancel()
        queue.async(execute: cleanup)
    }

    func check() throws {
        if isCancelled { throw CancellationError() }
    }
}

/// Records from one specific microphone with AVCaptureSession, on its own
/// serial queue — never on the main thread.
///
/// Why not AVAudioEngine: on macOS its input always runs through an aggregate
/// of the *system default* devices. Forcing the built-in mic made it rebuild
/// that aggregate, post a configuration change, get rebuilt, and so on — a
/// restart storm that chopped up the first half-second of every dictation
/// (CoreAudio log: "device change from 70 to 117 … from 117 to 77").
/// AVCaptureSession binds to the chosen device directly, so the system
/// default (e.g. AirPods) is never opened and never switched to call audio.
///
/// Device policy: the chosen mic (when one is set and connected) → system
/// default input → built-in mic → any other mic. If the device in use disappears mid-dictation (Bluetooth
/// disconnect, USB unplug), capture moves to the next one and keeps going.
final class MicrophoneCapture: NSObject, AVCaptureAudioDataOutputSampleBufferDelegate, @unchecked Sendable {
    private let session = AVCaptureSession()
    private let output = AVCaptureAudioDataOutput()
    private let queue = DispatchQueue(label: "com.uday.loki.mic", qos: .userInteractive)
    private let startCancellation = CaptureStartCancellation()
    private let log = Logger(subsystem: "com.uday.loki", category: "voice")
    private let targetFormat: AVAudioFormat
    private let preferredID: String
    private let onBuffer: @Sendable (AVAudioPCMBuffer) -> Void

    // Touched only on `queue`.
    private var input: AVCaptureDeviceInput?
    private var tried: Set<String> = []
    private var converter: BufferConverter?
    private var converterSource: AVAudioFormat?
    private var observers: [NSObjectProtocol] = []

    /// Name of the microphone currently recording.
    private(set) var deviceName = "none"

    /// `onBuffer` is called on the capture queue with audio in `targetFormat`.
    init(targetFormat: AVAudioFormat, preferredID: String, onBuffer: @escaping @Sendable (AVAudioPCMBuffer) -> Void) {
        self.targetFormat = targetFormat
        self.preferredID = preferredID
        self.onBuffer = onBuffer
        super.init()
    }

    /// Every connected microphone.
    static func connected() -> [AVCaptureDevice] {
        AVCaptureDevice.DiscoverySession(deviceTypes: [.microphone], mediaType: .audio, position: .unspecified).devices
    }

    /// Microphones in fallback order, de-duplicated. `preferredID` is the
    /// chosen mic's `uniqueID`; empty means the system default input.
    static func candidates(preferredID: String) -> [AVCaptureDevice] {
        let all = connected()
        let builtIn = all.filter { $0.transportType == Int32(bitPattern: kAudioDeviceTransportTypeBuiltIn) }
        var ordered = all.filter { $0.uniqueID == preferredID }
        if let systemDefault = AVCaptureDevice.default(for: .audio) { ordered.append(systemDefault) }
        ordered += builtIn + all
        var seen = Set<String>()
        return ordered.filter { seen.insert($0.uniqueID).inserted }
    }

    /// Starts capturing (blocking work happens on the capture queue).
    func start() async throws {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            queue.async {
                do {
                    try self.startCancellation.check()
                    try self.configureAndRun()
                    continuation.resume()
                } catch {
                    continuation.resume(throwing: error)
                }
            }
        }
    }

    func stop() {
        startCancellation.cancel()
        queue.sync {
            cleanupOnCaptureQueue()
        }
    }

    func cancel() {
        startCancellation.cancel(on: queue) { [self] in cleanupOnCaptureQueue() }
    }

    // MARK: - Capture queue

    private func configureAndRun() throws {
        try startCancellation.check()
        session.beginConfiguration()
        do {
            output.audioSettings = Self.settings(for: targetFormat)
            output.setSampleBufferDelegate(self, queue: queue)
            if session.canAddOutput(output) { session.addOutput(output) }
            try startCancellation.check()
            try attachNextDevice()
            try startCancellation.check()
            session.commitConfiguration()
        } catch {
            session.commitConfiguration()
            cleanupOnCaptureQueue()
            throw error
        }

        try startCancellation.check()

        let runtimeError = NotificationCenter.default.addObserver(
            forName: AVCaptureSession.runtimeErrorNotification, object: session, queue: nil
        ) { [weak self] note in
            guard let self else { return }
            let reason = (note.userInfo?[AVCaptureSessionErrorKey] as? Error)?.localizedDescription ?? "unknown"
            self.queue.async { self.failOver(reason: "capture error: \(reason)") }
        }
        observers.append(runtimeError)
        try startCancellation.check()
        session.startRunning()
        if startCancellation.isCancelled {
            cleanupOnCaptureQueue()
            throw CancellationError()
        }
    }

    /// Attaches the first untried device that accepts capture.
    private func attachNextDevice() throws {
        for device in Self.candidates(preferredID: preferredID) where !tried.contains(device.uniqueID) {
            try startCancellation.check()
            tried.insert(device.uniqueID)
            guard let newInput = try? AVCaptureDeviceInput(device: device), session.canAddInput(newInput) else {
                log.error("microphone unavailable: \(device.localizedName, privacy: .public)")
                continue
            }
            session.addInput(newInput)
            input = newInput
            deviceName = device.localizedName
            let disconnect = NotificationCenter.default.addObserver(
                forName: AVCaptureDevice.wasDisconnectedNotification, object: device, queue: nil
            ) { [weak self] _ in
                guard let self else { return }
                self.queue.async { self.failOver(reason: "\(device.localizedName) disconnected") }
            }
            observers.append(disconnect)
            log.info("recording from \(device.localizedName, privacy: .public)")
            return
        }
        throw NSError(domain: "MicrophoneCapture", code: 1,
                      userInfo: [NSLocalizedDescriptionKey: "No working microphone was found."])
    }

    /// The device in use went away or failed: move to the next microphone.
    private func failOver(reason: String) {
        guard !startCancellation.isCancelled else { return }
        log.error("\(reason, privacy: .public); switching microphone")
        session.beginConfiguration()
        if let input { session.removeInput(input) }
        input = nil
        do {
            try attachNextDevice()
        } catch {
            log.error("no fallback microphone left")
        }
        session.commitConfiguration()
        guard !startCancellation.isCancelled else {
            cleanupOnCaptureQueue()
            return
        }
        if !session.isRunning { session.startRunning() }
        if startCancellation.isCancelled { cleanupOnCaptureQueue() }
    }

    private func cleanupOnCaptureQueue() {
        observers.forEach { NotificationCenter.default.removeObserver($0) }
        observers.removeAll()
        if session.isRunning { session.stopRunning() }
        output.setSampleBufferDelegate(nil, queue: nil)
        if let input {
            session.beginConfiguration()
            session.removeInput(input)
            session.commitConfiguration()
            self.input = nil
        }
    }

    func captureOutput(_ output: AVCaptureOutput, didOutput sampleBuffer: CMSampleBuffer, from connection: AVCaptureConnection) {
        guard !startCancellation.isCancelled else { return }
        guard let pcm = Self.pcmBuffer(from: sampleBuffer) else { return }
        if pcm.format == targetFormat {
            onBuffer(pcm)
            return
        }
        // Device couldn't deliver the requested format: convert.
        if converterSource != pcm.format {
            converter = BufferConverter(from: pcm.format, to: targetFormat)
            converterSource = pcm.format
        }
        if let converted = converter?.convert(pcm) { onBuffer(converted) }
    }

    // MARK: - Helpers

    /// Capture settings asking the device for the analyzer's format directly.
    static func settings(for format: AVAudioFormat) -> [String: Any] {
        let asbd = format.streamDescription.pointee
        return [
            AVFormatIDKey: kAudioFormatLinearPCM,
            AVSampleRateKey: format.sampleRate,
            AVNumberOfChannelsKey: format.channelCount,
            AVLinearPCMBitDepthKey: asbd.mBitsPerChannel,
            AVLinearPCMIsFloatKey: asbd.mFormatFlags & kAudioFormatFlagIsFloat != 0,
            AVLinearPCMIsNonInterleaved: asbd.mFormatFlags & kAudioFormatFlagIsNonInterleaved != 0,
            AVLinearPCMIsBigEndianKey: false,
        ]
    }

    static func pcmBuffer(from sampleBuffer: CMSampleBuffer) -> AVAudioPCMBuffer? {
        guard let description = CMSampleBufferGetFormatDescription(sampleBuffer),
              let asbd = CMAudioFormatDescriptionGetStreamBasicDescription(description),
              let format = AVAudioFormat(streamDescription: asbd) else { return nil }
        let frames = AVAudioFrameCount(CMSampleBufferGetNumSamples(sampleBuffer))
        guard frames > 0, let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: frames) else { return nil }
        buffer.frameLength = frames
        let status = CMSampleBufferCopyPCMDataIntoAudioBufferList(
            sampleBuffer, at: 0, frameCount: Int32(frames), into: buffer.mutableAudioBufferList)
        return status == noErr ? buffer : nil
    }
}
