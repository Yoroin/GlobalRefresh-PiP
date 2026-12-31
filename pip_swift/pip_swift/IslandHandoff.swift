#if SELF_ISLAND
import AVKit

// Keep the second presentation independent of the real window. Its only job is
// to ask the system to reconsider the Island once for this PiP session.
@available(iOS 16.1, *)
enum IslandHandoff {
    @MainActor private static var reserved = false
    @MainActor private static var pendingClose: Presentation?

    @MainActor
    static func resumeCleanup() {
        guard let old = pendingClose else { return }
        if old.second.isPictureInPictureActive {
            Diagnostics.write("Island VideoCall retrying previous stop")
            old.second.stopPictureInPicture()
        } else {
            old.releaseSource()
        }
    }

    @MainActor
    private final class Presentation: NSObject, AVPictureInPictureControllerDelegate {
        let second: AVPictureInPictureController
        private var stopping = false
        private(set) var started = false
        private(set) var ended = false

        init(_ second: AVPictureInPictureController) {
            self.second = second
        }

        nonisolated func pictureInPictureController(_ controller: AVPictureInPictureController,
                                                    failedToStartPictureInPictureWithError error: Error) {
            Task { @MainActor in self.didEnd() }
            let reason = error as NSError
            Diagnostics.write("Island VideoCall failed \(reason.domain):\(reason.code) \(reason.localizedDescription) \(reason.localizedFailureReason ?? "")")
        }

        nonisolated func pictureInPictureControllerDidStartPictureInPicture(_ controller: AVPictureInPictureController) {
            Task { @MainActor in
                Diagnostics.write("Island VideoCall didStart late=\(self.stopping)")
                guard !self.ended, !self.started else { return }
                self.started = true
                // Request the return while the app is still active. Also covers
                // cancellation before AVKit accepted the first stop request.
                self.stopping = true
                self.second.stopPictureInPicture()
            }
        }

        nonisolated func pictureInPictureControllerDidStopPictureInPicture(_ controller: AVPictureInPictureController) {
            Task { @MainActor in self.didEnd() }
        }

        private func didEnd() {
            ended = true
            if pendingClose === self && !second.isPictureInPictureActive { releaseSource() }
        }

        func releaseSource() {
            second.delegate = nil
            second.contentSource = nil
            if pendingClose === self {
                pendingClose = nil
                Diagnostics.write("Island VideoCall previous cleanup resolved")
            }
        }

        func close() async -> Bool {
            if !stopping && !ended { second.stopPictureInPicture() }
            stopping = true
            // The caller may already be cancelled. Keep the delegate and source
            // alive until AVKit completes the animation, with a bounded fallback.
            return await Task { @MainActor in
                for tick in 0..<30 {
                    if ended && !second.isPictureInPictureActive { return true }
                    if tick == 15 && second.isPictureInPictureActive { second.stopPictureInPicture() }
                    try? await Task.sleep(nanoseconds: 50_000_000)
                }
                // Keep an active controller stoppable across a background transition.
                // Detaching its source here also loses late delegate callbacks.
                if second.isPictureInPictureActive { second.stopPictureInPicture() }
                try? await Task.sleep(nanoseconds: 300_000_000)
                return !second.isPictureInPictureActive
            }.value
        }
    }

    @MainActor
    static func run(anchor: UIView, original: AVPictureInPictureController) async -> Bool {
        func eligible() -> Bool {
            !Task.isCancelled && original.isPictureInPictureActive && !original.isPictureInPictureSuspended
                && UIApplication.shared.isProtectedDataAvailable
                && UIApplication.shared.applicationState == .active
                && anchor.window?.windowScene?.activationState == .foregroundActive
        }
        // Rapid off/on can enqueue another request while the cancelled one is
        // draining. Only one secondary controller may exist across all sessions.
        for _ in 0..<40 {
            if !reserved { break }
            guard eligible() else { return false }
            do { try await Task.sleep(nanoseconds: 50_000_000) } catch { return false }
        }
        guard eligible(), !reserved, let window = anchor.window else { return false }
        reserved = true
        defer { reserved = false }
        if pendingClose != nil {
            resumeCleanup()
            for _ in 0..<30 {
                guard eligible() else { return false }
                guard let old = pendingClose else { break }
                if !old.second.isPictureInPictureActive { old.releaseSource(); break }
                do { try await Task.sleep(nanoseconds: 50_000_000) } catch { return false }
            }
            guard pendingClose == nil else {
                Diagnostics.write("Island VideoCall deferred: previous helper still active")
                return false
            }
        }
        let size = CGSize(width: 300, height: 0.1)
        let host = UIView(frame: window.bounds)
        host.isUserInteractionEnabled = false
        host.accessibilityElementsHidden = true
        window.insertSubview(host, at: 0)
        // The inline source needs a real on-screen rect; only the PiP content
        // uses the sub-pixel height.
        let inlineView = UIView(frame: CGRect(x: 0, y: 0, width: size.width, height: 44))
        inlineView.center = CGPoint(x: host.bounds.midX, y: host.bounds.midY)
        inlineView.isOpaque = false
        host.addSubview(inlineView)
        defer { host.removeFromSuperview() }

        let content = AVPictureInPictureVideoCallViewController()
        content.preferredContentSize = size
        content.view.frame = CGRect(origin: .zero, size: size)
        content.view.isOpaque = false
        content.view.backgroundColor = .clear
        content.view.clipsToBounds = true
        let source = AVPictureInPictureController.ContentSource(
            activeVideoCallSourceView: inlineView, contentViewController: content
        )
        let second = AVPictureInPictureController(contentSource: source)
        let presentation = Presentation(second)
        second.delegate = presentation
        defer {
            if pendingClose !== presentation { presentation.releaseSource() }
        }
        second.canStartPictureInPictureAutomaticallyFromInline = false
        second.requiresLinearPlayback = true
        window.layoutIfNeeded()
        CATransaction.flush()
        do {
            try await Task.sleep(nanoseconds: 60_000_000)
            for _ in 0..<24 {
                if second.isPictureInPicturePossible { break }
                guard eligible() else { return false }
                try await Task.sleep(nanoseconds: 60_000_000)
            }
            guard eligible(), second.isPictureInPicturePossible else {
                Diagnostics.write("Island VideoCall unavailable possible=\(second.isPictureInPicturePossible)")
                return false
            }
        } catch { return false }
        Diagnostics.write("Island VideoCall start source=\(inlineView.bounds.size) preferred=\(size)")
        second.startPictureInPicture()
        do {
            for _ in 0..<25 {
                if presentation.started || !eligible() || presentation.ended { break }
                try await Task.sleep(nanoseconds: 65_000_000)
            }
            if !presentation.started && eligible() && !presentation.ended {
                Diagnostics.write("Island VideoCall start timed out")
            }
        } catch {
            Diagnostics.write("Island VideoCall cancelled")
        }
        let confirmed = await presentation.close()
        if !confirmed { pendingClose = presentation }
        let uninterrupted = eligible()
        let completed = confirmed && presentation.started && uninterrupted
        Diagnostics.write("Island VideoCall cleanup confirmed=\(confirmed) active=\(second.isPictureInPictureActive) completed=\(completed) interrupted=\(!uninterrupted)")
        return completed
    }
}
#endif
