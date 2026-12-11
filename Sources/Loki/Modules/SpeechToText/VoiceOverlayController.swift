import AppKit
import Foundation
import SwiftUI

/// What the dictation pill is showing. Derived from the service's state, so
/// the animations follow the work and never drive or delay it.
enum VoicePillPhase: Equatable {
    case listening, processing, delivering, done(SpeechToTextService.Outcome), notice

    func title(aiCleanup: Bool) -> String {
        switch self {
        case .listening: return "Listening"
        case .processing: return aiCleanup ? "Cleaning up" : "Transcribing"
        case .delivering: return "Pasting"
        case .done(.inserted): return "Inserted"
        case .done(.pasteRequested): return "Paste requested"
        case .done(.saved): return "Saved"
        case .done(.copied): return "Copied"
        case .done(.ready): return "Done"
        case .notice: return "Heads up"
        }
    }
}

/// The app the transcript will be pasted into, captured when the pill opens
/// (the pill never activates Loki, so the frontmost app is still the target).
@MainActor @Observable
final class VoicePillTarget {
    static let shared = VoicePillTarget()
    var icon: NSImage?
    var name: String?

    func capture() {
        let app = NSWorkspace.shared.frontmostApplication
        if let app, app.processIdentifier != ProcessInfo.processInfo.processIdentifier {
            icon = app.icon
            name = app.localizedName
        } else {
            icon = nil
            name = nil
        }
    }

    func capture(for releaseTarget: VoiceReleaseTarget?) {
        guard let releaseTarget else {
            icon = nil
            name = nil
            return
        }
        let app = NSRunningApplication(processIdentifier: releaseTarget.processIdentifier)
        icon = app?.icon
        name = releaseTarget.applicationName ?? app?.localizedName
    }
}

struct VoiceOverlayPillView: View {
    @Bindable var service = SpeechToTextService.shared
    var target = VoicePillTarget.shared
    var live = VoicePillLive.shared
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    static let size = CGSize(width: 400, height: 86)

    private var phase: VoicePillPhase {
        if service.isRecording { return .listening }
        if service.isProcessing { return .processing }
        if service.isDeliveringTranscript { return .delivering }
        if let outcome = service.outcome { return .done(outcome) }
        if service.notice != nil { return .notice }
        return .listening
    }

    private var subtitle: String {
        switch phase {
        case .notice: return service.notice ?? ""
        case .delivering: return target.name.map { "into \($0)" } ?? "Sending to the active field…"
        case .done(.copied): return "Press ⌘V if it didn't paste"
        case .done(.pasteRequested): return "Check the field · paste may still be processing"
        case .done(.saved): return "Not inserted · available in Writing History"
        case .done where target.name != nil: return "into \(target.name!)"
        case .listening where service.partialTranscript.isEmpty: return "Speak naturally…"
        case .processing where service.partialTranscript.isEmpty: return "Finishing on-device…"
        default: return service.partialTranscript
        }
    }

    private var showsTranscript: Bool {
        !service.partialTranscript.isEmpty && (phase == .listening || phase == .processing)
    }

    private let transition = Animation.smooth(duration: 0.22)

    var body: some View {
        VStack(spacing: 0) {
            header
            VoiceTrace(bars: live.trace.bars, tint: phase == .listening ? UI.voiceAccent : UI.textSecondary,
                       still: reduceMotion)
                .frame(maxWidth: .infinity)
                .frame(height: 22)
                .padding(.horizontal, 24)
                .opacity(phase == .listening || phase == .processing ? 1 : 0.35)
                .animation(reduceMotion ? nil : UI.Motion.standard, value: phase)
                .allowsHitTesting(false)
        }
        .frame(width: Self.size.width, height: Self.size.height, alignment: .top)
        .tileSurface(cornerRadius: 22)                    // a v2 object: near-black, lit from the top
        .clipShape(RoundedRectangle(cornerRadius: 22, style: .continuous))
        .animation(reduceMotion ? nil : transition, value: phase)
        .onChange(of: service.audioLevel) { _, level in
            if service.isRecording { live.trace.record(level, at: Date().timeIntervalSinceReferenceDate) }
        }
        .onChange(of: service.isRecording) { _, recording in
            if recording { live.begin() }
        }
        // A new pill is built after recording is already on, so onChange never
        // fires for it: without this the timer counted from the last pill's hide.
        .onAppear { if service.isRecording { live.begin() } }
        .preferredColorScheme(.dark)
    }

    private var header: some View {
        HStack(spacing: 12) {
            AppBadge(icon: target.icon, phase: phase, level: CGFloat(service.audioLevel))
                .frame(width: 38, height: 38)

            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 5) {
                    Text(phase.title(aiCleanup: service.aiPostProcessEnabled))
                        .font(.system(size: 11.5, weight: .semibold))
                        .foregroundStyle(UI.textPrimary)
                        .fixedSize(horizontal: true, vertical: false)
                        .contentTransition(.interpolate)
                    if let name = target.name, phase == .listening || phase == .processing {
                        Text("· \(name)")
                            .font(.system(size: 11.5))
                            .foregroundStyle(UI.textMuted)
                            .lineLimit(1)
                            .transition(.opacity)
                    }
                }
                Text(subtitle)
                    .font(.system(size: 12.5))
                    .foregroundStyle(showsTranscript ? UI.textPrimary : UI.textSecondary)
                    .lineLimit(1)
                    .truncationMode(.head)
                    .contentTransition(.interpolate)
                    .animation(.easeOut(duration: 0.15), value: subtitle)
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            if phase == .listening {
                trailingControls
                    .transition(.opacity)
            }
        }
        .padding(.horizontal, 12)
        .padding(.top, 6)
        .frame(height: 58)
    }

    /// Elapsed time, then one control: cancel. Finishing is the gesture itself
    /// (release or tap Right ⌘, or ⌥D), so a "Done" button only duplicated it.
    private var trailingControls: some View {
        HStack(spacing: UI.spaceSM) {
            // Only while recording: the idle pill falls back to .listening, and a
            // timer there would tick once a second while hidden.
            if service.isRecording {
                timer
            }
            cancelButton
        }
    }

    private var timer: some View {
        TimelineView(.periodic(from: live.startedAt, by: 1)) { context in
                let elapsed = LevelTrace.elapsed(context.date.timeIntervalSince(live.startedAt))
                Text(elapsed)
                    .font(UI.monoFont)
                    .foregroundStyle(UI.textSecondary)
                    .accessibilityLabel("Recording for \(elapsed)")
        }
    }

    private var cancelButton: some View {
        Button {
            service.cancelRecording()
        } label: {
            Image(systemName: "xmark")
                .font(.system(size: 10, weight: .bold))
                .foregroundStyle(UI.textSecondary)
                .frame(width: 24, height: 24)
                .background(Circle().fill(UI.insetFill))
                .contentShape(Circle())
        }
        .buttonStyle(ScalePressButtonStyle())
        .help("Cancel dictation (Esc)")
        .accessibilityLabel("Cancel dictation")
    }
}

/// The target app's icon (or a mic when Loki itself is frontmost), wrapped in
/// a faint ring that follows the voice while listening, a slow arc while
/// processing, and a check / clipboard / warning badge afterwards.
private struct AppBadge: View {
    let icon: NSImage?
    let phase: VoicePillPhase
    let level: CGFloat
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        ZStack {
            // Voice ring: brightens faintly with the mic level.
            Circle()
                .stroke(UI.textPrimary.opacity(phase == .listening ? 0.08 + 0.22 * level : 0), lineWidth: 1.5)
                .animation(.easeOut(duration: 0.15), value: level)

            if phase == .processing && reduceMotion {
                // Still arc, like the selection icon's still outline.
                Circle()
                    .trim(from: 0, to: 0.22)
                    .stroke(UI.textPrimary.opacity(0.45), style: StrokeStyle(lineWidth: 1.5, lineCap: .round))
                    .transition(.opacity)
            } else if phase == .processing {
                TimelineView(.animation) { context in
                    let angle = context.date.timeIntervalSinceReferenceDate * 360 * 0.6
                    Circle()
                        .trim(from: 0, to: 0.22)
                        .stroke(UI.textPrimary.opacity(0.45), style: StrokeStyle(lineWidth: 1.5, lineCap: .round))
                        .rotationEffect(.degrees(angle.truncatingRemainder(dividingBy: 360)))
                }
                .transition(.opacity)
            }

            Group {
                if let icon {
                    Image(nsImage: icon)
                        .resizable()
                        .interpolation(.high)
                        .frame(width: 28, height: 28)
                } else {
                    Image(systemName: "mic.fill")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(UI.textPrimary)
                        .symbolEffect(.pulse, isActive: phase == .listening && !reduceMotion)
                        .frame(width: 28, height: 28)
                        .background(Circle().fill(UI.insetFill))
                }
            }
            .opacity(phase == .processing ? 0.8 : 1)

            if let symbol = badgeSymbol {
                Image(systemName: symbol.name)
                    .font(.system(size: 9, weight: .heavy))
                    .foregroundStyle(.white)
                    .frame(width: 16, height: 16)
                    .background(Circle().fill(symbol.color))
                    .overlay(Circle().stroke(UI.detailBackground, lineWidth: 2))
                    .offset(x: 12, y: 12)
                    .transition(.opacity)
            }
        }
    }

    private var badgeSymbol: (name: String, color: Color)? {
        switch phase {
        case .done(.copied): return ("doc.on.clipboard.fill", UI.textSecondary)
        case .done(.pasteRequested): return ("arrow.up.right", UI.textSecondary)
        case .done(.saved): return ("clock.arrow.circlepath", .orange)
        case .done(.inserted), .done(.ready): return ("checkmark", UI.accent)
        case .done: return ("checkmark", UI.accent)
        case .notice: return ("exclamationmark", .orange)
        default: return nil
        }
    }
}

/// The recent shape of your voice: one bar per 80 ms holding the loudest
/// level in it, oldest first, newest last. A value type so it's testable.
struct LevelTrace: Equatable {
    static let capacity = 64
    static let bucket: TimeInterval = 0.08
    private(set) var bars = Array(repeating: Float(0), count: capacity)
    private var bucketStart = -TimeInterval.infinity

    mutating func record(_ level: Float, at time: TimeInterval) {
        let level = Self.loudness(level)
        if time - bucketStart >= Self.bucket {
            bars.removeFirst()
            bars.append(level)
            bucketStart = time
        } else {
            bars[bars.count - 1] = max(bars[bars.count - 1], level)
        }
    }

    /// What a meter should draw for a service level (linear RMS × 8): its
    /// loudness. Speech at −40…−20 dBFS arrives as 0.08…0.8 and drew as flat
    /// dots; this maps −50…−18 dBFS onto 0…1, so speech fills the bar and room
    /// noise stays flat.
    static func loudness(_ level: Float) -> Float {
        guard level > 0 else { return 0 }
        return min(1, max(0, 1 + 0.625 * log10(level)))
    }

    /// Elapsed recording time as m:ss, rounded down ("0:07").
    static func elapsed(_ seconds: TimeInterval) -> String {
        let total = max(0, Int(seconds))
        return String(format: "%d:%02d", total / 60, total % 60)
    }
}

/// What the pill keeps between renders (this toolchain has no @State macro
/// plugin): the trace, and when the current recording began.
@MainActor @Observable
final class VoicePillLive {
    static let shared = VoicePillLive()
    var trace = LevelTrace()
    var startedAt = Date()

    func begin() {
        trace = LevelTrace()
        startedAt = Date()
    }
}

/// The trace, mirrored about the middle, older bars fainter, in Voice's
/// colour while listening and grey once you stop (§5). Replaces a gradient
/// ribbon that moved on its own. With Reduce Motion it's one still line.
private struct VoiceTrace: View {
    let bars: [Float]
    let tint: Color
    let still: Bool

    var body: some View {
        Canvas { gc, size in
            let step = size.width / CGFloat(bars.count)
            let width = max(1.5, step * 0.55)
            for (i, bar) in bars.enumerated() {
                let height = still ? 2 : max(2, size.height * CGFloat(bar))
                let rect = CGRect(x: CGFloat(i) * step + (step - width) / 2, y: (size.height - height) / 2,
                                  width: width, height: height)
                let age = Double(i) / Double(bars.count - 1)          // 0 oldest … 1 newest
                gc.fill(Path(roundedRect: rect, cornerRadius: width / 2),
                        with: .color(tint.opacity(still ? 0.9 : 0.25 + 0.75 * age)))
            }
        }
    }
}

@MainActor
public final class VoiceOverlayController {
    public static let shared = VoiceOverlayController()

    private var panel: NSPanel?
    /// Bumped on every show/hide so a fade-out finishing late never hides a
    /// pill that was re-shown in the meantime.
    private var generation = 0
    private var dismissWork: DispatchWorkItem?
    private static let rise: CGFloat = 4

    private init() {}

    /// Fades in and rises into place; already-visible pills just stay. Never
    /// blocks: the window is ordered front immediately.
    public func show() {
        generation += 1
        dismissWork?.cancel()
        let panel = makePanelIfNeeded()
        guard let screen = NSScreen.main ?? NSScreen.screens.first else { return }  // no screen (display reconfiguring): skip, don't crash
        let visible = screen.visibleFrame
        let size = VoiceOverlayPillView.size
        let target = NSRect(x: visible.minX + (visible.width - size.width) / 2, y: visible.minY + 40,
                            width: size.width, height: size.height)

        if panel.isVisible && panel.alphaValue > 0.98 {
            panel.setFrame(target, display: true)
            return
        }
        let reduceMotion = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        if !panel.isVisible {
            VoicePillTarget.shared.capture()
            panel.alphaValue = 0
            panel.setFrame(reduceMotion ? target : target.offsetBy(dx: 0, dy: -Self.rise), display: false)
            panel.orderFrontRegardless()
        }
        NSAnimationContext.runAnimationGroup { context in
            context.duration = 0.16
            context.timingFunction = CAMediaTimingFunction(name: .easeOut)
            panel.animator().alphaValue = 1
            if !reduceMotion {
                panel.animator().setFrame(target, display: true)
            }
        }
    }

    /// Fades out and drops slightly, then orders out — unless re-shown meanwhile.
    public func hide() {
        dismissWork?.cancel()
        guard let panel, panel.isVisible else { return }
        generation += 1
        let token = generation
        let frame = panel.frame
        let reduceMotion = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        if reduceMotion {
            panel.orderOut(nil)
            panel.contentView = nil
            if self.panel === panel { self.panel = nil }
            VoicePillLive.shared.begin()
            return
        }
        NSAnimationContext.runAnimationGroup({ context in
            context.duration = 0.16
            context.timingFunction = CAMediaTimingFunction(name: .easeIn)
            panel.animator().alphaValue = 0
            panel.animator().setFrame(frame.offsetBy(dx: 0, dy: -Self.rise), display: true)
        }, completionHandler: { [weak self] in
            MainActor.assumeIsolated {
                guard let self, self.generation == token else { return }
                panel.orderOut(nil)
                panel.contentView = nil
                if self.panel === panel { self.panel = nil }
                // A notice or a retry must not show the last dictation's voice.
                VoicePillLive.shared.begin()
            }
        })
    }

    /// Keeps the confirmation on screen for `delay` seconds, then hides.
    public func dismiss(after delay: TimeInterval) {
        dismissWork?.cancel()
        let token = generation
        let work = DispatchWorkItem { [weak self] in
            guard let self, self.generation == token else { return }
            self.hide()
        }
        dismissWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work)
    }

    private func makePanelIfNeeded() -> NSPanel {
        if let panel { return panel }

        let size = VoiceOverlayPillView.size
        let panel = KeyablePanel(
            contentRect: NSRect(origin: .zero, size: size),
            styleMask: [.nonactivatingPanel, .borderless],
            backing: .buffered,
            defer: false
        )
        panel.level = .popUpMenu
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.hidesOnDeactivate = false
        panel.isMovableByWindowBackground = true
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary]
        panel.contentView = FirstMouseHostingView(rootView: VoiceOverlayPillView())

        self.panel = panel
        return panel
    }
}
