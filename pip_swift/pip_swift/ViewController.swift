//
//  ViewController.swift
//  pip_swift
//

import UIKit
import AVKit
import AVFoundation
import CoreMedia
import CoreVideo
import SnapKit
import SwiftUI
import Darwin
import ObjectiveC

enum PiPEngineRoute: String, CaseIterable, Hashable {
    case videoCall
    case playerLayerGenerated
    case referenceIPA
    case referenceIPAPure

    var usesPlayerLayer: Bool {
        switch self {
        case .videoCall:
            return false
        case .playerLayerGenerated, .referenceIPA, .referenceIPAPure:
            return true
        }
    }

    var diagnosticsName: String {
        switch self {
        case .videoCall:
            return "VideoCallContentSource"
        case .playerLayerGenerated:
            return "PlayerLayerGeneratedLongH264"
        case .referenceIPA:
            return "PlayerLayerReferenceMOVComposition"
        case .referenceIPAPure:
            return "PlayerLayerReferencePure"
        }
    }
}

private struct ReferenceIPAVideoPreset {
    let resourceName: String
    let widthRatio: CGFloat
    let heightRatio: CGFloat

    var aspectRatio: CGFloat {
        widthRatio / max(heightRatio, 0.001)
    }
}

enum AppAppearancePreference {
    private static let darkModeForcedKey = "pip.home.darkModeForced"
    private static let lightModeForcedKey = "pip.home.lightModeForced"

    static var isDarkModeForced: Bool {
        get { UserDefaults.standard.bool(forKey: darkModeForcedKey) }
        set {
            setForced(newValue, animated: false)
        }
    }

    static var isLightModeForced: Bool {
        UserDefaults.standard.bool(forKey: lightModeForcedKey)
    }

    static var isStyleForced: Bool {
        isDarkModeForced
    }

    static var preferredStyle: UIUserInterfaceStyle {
        if isDarkModeForced {
            return .dark
        }
        return .unspecified
    }

    static func apply(to window: UIWindow?) {
        // Older 1.0.9+ builds could leave the app permanently forced light,
        // although this control is defined as Force Dark / Follow System.
        if isLightModeForced {
            UserDefaults.standard.set(false, forKey: lightModeForcedKey)
        }
        window?.overrideUserInterfaceStyle = preferredStyle
        window?.rootViewController?.overrideUserInterfaceStyle = preferredStyle
    }

    static func setForced(_ isForced: Bool, animated: Bool) {
        UserDefaults.standard.set(isForced, forKey: darkModeForcedKey)
        UserDefaults.standard.set(false, forKey: lightModeForcedKey)
        applyCurrentPreference(animated: animated)
    }

    static func setPreferredStyle(_ style: UIUserInterfaceStyle, animated: Bool) {
        switch style {
        case .dark:
            UserDefaults.standard.set(true, forKey: darkModeForcedKey)
            UserDefaults.standard.set(false, forKey: lightModeForcedKey)
        case .light:
            UserDefaults.standard.set(false, forKey: darkModeForcedKey)
            UserDefaults.standard.set(true, forKey: lightModeForcedKey)
        default:
            UserDefaults.standard.set(false, forKey: darkModeForcedKey)
            UserDefaults.standard.set(false, forKey: lightModeForcedKey)
        }
        applyCurrentPreference(animated: animated)
    }

    static func clearForcedStyle(animated: Bool) {
        UserDefaults.standard.set(false, forKey: darkModeForcedKey)
        UserDefaults.standard.set(false, forKey: lightModeForcedKey)
        applyCurrentPreference(animated: animated)
    }

    static func applyCurrentPreference(animated: Bool = false) {
        let windows = UIApplication.shared.connectedScenes
            .compactMap { $0 as? UIWindowScene }
            .flatMap(\.windows)

        // iOS 15-25 may leave an existing SwiftUI hierarchy with stale
        // appearance-dependent symbols after changing overrideUserInterfaceStyle.
        // Rebuilding the hosting hierarchy is handled by ViewController below;
        // keep this pass free of animated snapshots on those systems.
        if #unavailable(iOS 26.0) {
            UIView.performWithoutAnimation {
                windows.forEach { apply(to: $0) }
            }
            return
        }

        guard animated else {
            UIView.performWithoutAnimation {
                windows.forEach { apply(to: $0) }
            }
            return
        }

        UIView.performWithoutAnimation {
            windows.forEach { $0.layoutIfNeeded() }
        }

        let snapshots: [UIView] = windows.compactMap { window in
            guard let container = activeContentView(in: window),
                  let snapshot = container.snapshotView(afterScreenUpdates: false) else {
                return nil
            }
            snapshot.frame = container.bounds
            snapshot.autoresizingMask = [.flexibleWidth, .flexibleHeight]
            container.addSubview(snapshot)
            return snapshot
        }

        UIView.performWithoutAnimation {
            windows.forEach {
                apply(to: $0)
                $0.layoutIfNeeded()
                $0.rootViewController?.view.layoutIfNeeded()
            }
        }

        UIView.animate(
            withDuration: 0.14,
            delay: 0,
            options: [.allowUserInteraction, .beginFromCurrentState, .curveEaseInOut]
        ) {
            snapshots.forEach { $0.alpha = 0 }
        } completion: { _ in
            snapshots.forEach { $0.removeFromSuperview() }
            windows.forEach { forceRedraw($0) }
        }

        DispatchQueue.main.asyncAfter(deadline: .now() + 0.18) {
            windows.forEach { forceRedraw($0) }
        }
    }

    private static func activeContentView(in window: UIWindow) -> UIView? {
        if let tabBarController = window.rootViewController as? UITabBarController,
           let selectedView = tabBarController.selectedViewController?.view {
            return selectedView
        }
        return window.rootViewController?.view
    }

    private static func forceRedraw(_ window: UIWindow) {
        window.setNeedsLayout()
        window.layoutIfNeeded()
        window.rootViewController?.view.setNeedsLayout()
        window.rootViewController?.view.layoutIfNeeded()
        window.layer.setNeedsDisplay()
        window.rootViewController?.view.layer.setNeedsDisplay()
        forceRedraw(view: window)
    }

    private static func forceRedraw(view: UIView) {
        view.setNeedsLayout()
        view.layoutIfNeeded()
        view.setNeedsDisplay()
        view.layer.setNeedsDisplay()
        view.subviews.forEach { forceRedraw(view: $0) }
    }
}

private enum PlayerLayerPiPStartAudioMode {
    case ambientCategoryOnly
    case playbackCategoryOnly
    case playbackActive

    static var defaultStartupMode: PlayerLayerPiPStartAudioMode {
        // 9:39 / beta5 anchor: start with active playback so PiP is possible immediately,
        // then release the audio session after PiP starts.
        .playbackActive
    }

    var category: AVAudioSession.Category {
        switch self {
        case .ambientCategoryOnly:
            return .ambient
        case .playbackCategoryOnly, .playbackActive:
            return .playback
        }
    }

    var options: AVAudioSession.CategoryOptions {
        switch self {
        case .ambientCategoryOnly, .playbackCategoryOnly, .playbackActive:
            return .mixWithOthers
        }
    }

    var shouldActivateSession: Bool {
        switch self {
        case .ambientCategoryOnly, .playbackCategoryOnly:
            return false
        case .playbackActive:
            return true
        }
    }

    var logName: String {
        switch self {
        case .ambientCategoryOnly:
            return "ambient category only"
        case .playbackCategoryOnly:
            return "playback category only"
        case .playbackActive:
            return "playback active"
        }
    }
}

private final class PiPDelegateProxy: NSObject, AVPictureInPictureControllerDelegate {
    weak var owner: ViewController?

    init(owner: ViewController) {
        self.owner = owner
    }

    func pictureInPictureControllerWillStartPictureInPicture(_ pictureInPictureController: AVPictureInPictureController) {
        owner?.pictureInPictureControllerWillStartPictureInPicture(pictureInPictureController)
    }

    func pictureInPictureControllerDidStartPictureInPicture(_ pictureInPictureController: AVPictureInPictureController) {
        owner?.pictureInPictureControllerDidStartPictureInPicture(pictureInPictureController)
    }

    func pictureInPictureControllerWillStopPictureInPicture(_ pictureInPictureController: AVPictureInPictureController) {
        owner?.pictureInPictureControllerWillStopPictureInPicture(pictureInPictureController)
    }

    func pictureInPictureControllerDidStopPictureInPicture(_ pictureInPictureController: AVPictureInPictureController) {
        owner?.pictureInPictureControllerDidStopPictureInPicture(pictureInPictureController)
    }

    func pictureInPictureController(_ pictureInPictureController: AVPictureInPictureController, failedToStartPictureInPictureWithError error: Error) {
        owner?.pictureInPictureController(pictureInPictureController, failedToStartPictureInPictureWithError: error)
    }
}

class ViewController: UIViewController, AVPictureInPictureControllerDelegate {

    private var playerLayer: AVPlayerLayer!
    private var pipController: AVPictureInPictureController!
    private let pipCoexistenceExperiment = PiPCoexistenceExperiment()
    #if SELF_ISLAND
    private weak var islandReadyController: AVPictureInPictureController?
    private var islandHandoff: Task<Void, Never>?
    private enum IslandHandoffState { case pending, waitingForForeground, completed }
    private var islandHandoffState: IslandHandoffState = .pending

    @objc private func interruptIslandHandoff() {
        islandHandoff?.cancel()
        islandHandoff = nil
    }

    private func resetIslandHandoff() {
        interruptIslandHandoff()
        islandHandoffState = .pending
        islandReadyController = nil
    }

    private var islandPresentationReady: Bool {
        guard #available(iOS 16.1, *) else { return false }
        return UIDevice.current.userInterfaceIdiom == .phone &&
            UIApplication.shared.applicationState == .active &&
            !visibilityProtectedDataUnavailable && UIApplication.shared.isProtectedDataAvailable &&
            SelfIsland.shared.enabled && SelfIsland.shared.ready
    }

    private func scheduleIslandHandoff() {
        guard #available(iOS 16.1, *), islandPresentationReady,
              islandHandoffState == .pending, islandHandoff == nil,
              let original = islandReadyController, original === pipController,
              original.isPictureInPictureActive, !original.isPictureInPictureSuspended,
              let start = pipRuntimeStartedAt, wantsPiPActive, !isStoppingPiP,
              let anchor = viewIfLoaded, anchor.window?.windowScene?.activationState == .foregroundActive else { return }
        // Spend this foreground opportunity, not a lifetime retry budget.
        islandHandoffState = .waitingForForeground
        islandHandoff = Task { @MainActor [weak self, weak original, weak anchor] in
            guard let self else { return }
            defer { if !Task.isCancelled { self.islandHandoff = nil } }
            guard !Task.isCancelled, let original, let anchor, self.islandPresentationReady,
                  self.pipController === original, self.pipRuntimeStartedAt == start,
                  self.wantsPiPActive, !self.isStoppingPiP else { return }
            let completed = await IslandHandoff.run(anchor: anchor, original: original)
            guard !Task.isCancelled, self.pipController === original, self.pipRuntimeStartedAt == start else { return }
            if completed { self.islandHandoffState = .completed }
            Diagnostics.write("Island handoff original=\(self.pipController === original && original.isPictureInPictureActive) suspended=\(original.isPictureInPictureSuspended)")
        }
    }
    #endif
    private var isStoppingMaintainedControls = false
    private weak var lastMaintainedControlsController: AVPictureInPictureController?
    private weak var retiredNativeController: AVPictureInPictureController?
    private var nativeRetirementReason: String?
    private var lastStartedGeneration: Int?
    private var pipControllerGeneration = 0
    private var pipControlsSampleWorkItem: DispatchWorkItem?
    private var pipControlsTraceSessionID: UUID? {
        didSet {
            pipControlsSampleWorkItem?.cancel()
            pipControlsSampleWorkItem = nil
        }
    }
    private var isHiddenReferenceSession = false
    private let visibilityObserver = PiPVisibilityObserver()
    private var observedStashedOrUnderLock: Bool?
    private var visibilityProtectedDataUnavailable = !UIApplication.shared.isProtectedDataAvailable
    private var lastVisibilityRefreshPause: Bool?

    var shouldPauseBackgroundRefreshForVisibilityTrial: Bool {
        PiPVisibilityRefreshPolicy.shouldPause(
            enabled: PiPVisibilityRefreshPolicy.isEnabled,
            eligible: !shouldUsePlayerLayerPiPCompatibility && currentKeepAlivePolicy == .pipOnly,
            active: pipController?.isPictureInPictureActive == true,
            hidden: isPiPVisuallyHidden,
            suspended: isPiPSuspendedAtSide,
            stashedOrUnderLock: observedStashedOrUnderLock,
            protectedDataUnavailable: visibilityProtectedDataUnavailable
        )
    }

    private var shouldPauseContentRefreshForVisibilityTrial: Bool {
        PiPVisibilityRefreshPolicy.pauseContentUpdates && shouldPauseBackgroundRefreshForVisibilityTrial
    }

    private func updateVisibilityDrivenContentRefresh(reason: String) {
        if playerClock != nil { updatePlayerClock() }
        let paused = shouldPauseBackgroundRefreshForVisibilityTrial
        if paused && lastVisibilityRefreshPause != true { clockOverlayView?.resetReadings() }
        #if SELF_ISLAND
        if #available(iOS 16.1, *) { updateIslandRateDemand() }
        #endif
        if detectionOnly {
            updateDetectionObserver()
        } else if shouldPauseContentRefreshForVisibilityTrial {
            stopNativeContentRefresh()
            hiddenReferenceRenderView?.stop()
            stopClockTimer()
        } else if usesIOS15NativeContentRefresh {
            updateNativeContentRefresh()
        } else if isHiddenReferenceSession {
            configureHiddenReferenceRenderProbe(reason: reason)
        }
        guard lastVisibilityRefreshPause != paused else { return }
        lastVisibilityRefreshPause = paused
        AppDebugLogger.logCritical("Visibility refresh group B [\(reason)]: enabled=\(PiPVisibilityRefreshPolicy.isEnabled), visibilityPause=\(paused), contentPaused=\(shouldPauseContentRefreshForVisibilityTrial), pauseExtraBackgroundDriver=\(PiPVisibilityRefreshPolicy.pauseExtraBackgroundDriver && paused), hidden=\(isPiPVisuallyHidden), publicSuspended=\(isPiPSuspendedAtSide), stashedOrUnderLock=\(observedStashedOrUnderLock.map(String.init) ?? "unknown"), protectedDataUnavailable=\(visibilityProtectedDataUnavailable); playback/contentType/size/audio unchanged; battery accounting and global120 require device validation")
        NotificationCenter.default.post(name: Self.piPEngineRuntimeModeDidChangeNotification, object: nil)
    }

    private func observePiPVisibilityAfterStart(_ controller: AVPictureInPictureController) {
        guard PiPVisibilityRefreshPolicy.isEnabled, !shouldUsePlayerLayerPiPCompatibility,
              currentKeepAlivePolicy == .pipOnly else { return }
        observedStashedOrUnderLock = nil
        let installed: Bool
        if let proxy = PiPVisibilityObserver.proxy(for: controller) {
            installed = visibilityObserver.install(proxy: proxy) { [weak self, weak controller] value in
                guard let self, let controller, self.pipController === controller,
                      controller.isPictureInPictureActive, !self.isStoppingPiP else { return }
                let previous = self.observedStashedOrUnderLock
                self.observedStashedOrUnderLock = value
                if previous != value {
                    self.logPiPControlsTrace("stashOrLock changed")
                    if previous == true && !value {
                        self.checkWidgetRecovery()
                        self.samplePiPControls("unstashed")
                        self.repairControlsAfterTransition("unstashed")
                    }
                }
                self.updateVisibilityDrivenContentRefresh(reason: "private stashedOrUnderLock=\(value)")
            }
        } else {
            installed = false
        }
        AppDebugLogger.logCritical("Visibility refresh observer: installed=\(installed); private signal combines stash/lock, not a side/direction detector; public suspension and protected-data events are fallback signals only")
        updateVisibilityDrivenContentRefresh(reason: "didStart")
    }
    private var hiddenReferenceSessionID: UUID?
    private var hiddenReferenceRenderView: PiPHiddenReferenceRenderView?
    private lazy var pipDelegateProxy = PiPDelegateProxy(owner: self)
    private var pipSourceView: UIView!
    private var pipSourceWidthConstraint: Constraint?
    private var pipSourceHeightConstraint: Constraint?
    private var legacyCustomViewWidthConstraint: Constraint?
    private var legacyCustomViewHeightConstraint: Constraint?
    private var customView: UIView!
    private var textView: UITextView!
    private var clockOverlayView: ClockOverlayView!
    private var pipContentTapGesture: UITapGestureRecognizer?
    private var videoCallContentController: UIViewController?
    private var hostingController: UIHostingController<PiPHomeView>?
    private var nativeContentDisplayLink: CADisplayLink?
    private var detectionOnly = !DemoFrameRatePreference.isHighRefreshEnabled
    #if SELF_ISLAND
    private var islandRateTier: ClockTier?
    private var lastIslandFrame = -Double.infinity

    // Live Activities consume frame callbacks, not the label being rendered.
    // Neither the height nor a side stash changes this demand.
    @available(iOS 16.1, *)
    private func updateIslandRateDemand() {
        let requested = SelfIsland.shared.wantsRate && !isStoppingPiP
            && !visibilityProtectedDataUnavailable && !isPiPSuspendedAtSide
            && pipController?.isPictureInPictureActive == true
        guard requested != (islandRateTier != nil) else { return }
        islandRateTier = requested ? ClockTier(maximum: UIScreen.main.maximumFramesPerSecond) : nil
        lastIslandFrame = -.infinity
        if detectionOnly { updateDetectionObserver() }
        AppDebugLogger.logRuntime("Island rate sampling=\(requested)")
    }

    private func observeIslandRate(_ link: CADisplayLink) {
        guard islandRateTier != nil, !visibilityProtectedDataUnavailable,
              !isStoppingPiP, link.timestamp > lastIslandFrame else { return }
        if link.timestamp - lastIslandFrame > 0.8 { islandRateTier?.reset() }
        lastIslandFrame = link.timestamp
        let awaitingSample = islandRateTier?.current == nil
        islandRateTier?.observe(timestamp: link.timestamp, target: link.targetTimestamp,
                                backgroundDetection: detectionOnly && link === detectionObserver)
        if awaitingSample, islandRateTier?.current != nil, #available(iOS 16.1, *) {
            SelfIsland.shared.firstRateAvailable()
        }
    }
    #endif
    private var detectionObserver: CADisplayLink?
    private var lastDetectionTick = 0.0
    private var nativeContentLastLogTimestamp: CFTimeInterval?
    private var nativeContentTickCount = 0
    private final class NativeContentTarget: NSObject {
        weak var owner: ViewController?
        init(owner: ViewController) { self.owner = owner }
        @objc func tick(_ link: CADisplayLink) { owner?.updateNativeContent(link) }
        @objc func sample(_ link: CADisplayLink) { owner?.sampleDetection(link) }
    }
    private lazy var nativeContentTarget = NativeContentTarget(owner: self)
    private var playerLayerActivityDisplayLink: CADisplayLink?
    private var playerClock: PlayerClockFeed?
    private var playerClockVisible = false
    private var playerClockSource: String?
    private var hasPlayerClock: Bool { pipEngineRoute == .playerLayerGenerated && !isExtremeSilentModeEnabled }
    private var clockRenderTimer: Timer?
    private var pipRuntimeTimer: Timer?
    private var lastPlayerLayerActivityNudgeAt: CFTimeInterval = 0
    private var lastClockRenderTick = -1
    private var controlsRepair: DispatchWorkItem?
    private var windowsBeforePiPStart: Set<ObjectIdentifier> = []
    private var playerEndObserver: NSObjectProtocol?
    private var backgroundTask: UIBackgroundTaskIdentifier = .invalid
    private var isLockScreenAudioBoostActive = false
    private var isPiPTransitioning = false
    private var isStoppingPiP = false
    private var pendingPiPStartWorkItem: DispatchWorkItem?
    private var pipStartTimeoutWorkItem: DispatchWorkItem?
    private var pipTransitionWatchdogWorkItem: DispatchWorkItem?
    private var pendingPlayerItemReloadWorkItem: DispatchWorkItem?
    private var backingVideoJob: BlockOperation?
    private var pendingVideoSpec: BackingVideoSpec?
    private var onBackingVideoReady: (() -> Void)?
    private var preparedBackingVideo: (spec: BackingVideoSpec, lease: GeneratedPiPVideoCache.Lease)?
    private var playingVideoLease: GeneratedPiPVideoCache.Lease?
    private var pendingPlayerLayerAudioReleaseWorkItem: DispatchWorkItem?
    private var hasPrimedPlayerLayerPiPStart = false
    private var playerLayerPiPStartAudioMode: PlayerLayerPiPStartAudioMode = .defaultStartupMode
    private var pipTransitionStartedAt: Date?
    private var pipTransitionReason = "未知"
    private var pipTransitionExpectedActive: Bool?
    private var pipExpectedActiveBeforeStop: Bool?
    private var didRecoverStalePiPStop = false
    private var pendingShortcutPiPStartRetry: DispatchWorkItem?
    private var shortcutPiPStartRetryRemaining = 0
    private var shortcutRetryPreservesMinimumHeight = false
    private var pendingPiPEngineRouteAfterStop: PiPEngineRoute?
    private var pendingShortcutPiPStopRetry: DispatchWorkItem?
    private var pendingShortcutPiPStopRetryRemaining = 0
    private var shouldStopPiPAfterCurrentTransition = false
    private var shouldHidePiPAfterShortcutStart = false
    private var heightBeforeQuickHide: CGFloat?
    private var shouldResignForegroundAfterPiPClose = false
    private var isClosingPiPFromCustomContentTap = false
    private var windowsHiddenForPiPClose: [(window: UIWindow, alpha: CGFloat)] = []
    private weak var pipDirectCloseGestureHost: UIView?
    private var pipDirectCloseTapGesture: UITapGestureRecognizer?
    private var playerStallObserver: NSObjectProtocol?
    private var playerPauseObserver: NSKeyValueObservation?
    private var playerLayerTimeControlObserver: NSKeyValueObservation?
    private var systemAppearanceFollowTimer: Timer?
    private var lastObservedSystemAppearance: UIUserInterfaceStyle = .unspecified
    private var lastPlayerLayerPipelineRecoveryAt: CFTimeInterval = 0
    private var isAutoHiddenOverheadPaused = false
    private var isPreviewingPiPHeight = false
    private var didRetryLegacyPiPStart = false
    private var didFallbackLegacyPiPControlsStyle = false
    private var pipControlsStyleOverride: Int?
    private var isLegacyPlayerLayerFallbackActive = false
    private var isCompactPiPStyle = true
    private var isLoadingHomePreferences = false
    private var hasPreparedPiPInfrastructure = false
    private var wantsPiPActive = false
    private var isOwnPiPConfirmedActive = false
    private var pipRuntimeStartedAt: Date?
    private var pipRuntimeDuration: TimeInterval = 0
    private var pipRuntimeStoppedAtText = L10n.text("暂无", "None")
    private var isPiPStatusInfoVisible = false {
        didSet {
            guard oldValue != isPiPStatusInfoVisible else { return }
            updateHomeView()
        }
    }
    private var overlayResetToken = 0
    private var isSettingsExpanded = false {
        didSet {
            guard oldValue != isSettingsExpanded else { return }
            updateHomeView()
        }
    }
    private var remembersPiPHeight = true {
        didSet {
            guard oldValue != remembersPiPHeight else { return }
            if !isLoadingHomePreferences {
                UserDefaults.standard.set(remembersPiPHeight, forKey: userDefaultsRememberPiPHeightKey)
            }
            if remembersPiPHeight && !isLoadingHomePreferences {
                saveCurrentPiPHeightPreference()
            }
            updateHomeView()
        }
    }
    private var requiresPiPCloseConfirmation = false {
        didSet {
            guard oldValue != requiresPiPCloseConfirmation else { return }
            if !isLoadingHomePreferences {
                UserDefaults.standard.set(requiresPiPCloseConfirmation, forKey: userDefaultsPiPCloseConfirmationKey)
            }
            updateHomeView()
        }
    }
    private var hidesPiPWhenDocked = false {
        didSet {
            guard oldValue != hidesPiPWhenDocked else { return }
            if !isLoadingHomePreferences {
                UserDefaults.standard.set(hidesPiPWhenDocked, forKey: userDefaultsHidePiPWhenDockedKey)
            }
            updateHomeView()
        }
    }
    private var isClockModeEnabled: Bool {
        isClockModeFeatureEnabled && !shouldUsePlayerLayerPiPCompatibility && !isExtremeSilentModeEnabled
    }
    private var isDarkModeForced = AppAppearancePreference.isDarkModeForced {
        didSet {
            guard oldValue != isDarkModeForced else { return }
            if !isLoadingHomePreferences && !isSyncingAppearancePreferenceState {
                AppAppearancePreference.setForced(
                    isDarkModeForced,
                    animated: shouldAnimateNextAppearancePreferenceChange
                )
            }
            updateHomeView()
        }
    }
    private var shouldAnimateNextAppearancePreferenceChange = false
    private var isSyncingAppearancePreferenceState = false
    private var isPiPStoppedNotificationEnabled = KeepAliveNotificationTester.isPiPStoppedNotificationEnabled {
        didSet {
            guard oldValue != isPiPStoppedNotificationEnabled else { return }
            if !isLoadingHomePreferences {
                KeepAliveNotificationTester.isPiPStoppedNotificationEnabled = isPiPStoppedNotificationEnabled
            }
            updateHomeView()
        }
    }
    private var isBackgroundInterruptionNotificationEnabled = KeepAliveNotificationTester.isBackgroundProbeEnabled {
        didSet {
            guard oldValue != isBackgroundInterruptionNotificationEnabled else { return }
            if !isLoadingHomePreferences {
                KeepAliveNotificationTester.isBackgroundProbeEnabled = isBackgroundInterruptionNotificationEnabled
            }
            updateHomeView()
        }
    }
    private var keepAliveNotificationFrequency = KeepAliveNotificationTester.probeFrequency {
        didSet {
            guard oldValue != keepAliveNotificationFrequency else { return }
            if !isLoadingHomePreferences {
                KeepAliveNotificationTester.probeFrequency = keepAliveNotificationFrequency
            }
            updateHomeView()
        }
    }
    private var keepsPiPStatusInfoPersistent = true {
        didSet {
            guard oldValue != keepsPiPStatusInfoPersistent else { return }
            if !isLoadingHomePreferences {
                UserDefaults.standard.set(keepsPiPStatusInfoPersistent, forKey: userDefaultsPiPStatusInfoPersistentKey)
            }
            if keepsPiPStatusInfoPersistent {
                isPiPStatusInfoVisible = true
            } else {
                isPiPStatusInfoVisible = false
            }
            updateHomeView()
        }
    }
    private var pipEngineRoute: PiPEngineRoute = .videoCall {
        didSet {
            guard oldValue != pipEngineRoute else { return }
            if !isLoadingHomePreferences {
                UserDefaults.standard.set(pipEngineRoute.rawValue, forKey: userDefaultsPiPEngineRouteKey)
                UserDefaults.standard.set(pipEngineRoute.usesPlayerLayer, forKey: userDefaultsPlayerLayerRouteEnabledKey)
            }
            NotificationCenter.default.post(name: Self.piPEngineRuntimeModeDidChangeNotification, object: nil)
            if !pipEngineRoute.usesPlayerLayer, isExtremeSilentModeEnabled {
                isExtremeSilentModeEnabled = false
            }
            applyExtremeSilentModeIfNeeded(reason: "底层切换")
            updateHomeView()
        }
    }
    private var isExtremeSilentModeEnabled = false {
        didSet {
            guard oldValue != isExtremeSilentModeEnabled else { return }
            if !isLoadingHomePreferences {
                UserDefaults.standard.set(isExtremeSilentModeEnabled, forKey: userDefaultsExtremeSilentModeEnabledKey)
            }
            if isExtremeSilentModeEnabled, isContentExtremeModeEnabled {
                isContentExtremeModeEnabled = false
            }
            NotificationCenter.default.post(name: Self.piPEngineRuntimeModeDidChangeNotification, object: nil)
            applyExtremeSilentModeIfNeeded(reason: "纯净模式切换")
            updateHomeView()
        }
    }
    private var isContentExtremeModeEnabled = false {
        didSet {
            guard oldValue != isContentExtremeModeEnabled else { return }
            if !isLoadingHomePreferences {
                UserDefaults.standard.set(isContentExtremeModeEnabled, forKey: userDefaultsContentExtremeModeEnabledKey)
            }
            if isContentExtremeModeEnabled, isExtremeSilentModeEnabled {
                isExtremeSilentModeEnabled = false
            }
            NotificationCenter.default.post(name: Self.piPEngineRuntimeModeDidChangeNotification, object: nil)
            applyContentExtremeModeIfNeeded(reason: "内容极限模式切换")
            updateHomeView()
        }
    }
    private lazy var pipHeight: CGFloat = compactPiPHeight
    private var isPiPActiveForUI = false {
        didSet {
            guard oldValue != isPiPActiveForUI else { return }
            updateHomeView()
        }
    }
    private let textPiPWidth: CGFloat = 300
    private var clockResizeRevision: UInt = 0
    private enum ClockRecovery { case idle, stopping, waitingForActive, reopening }
    private var clockRecovery = ClockRecovery.idle
    private var clockReference: ClockSizeReference?
    private var pendingStandardCheck: UInt?
    private var deferredClockSize: (CGSize, ClockResizeAction)?

    private var canCorrectClock: Bool {
        shouldRenderClockMode && UIApplication.shared.applicationState == .active
            && UIApplication.shared.isProtectedDataAvailable && pipSourceView?.window != nil
            && pendingPiPEngineRouteAfterStop == nil && !isClosingPiPFromCustomContentTap
    }

    private func cancelClockCorrection() {
        clockResizeRevision &+= 1
        pendingStandardCheck = nil
        deferredClockSize = nil
        clockRecovery = .idle
    }
    private var isClockModeFeatureEnabled: Bool {
        if #available(iOS 26.0, *) {
            return true
        }
        return false
    }
    private let defaultPiPHeight: CGFloat = 120
    private let compactPiPHeight = ClockSizeDraft.defaultSize.height
    private let minPiPHeight: CGFloat = 0.1
    private let playerLayerHiddenSurfaceHeight: CGFloat = 1
    private let playerLayerDefaultPiPHeight: CGFloat = 22
    private let maxPiPHeight: CGFloat = 220
    private let playerLayerAudioReleaseDelay: TimeInterval = 0.25
    private let playerLayerActivePlaybackFallbackAttempt = 8
    private let referenceIPATimelineDuration = CMTime(seconds: 120, preferredTimescale: 600)
    private let referenceIPAVideoPresets: [ReferenceIPAVideoPreset] = [
        ReferenceIPAVideoPreset(resourceName: "fc_ref_1_2", widthRatio: 1, heightRatio: 2),
        ReferenceIPAVideoPreset(resourceName: "fc_ref_6_9", widthRatio: 6, heightRatio: 9),
        ReferenceIPAVideoPreset(resourceName: "fc_ref_1_1", widthRatio: 1, heightRatio: 1),
        ReferenceIPAVideoPreset(resourceName: "fc_ref_16_9", widthRatio: 16, heightRatio: 9),
        ReferenceIPAVideoPreset(resourceName: "fc_ref_2_1", widthRatio: 2, heightRatio: 1),
        ReferenceIPAVideoPreset(resourceName: "fc_ref_16_7", widthRatio: 16, heightRatio: 7),
        ReferenceIPAVideoPreset(resourceName: "fc_ref_10_1", widthRatio: 10, heightRatio: 1),
        ReferenceIPAVideoPreset(resourceName: "fc_ref_160_12", widthRatio: 160, heightRatio: 12),
        ReferenceIPAVideoPreset(resourceName: "fc_ref_20_1", widthRatio: 20, heightRatio: 1),
        ReferenceIPAVideoPreset(resourceName: "fc_ref_30_1", widthRatio: 30, heightRatio: 1),
        ReferenceIPAVideoPreset(resourceName: "fc_ref_50_1", widthRatio: 50, heightRatio: 1)
    ]
    private let userDefaultsRememberPiPHeightKey = "pip.home.rememberPiPHeight"
    private let userDefaultsPiPHeightKey = "pip.home.rememberedPiPHeight"
    private let videoCallHeightKey = "pip.home.videoCallHeight"
    private let userDefaultsPiPRuntimeStartedAtKey = "pip.home.runtimeStartedAt"
    private let userDefaultsPiPRuntimeDurationKey = "pip.home.runtimeDuration"
    private let userDefaultsPiPRuntimeWasActiveKey = "pip.home.runtimeWasActive"
    private let userDefaultsPiPRuntimeStoppedAtTextKey = "pip.home.runtimeStoppedAtText"
    private let userDefaultsPiPRuntimeLastConfirmedAtKey = "pip.home.runtimeLastConfirmedAt"
    private let userDefaultsPiPRuntimeExpectedStopAtKey = "pip.home.runtimeExpectedStopAt"
    private let pipRuntimeHeartbeatTimeout: TimeInterval = 90
    private let userDefaultsPiPStatusInfoPersistentKey = "pip.home.pipStatusInfoPersistent"
    private let userDefaultsPiPEngineRouteKey = "pip.home.engineRoute"
    private let userDefaultsPlayerLayerRouteEnabledKey = "pip.home.playerLayerRouteEnabled"
    private let userDefaultsExtremeSilentModeEnabledKey = "pip.home.extremeSilentModeEnabled"
    private let userDefaultsContentExtremeModeEnabledKey = "pip.home.contentExtremeModeEnabled"
    private let userDefaultsHidePiPWhenDockedKey = "pip.home.hideWhenDocked"
    private let userDefaultsPiPCloseConfirmationKey = "pip.home.confirmBeforeClosing"
    static let userDefaultsIOS26AudioKeepAliveKey = "pip.keepAlive.iOS26AudioEnabled"
    static let userDefaultsIOS26PiPOnlyKeepAliveKey = "pip.keepAlive.iOS26PiPOnlyEnabled"
    static let iOS26KeepAliveModeDidChangeNotification = Notification.Name("pip.iOS26KeepAliveModeDidChange")
    static let piPEngineRuntimeModeDidChangeNotification = Notification.Name("pip.engineRuntimeModeDidChange")
    private var currentPiPSize: CGSize {
        return CGSize(width: currentPiPWidth, height: effectivePiPSurfaceHeight)
    }
    private var currentPiPWidth: CGFloat {
        shouldRenderClockMode ? ClockWindowPreset.size(for: clampedPiPHeight).width : textPiPWidth
    }
    private var clampedPiPHeight: CGFloat {
        return clampedHeight(pipHeight)
    }
    private var currentMinimumPiPHeight: CGFloat {
        shouldUsePlayerLayerPiPCompatibility ? playerLayerHiddenSurfaceHeight : minPiPHeight
    }
    private var currentPiPHeightStep: CGFloat {
        shouldUsePlayerLayerPiPCompatibility ? 1 : 0.1
    }
    private var effectivePiPSurfaceHeight: CGFloat {
        guard shouldUsePlayerLayerPiPCompatibility, isPiPVisuallyHidden else {
            return clampedPiPHeight
        }
        return playerLayerHiddenSurfaceHeight
    }
    private var pipHeightForDisplay: String {
        formattedHeight(clampedPiPHeight)
    }
    private var pipStatusTitle: String {
        guard isPiPRuntimeActive else {
            return L10n.text("待启用", "Ready")
        }
        return clampedPiPHeight <= 0.15
            ? L10n.text("运行中-已隐藏", "Hidden")
            : L10n.text("运行中", "Running")
    }

    private var isPiPVisuallyHidden: Bool {
        !shouldUsePlayerLayerPiPCompatibility && clampedPiPHeight <= 0.15
    }
    private var isPiPSuspendedAtSide: Bool {
        guard pipController?.isPictureInPictureActive == true else { return false }
        return pipController.isPictureInPictureSuspended
    }
    private var shouldRenderClockMode: Bool {
        isClockModeEnabled && !isPiPVisuallyHidden
    }
    private var pipStatusColor: UIColor {
        isPiPRuntimeActive ? .systemBlue : .secondaryLabel
    }
    private var isPiPRuntimeActive: Bool {
        pipRuntimeStartedAt != nil && isOwnPiPConfirmedActive && (pipController?.isPictureInPictureActive ?? false)
    }
    private var pipRuntimeDurationForDisplay: String {
        if let pipRuntimeStartedAt {
            return formattedRuntime(Date().timeIntervalSince(pipRuntimeStartedAt))
        }
        return formattedRuntime(pipRuntimeDuration)
    }
    private var needsLegacyPiPCompatibility: Bool {
        if #available(iOS 19.0, *) {
            return false
        }
        return true
    }
    private var shouldUsePlayerLayerPiPCompatibility: Bool {
        // 默认使用 beta3 修复后的 VideoCall contentSource 路线，保留 0.1pt 隐藏能力。
        // 高级设置可切到参考悬浮时钟逻辑的 PlayerLayer 路线，用于排查/规避 UIView 合成开销。
        return pipEngineRoute.usesPlayerLayer || isLegacyPlayerLayerFallbackActive
    }
    private var isPlayerLayerRouteEnabled: Bool {
        pipEngineRoute.usesPlayerLayer
    }
    private var isReferenceIPAPureRoute: Bool {
        pipEngineRoute == .referenceIPAPure
    }
    private var shouldAttachCustomViewInPlayerLayerPiP: Bool {
        false
    }
    private var isWaitingForLaunchCelebrationAuthorization = false

    private var isCurrentAppearanceDark: Bool {
        traitCollection.userInterfaceStyle == .dark
    }

    private var currentSystemAppearance: UIUserInterfaceStyle {
        UIApplication.shared.connectedScenes
            .compactMap { $0 as? UIWindowScene }
            .first?
            .traitCollection
            .userInterfaceStyle ?? traitCollection.userInterfaceStyle
    }

    override func viewDidLoad() {
        super.viewDidLoad()

        AppDebugLogger.log("画中画初始化前，应用窗口数：\(allApplicationWindows().count)")
        DiagnosticsRuntimeState.updateCurrentPage("悬浮窗")
        AppDebugLogger.trimOnLaunch()
        AppDebugLogger.registerBackgroundFlush()
        AppDebugLogger.logRuntime("Home viewDidLoad; new process/page initialization, not proof of termination cause")
        #if SELF_ISLAND
        if #available(iOS 16.1, *), SelfSignedPolicy.widgetInstalled {
            NotificationCenter.default.addObserver(self, selector: #selector(interruptIslandHandoff),
                                                   name: UIApplication.willResignActiveNotification, object: nil)
            SelfIsland.shared.readinessChanged = { [weak self] ready in
                guard let self else { return }
                if ready {
                    self.scheduleIslandHandoff()
                } else {
                    self.interruptIslandHandoff()
                    self.islandHandoffState = .pending
                }
            }
            SelfIsland.shared.readHz = { [weak self] in
                guard let self, !self.visibilityProtectedDataUnavailable, !self.isPiPSuspendedAtSide,
                      !self.isStoppingPiP, self.pipController?.isPictureInPictureActive == true else { return nil }
                guard CACurrentMediaTime() - self.lastIslandFrame < 1 else { return nil }
                return self.islandRateTier?.current
            }
            SelfIsland.shared.rateDemandChanged = { [weak self] in self?.updateIslandRateDemand() }
            SelfIsland.shared.rateAvailabilityChanged = { [weak self] in self?.publishCurrentWidget(transition: false) }
            SelfIsland.shared.isSuspended = { [weak self] in self?.isPiPSuspendedAtSide ?? false }
            SelfIsland.shared.appear()
        }
        #endif
        PowerUsageLogger.markLaunch()
        KeepAliveNotificationTester.sanitizeOnLaunch()
        let keepAliveInterruptionNotice = KeepAliveLogger.markAppLaunch()

        loadHomePreferences()
        PiPRefreshRequestTrial.migrateDefaultBaselineIfNeeded(isReleaseBuild: !L10n.isBetaBuild)
        let retiredCoexistenceKeys = PiPCoexistencePreferences.migrate()
        AppDebugLogger.logCritical("Coexistence preference audit: removedRetiredKeys=\(retiredCoexistenceKeys), route=\(pipEngineRoute.rawValue), policy=\(currentKeepAlivePolicy.diagnosticsName); height/mode/user settings preserved; contentType is runtime-only, not a disk cache")
        loadPiPRuntimeState()
        PiPWidgetPublisher.publish(pipRuntimeStartedAt, coldRecovery: true)
        setupSwiftUI()
        lastObservedSystemAppearance = currentSystemAppearance
        startSystemAppearanceFollowTimerIfNeeded()
        if let keepAliveInterruptionNotice {
            KeepAliveNotificationTester.presentLaunchInterruptionAlert(keepAliveInterruptionNotice, from: self)
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.0) { [weak self] in
                guard let self else { return }
                KeepAliveNotificationTester.presentPendingLocalNotificationAlertIfNeeded(from: self)
            }
        } else {
            KeepAliveNotificationTester.presentPendingLocalNotificationAlertIfNeeded(from: self)
        }

        NotificationCenter.default.addObserver(self, selector: #selector(handleEnterForeground), name: UIApplication.willEnterForegroundNotification, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(handleDidBecomeActive), name: UIApplication.didBecomeActiveNotification, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(handleEnterBackground), name: UIApplication.didEnterBackgroundNotification, object: nil)
        PiPWidgetPublisher.listen()
        NotificationCenter.default.addObserver(self, selector: #selector(widgetSceneDisconnected(_:)), name: UIScene.didDisconnectNotification, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(refreshWidgetOnDemand), name: .selfWidgetProbe, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(confirmTimeline), name: .selfTimelineProbe, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(confirmTimeline), name: .selfControlProbe, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(finishWidgetsOnExit), name: UIApplication.willTerminateNotification, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(handleProtectedDataWillBecomeUnavailable), name: UIApplication.protectedDataWillBecomeUnavailableNotification, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(handleProtectedDataDidBecomeAvailable), name: UIApplication.protectedDataDidBecomeAvailableNotification, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(handleKeepAliveModeDidChange), name: Self.iOS26KeepAliveModeDidChangeNotification, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(refreshDetectionMode), name: DemoFrameRatePreference.didChangeNotification, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(handleFrameRatePreferenceDidChange), name: FrameRatePreference.didChangeNotification, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(handleLanguageDidChange), name: L10n.languageDidChangeNotification, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(handleRefreshRequestTrialChanged), name: PiPRefreshRequestTrial.didChangeNotification, object: nil)
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        if !shouldResignForegroundAfterPiPClose {
            restoreForegroundWindowsHiddenForPiPCloseIfNeeded()
        }
        DiagnosticsRuntimeState.updateCurrentPage("悬浮窗")
        updateDiagnosticsPiPState()
        enableDefaultPiPStoppedNotificationAfterLaunchCelebrationIfNeeded()
    }

    override func traitCollectionDidChange(_ previousTraitCollection: UITraitCollection?) {
        super.traitCollectionDidChange(previousTraitCollection)
        guard previousTraitCollection?.userInterfaceStyle != traitCollection.userInterfaceStyle else { return }
        updateHomeView()
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        guard playerLayer != nil else { return }
        centerPlayerLayer()
    }

    override func viewWillDisappear(_ animated: Bool) {
        super.viewWillDisappear(animated)
        if isSettingsExpanded {
            isSettingsExpanded = false
        }
    }

    deinit {
        backingVideoJob?.cancel()
        stopNativeContentRefresh()
        hiddenReferenceRenderView?.stop()
        if let token = hiddenReferenceSessionID { PiPHiddenReferenceMode.end(owner: token) }
        if isHiddenReferenceSession { pipSourceView?.removeFromSuperview() }
        if let playerEndObserver = playerEndObserver {
            NotificationCenter.default.removeObserver(playerEndObserver)
        }
        if let playerStallObserver = playerStallObserver {
            NotificationCenter.default.removeObserver(playerStallObserver)
        }
        playerPauseObserver?.invalidate()
        playerLayerTimeControlObserver?.invalidate()
        stopSystemAppearanceFollowTimer()
        stopPiPRuntimeTimer()
        NotificationCenter.default.removeObserver(self)
        pendingPiPStartWorkItem?.cancel()
        pipStartTimeoutWorkItem?.cancel()
        pipTransitionWatchdogWorkItem?.cancel()
        pendingPlayerItemReloadWorkItem?.cancel()
        pendingPlayerLayerAudioReleaseWorkItem?.cancel()
        pendingShortcutPiPStartRetry?.cancel()
        cancelShortcutPiPStopRetry()
        hasPrimedPlayerLayerPiPStart = false
        stopClockTimer()
        endBackgroundTask()
    }

    private func setupSwiftUI() {
        let rootView = PiPHomeView(
            isPiPActive: Binding(
                get: { [weak self] in self?.isPiPActiveForUI ?? false },
                set: { [weak self] newValue in self?.isPiPActiveForUI = newValue }
            ),
            isPiPStatusInfoVisible: Binding(
                get: { [weak self] in self?.isPiPStatusInfoVisible ?? false },
                set: { [weak self] newValue in self?.isPiPStatusInfoVisible = newValue }
            ),
            pipHeight: pipHeightForDisplay,
            keepAliveMode: KeepAliveModeText.current,
            keepAliveModeDescription: KeepAliveModeText.currentDescription,
            pipStatusTitle: pipStatusTitle,
            pipStatusColor: pipStatusColor,
            pipRunningDuration: pipRuntimeDurationForDisplay,
            pipStoppedAtText: pipRuntimeStoppedAtText,
            pipRuntimeLabel: L10n.text("已运行时间：", "Runtime: "),
            pipStoppedAtLabel: L10n.text("上次关闭时间：", "Last stopped: "),
            pipRuntimeStartedAt: pipRuntimeStartedAt,
            overlayResetToken: overlayResetToken,
            isDarkModeForced: isDarkModeForced,
            isCurrentAppearanceDark: isCurrentAppearanceDark,
            isPiPStoppedNotificationEnabled: isPiPStoppedNotificationEnabled,
            isBackgroundInterruptionNotificationEnabled: isBackgroundInterruptionNotificationEnabled,
            keepAliveNotificationFrequency: keepAliveNotificationFrequency,
            keepsPiPStatusInfoPersistent: keepsPiPStatusInfoPersistent,
            remembersPiPHeight: remembersPiPHeight,
            requiresPiPCloseConfirmation: requiresPiPCloseConfirmation,
            hidesPiPWhenDocked: hidesPiPWhenDocked,
            pipEngineRoute: pipEngineRoute,
            isExtremeSilentModeEnabled: isExtremeSilentModeEnabled,
            isContentExtremeModeEnabled: isContentExtremeModeEnabled,
            isSettingsExpanded: isSettingsExpanded,
            onTogglePiP: { [weak self] in self?.togglePiP() },
            onStartAndHidePiP: { [weak self] in self?.startPiPAndHideFromHome() },
            onShowTutorial: { [weak self] in self?.presentTutorial() },
            onShowRefreshComparison: { [weak self] in self?.presentRefreshComparison() },
            onShowSelfTool: { [weak self] in self?.presentSelfTool($0) },
            onToggleStyle: { [weak self] in self?.togglePiPStyle() },
            onCustomizeHeight: { [weak self] in self?.presentPiPHeightEditor() },
            onToggleAppearanceMode: { [weak self] in self?.toggleAppearanceMode() },
            onSetPiPStoppedNotificationEnabled: { [weak self] newValue in self?.setPiPStoppedNotificationEnabled(newValue) },
            onSetBackgroundInterruptionNotificationEnabled: { [weak self] newValue in self?.setBackgroundInterruptionNotificationEnabled(newValue) },
            onSetKeepAliveNotificationFrequency: { [weak self] frequency in self?.setKeepAliveNotificationFrequency(frequency) },
            onSetPiPStatusInfoPersistent: { [weak self] newValue in self?.setPiPStatusInfoPersistent(newValue) },
            onToggleSettings: { [weak self] in self?.toggleSettingsPanel() },
            onDismissSettings: { [weak self] in self?.dismissSettingsPanel() },
            onSetRememberPiPHeight: { [weak self] newValue in self?.setRememberPiPHeight(newValue) },
            onSetPiPCloseConfirmationRequired: { [weak self] newValue in self?.setPiPCloseConfirmationRequired(newValue) },
            onSetHidePiPWhenDocked: { [weak self] newValue in self?.setHidePiPWhenDocked(newValue) },
            onSetPiPEngineRoute: { [weak self] route in self?.setPiPEngineRoute(route) },
            onSetExtremeSilentModeEnabled: { [weak self] newValue in self?.setExtremeSilentModeEnabled(newValue) },
            onSetContentExtremeModeEnabled: { [weak self] newValue in self?.setContentExtremeModeEnabled(newValue) }
        )
        let hostingController = UIHostingController(rootView: rootView)
        self.hostingController = hostingController

        addChild(hostingController)
        view.addSubview(hostingController.view)
        hostingController.view.backgroundColor = .systemBackground
        hostingController.view.snp.makeConstraints { make in
            make.edges.equalToSuperview()
        }
        hostingController.didMove(toParent: self)
    }

    private func rebuildHomeHostingControllerForLegacyAppearance() {
        guard #unavailable(iOS 26.0) else { return }
        guard let hostingController else { return }

        UIView.performWithoutAnimation {
            hostingController.willMove(toParent: nil)
            hostingController.view.removeFromSuperview()
            hostingController.removeFromParent()
            self.hostingController = nil
            setupSwiftUI()
            view.layoutIfNeeded()
        }
    }

    private func updateHomeView() {
        recoverStalePiPStopTransitionIfNeeded(reason: "刷新首页")
        syncPiPRuntimeDisplayState()
        syncPiPRuntimeTimerState()
        hostingController?.rootView = PiPHomeView(
            isPiPActive: Binding(
                get: { [weak self] in self?.isPiPActiveForUI ?? false },
                set: { [weak self] newValue in self?.isPiPActiveForUI = newValue }
            ),
            isPiPStatusInfoVisible: Binding(
                get: { [weak self] in self?.isPiPStatusInfoVisible ?? false },
                set: { [weak self] newValue in self?.isPiPStatusInfoVisible = newValue }
            ),
            pipHeight: pipHeightForDisplay,
            keepAliveMode: KeepAliveModeText.current,
            keepAliveModeDescription: KeepAliveModeText.currentDescription,
            pipStatusTitle: pipStatusTitle,
            pipStatusColor: pipStatusColor,
            pipRunningDuration: pipRuntimeDurationForDisplay,
            pipStoppedAtText: pipRuntimeStoppedAtText,
            pipRuntimeLabel: L10n.text("已运行时间：", "Runtime: "),
            pipStoppedAtLabel: L10n.text("上次关闭时间：", "Last stopped: "),
            pipRuntimeStartedAt: pipRuntimeStartedAt,
            overlayResetToken: overlayResetToken,
            isDarkModeForced: isDarkModeForced,
            isCurrentAppearanceDark: isCurrentAppearanceDark,
            isPiPStoppedNotificationEnabled: isPiPStoppedNotificationEnabled,
            isBackgroundInterruptionNotificationEnabled: isBackgroundInterruptionNotificationEnabled,
            keepAliveNotificationFrequency: keepAliveNotificationFrequency,
            keepsPiPStatusInfoPersistent: keepsPiPStatusInfoPersistent,
            remembersPiPHeight: remembersPiPHeight,
            requiresPiPCloseConfirmation: requiresPiPCloseConfirmation,
            hidesPiPWhenDocked: hidesPiPWhenDocked,
            pipEngineRoute: pipEngineRoute,
            isExtremeSilentModeEnabled: isExtremeSilentModeEnabled,
            isContentExtremeModeEnabled: isContentExtremeModeEnabled,
            isSettingsExpanded: isSettingsExpanded,
            onTogglePiP: { [weak self] in self?.togglePiP() },
            onStartAndHidePiP: { [weak self] in self?.startPiPAndHideFromHome() },
            onShowTutorial: { [weak self] in self?.presentTutorial() },
            onShowRefreshComparison: { [weak self] in self?.presentRefreshComparison() },
            onShowSelfTool: { [weak self] in self?.presentSelfTool($0) },
            onToggleStyle: { [weak self] in self?.togglePiPStyle() },
            onCustomizeHeight: { [weak self] in self?.presentPiPHeightEditor() },
            onToggleAppearanceMode: { [weak self] in self?.toggleAppearanceMode() },
            onSetPiPStoppedNotificationEnabled: { [weak self] newValue in self?.setPiPStoppedNotificationEnabled(newValue) },
            onSetBackgroundInterruptionNotificationEnabled: { [weak self] newValue in self?.setBackgroundInterruptionNotificationEnabled(newValue) },
            onSetKeepAliveNotificationFrequency: { [weak self] frequency in self?.setKeepAliveNotificationFrequency(frequency) },
            onSetPiPStatusInfoPersistent: { [weak self] newValue in self?.setPiPStatusInfoPersistent(newValue) },
            onToggleSettings: { [weak self] in self?.toggleSettingsPanel() },
            onDismissSettings: { [weak self] in self?.dismissSettingsPanel() },
            onSetRememberPiPHeight: { [weak self] newValue in self?.setRememberPiPHeight(newValue) },
            onSetPiPCloseConfirmationRequired: { [weak self] newValue in self?.setPiPCloseConfirmationRequired(newValue) },
            onSetHidePiPWhenDocked: { [weak self] newValue in self?.setHidePiPWhenDocked(newValue) },
            onSetPiPEngineRoute: { [weak self] route in self?.setPiPEngineRoute(route) },
            onSetExtremeSilentModeEnabled: { [weak self] newValue in self?.setExtremeSilentModeEnabled(newValue) },
            onSetContentExtremeModeEnabled: { [weak self] newValue in self?.setContentExtremeModeEnabled(newValue) }
        )
    }

    private func loadHomePreferences() {
        isLoadingHomePreferences = true
        defer { isLoadingHomePreferences = false }

        isDarkModeForced = AppAppearancePreference.isDarkModeForced
        isPiPStoppedNotificationEnabled = KeepAliveNotificationTester.isPiPStoppedNotificationEnabled
        KeepAliveNotificationTester.isBackgroundProbeEnabled = false
        KeepAliveNotificationTester.cancelBackgroundProbeNotifications(reason: "后台中断通知已停用")
        isBackgroundInterruptionNotificationEnabled = false
        keepAliveNotificationFrequency = KeepAliveNotificationTester.probeFrequency
        keepsPiPStatusInfoPersistent = UserDefaults.standard.object(forKey: userDefaultsPiPStatusInfoPersistentKey) == nil
            ? true
            : UserDefaults.standard.bool(forKey: userDefaultsPiPStatusInfoPersistentKey)
        isPiPStatusInfoVisible = keepsPiPStatusInfoPersistent
        if let storedRoute = UserDefaults.standard.string(forKey: userDefaultsPiPEngineRouteKey) {
            switch storedRoute {
            case PiPEngineRoute.videoCall.rawValue:
                pipEngineRoute = .videoCall
            case PiPEngineRoute.playerLayerGenerated.rawValue, "playerLayer":
                pipEngineRoute = .playerLayerGenerated
            case PiPEngineRoute.referenceIPA.rawValue, PiPEngineRoute.referenceIPAPure.rawValue:
                pipEngineRoute = .playerLayerGenerated
            default:
                pipEngineRoute = .videoCall
            }
        } else {
            let legacyPlayerLayerEnabled = UserDefaults.standard.object(forKey: userDefaultsPlayerLayerRouteEnabledKey) == nil
                ? false
                : UserDefaults.standard.bool(forKey: userDefaultsPlayerLayerRouteEnabledKey)
            pipEngineRoute = legacyPlayerLayerEnabled ? .playerLayerGenerated : .videoCall
        }
        UserDefaults.standard.set(false, forKey: userDefaultsExtremeSilentModeEnabledKey)
        UserDefaults.standard.set(false, forKey: userDefaultsContentExtremeModeEnabledKey)
        isExtremeSilentModeEnabled = false
        isContentExtremeModeEnabled = false

        remembersPiPHeight = UserDefaults.standard.object(forKey: userDefaultsRememberPiPHeightKey) == nil
            ? true
            : UserDefaults.standard.bool(forKey: userDefaultsRememberPiPHeightKey)
        requiresPiPCloseConfirmation = UserDefaults.standard.bool(forKey: userDefaultsPiPCloseConfirmationKey)
        UserDefaults.standard.set(false, forKey: userDefaultsHidePiPWhenDockedKey)
        hidesPiPWhenDocked = false
        let hasRememberedPiPHeight = UserDefaults.standard.object(forKey: userDefaultsPiPHeightKey) != nil
        if remembersPiPHeight, hasRememberedPiPHeight {
            pipHeight = clampedHeight(CGFloat(UserDefaults.standard.double(forKey: userDefaultsPiPHeightKey)))
            isCompactPiPStyle = abs(clampedPiPHeight - compactPiPHeight) < 0.5
        } else if pipEngineRoute.usesPlayerLayer {
            pipHeight = playerLayerDefaultPiPHeight
            isCompactPiPStyle = false
        }
        if pipEngineRoute.usesPlayerLayer, abs(clampedPiPHeight - compactPiPHeight) < 0.5 {
            pipHeight = playerLayerDefaultPiPHeight
            isCompactPiPStyle = false
            if remembersPiPHeight {
                saveCurrentPiPHeightPreference()
            }
        }
    }

    private func loadPiPRuntimeState() {
        let defaults = UserDefaults.standard
        pipRuntimeStoppedAtText = normalizedStoredPiPRuntimeStoppedAtText()
        let lastDuration = defaults.double(forKey: userDefaultsPiPRuntimeDurationKey)
        if defaults.bool(forKey: userDefaultsPiPRuntimeWasActiveKey) {
            let timestamp = defaults.double(forKey: userDefaultsPiPRuntimeStartedAtKey)
            if timestamp > 0 {
                let detectedStopDate = Date()
                let start = Date(timeIntervalSince1970: timestamp)
                let lastConfirmedDate = runtimeLastConfirmedDate(start: start, detectedAt: detectedStopDate)
                pipRuntimeDuration = lastConfirmedDate.timeIntervalSince(start)
                SessionArchive.shared.finish(start: start, end: lastConfirmedDate, interrupted: true, estimated: true)
                pipRuntimeStoppedAtText = formattedStopTime(lastConfirmedDate)
                defaults.set(pipRuntimeStoppedAtText, forKey: userDefaultsPiPRuntimeStoppedAtTextKey)
                defaults.set(lastConfirmedDate.timeIntervalSince1970, forKey: userDefaultsPiPRuntimeLastConfirmedAtKey)
                defaults.set(pipRuntimeDuration, forKey: userDefaultsPiPRuntimeDurationKey)
                defaults.set(false, forKey: userDefaultsPiPRuntimeWasActiveKey)
                defaults.removeObject(forKey: userDefaultsPiPRuntimeExpectedStopAtKey)
                AppDebugLogger.log(
                    "PiP runtime recovered after abnormal interruption, lastConfirmed=\(formattedStopTime(lastConfirmedDate)), estimatedStop=\(pipRuntimeStoppedAtText), detectedAt=\(formattedStopTime(detectedStopDate)), duration=\(formattedRuntime(pipRuntimeDuration))"
                )
                return
            }
        }
        pipRuntimeDuration = lastDuration
    }

    private func runtimeLastConfirmedDate(start: Date, detectedAt: Date) -> Date {
        let timestamp = UserDefaults.standard.double(forKey: userDefaultsPiPRuntimeLastConfirmedAtKey)
        return SessionArchive.interruptedEnd(start: start, detectedAt: detectedAt,
                                             checkpoint: Date(timeIntervalSince1970: timestamp),
                                             heartbeat: KeepAliveLogger.lastHeartbeatDate)
    }

    private func syncPiPRuntimeDisplayState() {
        if let pipRuntimeStartedAt {
            pipRuntimeDuration = max(0, Date().timeIntervalSince(pipRuntimeStartedAt))
        } else {
            pipRuntimeStoppedAtText = normalizedStoredPiPRuntimeStoppedAtText()
        }
    }

    private func normalizedStoredPiPRuntimeStoppedAtText() -> String {
        let storedText = UserDefaults.standard.string(forKey: userDefaultsPiPRuntimeStoppedAtTextKey) ?? "暂无"
        guard !storedText.isEmpty, storedText != "暂无", storedText != "None" else {
            return L10n.text("暂无", "None")
        }
        return storedText
    }

    private func setRememberPiPHeight(_ isEnabled: Bool) {
        DiagnosticsRuntimeState.recordUserAction(isEnabled ? "开启记忆悬浮窗高度" : "关闭记忆悬浮窗高度")
        remembersPiPHeight = isEnabled
    }

    private func setPiPCloseConfirmationRequired(_ isEnabled: Bool) {
        DiagnosticsRuntimeState.recordUserAction(isEnabled ? "开启防误触关闭确认" : "关闭防误触关闭确认")
        AppDebugLogger.log("防误触关闭确认已\(isEnabled ? "开启" : "关闭")")
        requiresPiPCloseConfirmation = isEnabled
    }

    private func setHidePiPWhenDocked(_ isEnabled: Bool) {
        DiagnosticsRuntimeState.recordUserAction(isEnabled ? "开启检测吸附后隐藏" : "关闭检测吸附后隐藏")
        // Disabled for now: dock detection is not stable enough for automatic height changes.
        hidesPiPWhenDocked = false
        UserDefaults.standard.set(false, forKey: userDefaultsHidePiPWhenDockedKey)
    }

    private func setDarkModeForced(_ isEnabled: Bool) {
        DiagnosticsRuntimeState.recordUserAction(isEnabled ? "开启深色模式" : "关闭深色模式")
        shouldAnimateNextAppearancePreferenceChange = true
        isDarkModeForced = isEnabled
        shouldAnimateNextAppearancePreferenceChange = false
    }

    private func toggleAppearanceMode() {
        let shouldForceDark = !AppAppearancePreference.isDarkModeForced
        DiagnosticsRuntimeState.recordUserAction(shouldForceDark ? "切换深色模式" : "恢复跟随系统")

        if #unavailable(iOS 26.0) {
            UIView.performWithoutAnimation {
                isDarkModeForced = shouldForceDark
                view.layoutIfNeeded()
            }
            DispatchQueue.main.async { [weak self] in
                self?.rebuildHomeHostingControllerForLegacyAppearance()
            }
            return
        }

        shouldAnimateNextAppearancePreferenceChange = true
        isDarkModeForced = shouldForceDark
        shouldAnimateNextAppearancePreferenceChange = false
        updateHomeView()
    }

    private func startSystemAppearanceFollowTimerIfNeeded() {
        stopSystemAppearanceFollowTimer()
    }

    private func stopSystemAppearanceFollowTimer() {
        systemAppearanceFollowTimer?.invalidate()
        systemAppearanceFollowTimer = nil
    }

    private func setPiPStoppedNotificationEnabled(_ isEnabled: Bool) {
        DiagnosticsRuntimeState.recordUserAction(isEnabled ? "开启悬浮窗被挤通知" : "关闭悬浮窗被挤通知")
        if isEnabled {
            KeepAliveNotificationTester.prepareForPiPStoppedToggle(from: self) { [weak self] granted in
                guard let self else { return }
                self.isPiPStoppedNotificationEnabled = granted
            }
        } else {
            isPiPStoppedNotificationEnabled = false
            KeepAliveNotificationTester.cancelPiPStoppedNotifications(reason: "首页关闭悬浮窗被挤通知")
        }
    }

    private func enableDefaultPiPStoppedNotificationIfNeeded() {
        guard presentedViewController == nil else { return }
        KeepAliveNotificationTester.enablePiPStoppedNotificationByDefaultIfNeeded(from: nil) { [weak self] granted in
            guard let self else { return }
            self.isPiPStoppedNotificationEnabled = granted
        }
    }

    private func enableDefaultPiPStoppedNotificationAfterLaunchCelebrationIfNeeded() {
        guard GlobalRefresh2LaunchCelebration.shouldDeferFirstRunAuthorization else {
            enableDefaultPiPStoppedNotificationIfNeeded()
            return
        }
        guard !isWaitingForLaunchCelebrationAuthorization else { return }
        isWaitingForLaunchCelebrationAuthorization = true
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(handleLaunchCelebrationFinished),
            name: GlobalRefresh2LaunchCelebration.didFinishNotification,
            object: nil
        )
    }

    @objc private func handleLaunchCelebrationFinished() {
        guard isWaitingForLaunchCelebrationAuthorization else { return }
        isWaitingForLaunchCelebrationAuthorization = false
        NotificationCenter.default.removeObserver(
            self,
            name: GlobalRefresh2LaunchCelebration.didFinishNotification,
            object: nil
        )
        enableDefaultPiPStoppedNotificationIfNeeded()
    }

    private func setBackgroundInterruptionNotificationEnabled(_ isEnabled: Bool) {
        DiagnosticsRuntimeState.recordUserAction(isEnabled ? "开启后台中断提醒beta" : "关闭后台中断提醒beta")
        isBackgroundInterruptionNotificationEnabled = false
        KeepAliveNotificationTester.isBackgroundProbeEnabled = false
        KeepAliveNotificationTester.cancelBackgroundProbeNotifications(reason: "后台中断通知已停用")
    }

    private func setKeepAliveNotificationFrequency(_ frequency: KeepAliveNotificationProbeFrequency) {
        DiagnosticsRuntimeState.recordUserAction("切换后台中断提醒频率：\(frequency.title)")
        keepAliveNotificationFrequency = frequency
    }

    private func setPiPStatusInfoPersistent(_ isEnabled: Bool) {
        DiagnosticsRuntimeState.recordUserAction(isEnabled ? "开启悬浮窗状态常驻" : "关闭悬浮窗状态常驻")
        keepsPiPStatusInfoPersistent = isEnabled
    }

    private func setPlayerLayerRouteEnabled(_ isEnabled: Bool) {
        setPiPEngineRoute(isEnabled ? .playerLayerGenerated : .videoCall)
    }

    private func setPiPEngineRoute(_ requestedRoute: PiPEngineRoute) {
        let route: PiPEngineRoute = requestedRoute.usesPlayerLayer ? .playerLayerGenerated : .videoCall
        guard route != pipEngineRoute else { return }
        if route.usesPlayerLayer, !pipEngineRoute.usesPlayerLayer {
            presentPlayerLayerRouteConfirmation {
                self.applyPiPEngineRoute(route)
            }
            return
        }
        applyPiPEngineRoute(route)
    }

    private func applyPiPEngineRoute(_ route: PiPEngineRoute) {
        if stopActivePiPForEngineRouteSwitchIfNeeded(route) {
            return
        }
        cancelBackingVideoJob()

        isLegacyPlayerLayerFallbackActive = false
        cancelDelayedPiPHideCountdown(reason: "切换悬浮窗底层")
        if !route.usesPlayerLayer {
            isExtremeSilentModeEnabled = false
        }
        if remembersPiPHeight && !pipEngineRoute.usesPlayerLayer {
            UserDefaults.standard.set(Double(clampedPiPHeight), forKey: videoCallHeightKey)
        }
        let videoHeight = remembersPiPHeight ? UserDefaults.standard.object(forKey: videoCallHeightKey) as? NSNumber : nil
        pipHeight = route.usesPlayerLayer ? playerLayerDefaultPiPHeight : CGFloat(videoHeight?.doubleValue ?? Double(compactPiPHeight))
        isCompactPiPStyle = abs(pipHeight - compactPiPHeight) < 0.5
        UIView.performWithoutAnimation {
            videoCallContentController?.preferredContentSize = currentPiPSize
            updatePiPSourceGeometry()
            view.layoutIfNeeded()
            CATransaction.flush()
        }

        DiagnosticsRuntimeState.recordUserAction("切换悬浮窗底层：\(route.diagnosticsName)")
        if hasPreparedPiPInfrastructure {
            teardownPiPInfrastructure()
        }
        hasPrimedPlayerLayerPiPStart = false
        didRetryLegacyPiPStart = false
        isLegacyPlayerLayerFallbackActive = false
        playerLayerPiPStartAudioMode = .defaultStartupMode
        pipEngineRoute = route
        if remembersPiPHeight { saveCurrentPiPHeightPreference() }
        AppDebugLogger.log("PiP route changed: \(route.diagnosticsName)")
        updateDiagnosticsPiPState()
        updateHomeView()
        showMessage(L10n.text("悬浮窗底层启用方式已切换成功，请重新打开悬浮窗", "Floating window engine changed successfully. Please reopen the floating window."))
    }

    @discardableResult
    private func stopActivePiPForEngineRouteSwitchIfNeeded(_ route: PiPEngineRoute) -> Bool {
        guard pipController?.isPictureInPictureActive == true || isPiPTransitioning else { return false }
        pendingPiPEngineRouteAfterStop = route
        AppDebugLogger.log("PiP route change deferred until current PiP stops: \(route.diagnosticsName)")
        wantsPiPActive = false
        updatePiPAutomaticStartPolicy()
        cancelDelayedPiPHideCountdown(reason: "切换悬浮窗底层")
        pendingPiPStartWorkItem?.cancel()
        pipStartTimeoutWorkItem?.cancel()
        cancelShortcutPiPStartRetry()
        shouldHidePiPAfterShortcutStart = false

        if isPiPTransitioning {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) { [weak self] in
                guard let self, self.pendingPiPEngineRouteAfterStop == route else { return }
                if self.pipController?.isPictureInPictureActive == true {
                    self.stopPiPSmoothly()
                } else if !self.isPiPTransitioning {
                    self.pendingPiPEngineRouteAfterStop = nil
                    self.applyPiPEngineRoute(route)
                }
            }
        } else {
            stopPiPSmoothly()
        }
        return true
    }

    private var shouldUseVideoCallOffscreenCloseAnimation: Bool {
        !shouldUsePlayerLayerPiPCompatibility
    }

    private func presentPlayerLayerRouteConfirmation(onConfirm: @escaping () -> Void) {
        let message = PiPRouteDescriptions.playerLayerText
        let alert = UIAlertController(
            title: L10n.text("确认切换至备选方案", "Switch to the Alternative Route?"),
            message: message,
            preferredStyle: .alert
        )
        alert.addAction(UIAlertAction(title: L10n.cancel, style: .cancel))
        alert.addAction(UIAlertAction(title: L10n.text("确认切换", "Switch"), style: .default) { _ in
            onConfirm()
        })
        present(alert, animated: true)
    }

    private func setExtremeSilentModeEnabled(_ isEnabled: Bool) {
        guard isEnabled != isExtremeSilentModeEnabled else { return }
        DiagnosticsRuntimeState.recordUserAction(isEnabled ? "开启极限静默模式" : "关闭极限静默模式")
        if isEnabled && !isPlayerLayerRouteEnabled {
            setPlayerLayerRouteEnabled(true)
        }
        if isEnabled {
            isContentExtremeModeEnabled = false
        }
        isExtremeSilentModeEnabled = isEnabled
        let message = isEnabled
            ? L10n.text("已开启极限静默模式，并切换为备选方案。请重新打开悬浮窗测试。", "Extreme silent mode is on and the alternative route is active. Reopen PiP to test.")
            : L10n.text("已关闭极限静默模式", "Extreme silent mode is off.")
        showMessage(message)
    }

    private func setContentExtremeModeEnabled(_ isEnabled: Bool) {
        guard isEnabled != isContentExtremeModeEnabled else { return }
        DiagnosticsRuntimeState.recordUserAction(isEnabled ? "开启内容极限模式" : "关闭内容极限模式")
        if isEnabled {
            if isPlayerLayerRouteEnabled {
                setPlayerLayerRouteEnabled(false)
            }
            isExtremeSilentModeEnabled = false
        }
        isContentExtremeModeEnabled = isEnabled
        let message = isEnabled
            ? L10n.text("已开启内容极限模式，请重新打开悬浮窗测试", "Content extreme mode is on. Reopen PiP to test.")
            : L10n.text("已关闭内容极限模式", "Content extreme mode is off.")
        showMessage(message)
    }

    private func applyExtremeSilentModeIfNeeded(reason: String) {
        guard isExtremeSilentModeEnabled else { return }
        stopClockTimer()
        BackgroundTaskManager.shared.forceStopAndDeactivate()
        PowerUsageLogger.markKeepAliveStop()
        DebugDiagnosticsMonitor.setEnabled(false)
        AppDebugLogger.log("Extreme silent mode applied: \(reason)")
    }

    private func applyContentExtremeModeIfNeeded(reason: String) {
        guard isContentExtremeModeEnabled else { return }
        stopClockTimer()
        BackgroundTaskManager.shared.forceStopAndDeactivate()
        PowerUsageLogger.markKeepAliveStop()
        DebugDiagnosticsMonitor.setEnabled(false)
        AppDebugLogger.log("Content extreme mode applied: \(reason)")
        guard pipController?.isPictureInPictureActive == true || isPiPTransitioning else { return }
        configureRunningText()
    }

    private func toggleSettingsPanel() {
        DiagnosticsRuntimeState.recordUserAction(isSettingsExpanded ? "首页关闭二级菜单" : "首页打开二级菜单")
        isSettingsExpanded.toggle()
    }

    private func dismissSettingsPanel() {
        guard isSettingsExpanded else { return }
        DiagnosticsRuntimeState.recordUserAction("首页关闭二级菜单")
        isSettingsExpanded = false
    }

    func dismissTransientOverlays() {
        overlayResetToken += 1
        if isSettingsExpanded {
            isSettingsExpanded = false
        } else {
            updateHomeView()
        }
    }

    func stopForFullDataReset() {
        retireNativeController(reason: "full data reset")
        cancelBackingVideoJob()
        wantsPiPActive = false
        isPiPActiveForUI = false
        guard pipController?.isPictureInPictureActive == true || isPiPTransitioning else {
            if pipEngineRoute.usesPlayerLayer, hasPreparedPiPInfrastructure {
                teardownPiPInfrastructure()
            }
            return
        }
        AppDebugLogger.log("清空全部数据前停止悬浮窗")
        stopPiPSmoothly()
    }

    private func saveCurrentPiPHeightPreference() {
        guard heightBeforeQuickHide == nil else { return }
        UserDefaults.standard.set(Double(clampedPiPHeight), forKey: userDefaultsPiPHeightKey)
        if !shouldUsePlayerLayerPiPCompatibility {
            UserDefaults.standard.set(Double(clampedPiPHeight), forKey: videoCallHeightKey)
        }
    }

    private func clampedHeight(_ height: CGFloat) -> CGFloat {
        let steppedHeight = shouldUsePlayerLayerPiPCompatibility
            ? currentMinimumPiPHeight + ((height - currentMinimumPiPHeight) / currentPiPHeightStep).rounded() * currentPiPHeightStep
            : (height / currentPiPHeightStep).rounded() * currentPiPHeightStep
        return min(max(steppedHeight, currentMinimumPiPHeight), maxPiPHeight)
    }

    private func promotePlayerLayerMinimumHeightForNormalStartIfNeeded(reason: String) {
        guard shouldUsePlayerLayerPiPCompatibility else { return }
        guard clampedPiPHeight <= currentMinimumPiPHeight + 0.01 else { return }

        pipHeight = playerLayerDefaultPiPHeight
        isCompactPiPStyle = false
        if remembersPiPHeight {
            saveCurrentPiPHeightPreference()
        }
        videoCallContentController?.preferredContentSize = currentPiPSize
        updatePiPSourceGeometry()
        reloadPlayerItemIfNeededForCurrentSize()
        configureRunningText()
        updateHomeView()
        AppDebugLogger.log("PlayerLayer normal start promoted minimum height to \(formattedHeight(playerLayerDefaultPiPHeight)): \(reason)")
    }

    private var legacyRetryHeight: CGFloat?
    private var widgetRetry: DispatchWorkItem?
    private var widgetSourceScene: String?
    private var widgetRecovery = WidgetRecovery()
    private let lockedWindowPulse = LockedWindowPulse()
    private var nextWidgetFrameCheck = 0.0

    private var widgetActive: Bool {
        !widgetRecovery.closed && !visibilityProtectedDataUnavailable && pipRuntimeStartedAt != nil && !isStoppingPiP && pipController?.isPictureInPictureActive == true
            && pipController?.isPictureInPictureSuspended == false && !isPiPSuspendedAtSide && UIApplication.shared.isProtectedDataAvailable
    }

    private func publishCurrentWidget(transition: Bool = true, recoveryReason: String? = nil, heartbeat: Bool = false) {
        guard PiPWidgetPublisher.enabled, !widgetRecovery.closed, let start = pipRuntimeStartedAt,
              !visibilityProtectedDataUnavailable, UIApplication.shared.isProtectedDataAvailable,
              !isStoppingPiP, pipController?.isPictureInPictureActive == true else { return }
        let active = widgetActive
        let paused = isPiPSuspendedAtSide
        guard active || paused else { return }
        let now = Date()
        let recovery = widgetRecovery.published(at: now, active: active)
        // Report a confirmed pause on unlock, but leave recovery pending until PiP resumes.
        let reason = active ? (recoveryReason ?? recovery?.rawValue) : nil
        PiPWidgetPublisher.publish(start, suspended: paused, transition: transition || reason != nil, at: now,
                                   heartbeat: heartbeat && active)
        guard let reason else { return }
        AppDebugLogger.logRuntime("Widget recovery: \(reason)")
        scheduleWidgetRetry(start, reason: reason)
        #if SELF_ISLAND
        if #available(iOS 16.1, *) { SelfIsland.shared.recoverNetwork() }
        #endif
    }

    private func cancelWidgetRetry() {
        widgetRetry?.cancel()
        widgetRetry = nil
        widgetRecovery.pendingStartupHandoff = false
    }

    private func scheduleWidgetRetry(_ start: Date, reason: String) {
        cancelWidgetRetry()
        guard PiPWidgetPublisher.enabled, let controller = pipController else { return }
        widgetRecovery.pendingStartupHandoff = reason == "startup" && UIApplication.shared.applicationState != .background
        let retry = DispatchWorkItem { [weak self, weak controller] in
            guard let self else { return }
            self.widgetRetry = nil
            self.widgetRecovery.pendingStartupHandoff = false
            guard let controller, self.pipController === controller,
                  self.pipRuntimeStartedAt == start, self.widgetActive,
                  self.widgetRecovery.canRetry(at: Date()) else { return }
            self.publishCurrentWidget()
            AppDebugLogger.logRuntime("Widget retry: \(reason)")
        }
        widgetRetry = retry
        DispatchQueue.main.asyncAfter(deadline: .now() + 3, execute: retry)
    }

    private func checkWidgetRecovery(frameTime: TimeInterval? = nil) {
        guard PiPWidgetPublisher.enabled, pipRuntimeStartedAt != nil else { return }
        if visibilityProtectedDataUnavailable {
            guard !widgetRecovery.closed, !isStoppingPiP, lockedWindowPulse.shouldProbeUnlock(),
                  UIApplication.shared.isProtectedDataAvailable, pipController?.isPictureInPictureActive == true else { return }
            AppDebugLogger.logRuntime("Widget unlock recovered by PiP callback")
            handleProtectedDataDidBecomeAvailable()
            return
        }
        if let frameTime {
            guard widgetRecovery.pendingUnlock || frameTime >= nextWidgetFrameCheck
                    || nextWidgetFrameCheck - frameTime > 1 else { return }
            nextWidgetFrameCheck = frameTime + 1
        }
        guard widgetActive, let action = widgetRecovery.check(at: Date(), frame: frameTime != nil) else { return }
        if action == .heartbeat {
            publishCurrentWidget(transition: false, heartbeat: true)
        } else {
            publishCurrentWidget(recoveryReason: action.rawValue)
        }
    }

    func applyControlRequest(_ target: Bool) -> Bool {
        guard !isPiPTransitioning, !isStoppingPiP else { return false }
        let active = pipController?.isPictureInPictureActive == true
        AppDebugLogger.logRuntime("Control Center: target=\(target), active=\(active)")
        if active == target {
            if active { publishCurrentWidget() } else { PiPWidgetPublisher.publish(nil) }
        } else if target {
            startQuickHiddenPiP()
        } else {
            togglePiP()
        }
        return true
    }

    private func toggleFromControlLink() -> Bool {
        applyControlRequest(pipController?.isPictureInPictureActive != true)
    }

    // A quick hidden session must not replace the height used by the normal widget.
    private func startQuickHiddenPiP() {
        guard !isStoppingPiP, !isPiPTransitioning || wantsPiPActive else { return }
        if heightBeforeQuickHide == nil, !shouldUsePlayerLayerPiPCompatibility {
            heightBeforeQuickHide = clampedPiPHeight
        }
        startPiPFromShortcut(shouldHideAfterStart: true)
        if !isPiPTransitioning && !wantsPiPActive && pipController?.isPictureInPictureActive != true {
            restoreQuickHideHeight()
        }
    }

    private func restoreQuickHideHeight() {
        guard let height = heightBeforeQuickHide else { return }
        heightBeforeQuickHide = nil
        if height != clampedPiPHeight {
            commitPiPHeight(height, remember: false)
        }
    }

    private func beginPiPRuntimeSession() {
        guard pipRuntimeStartedAt == nil else { return }
        if let height = legacyRetryHeight, !shouldUsePlayerLayerPiPCompatibility {
            legacyRetryHeight = nil
            commitPiPHeight(height)
        }
        SessionArchive.shared.begin(route: shouldUsePlayerLayerPiPCompatibility ? "PlayerLayer" : "VideoCall")
        AppDebugLogger.logCritical("Session started: route=\(pipEngineRoute.rawValue), height=\(clampedPiPHeight), clock=\(isClockModeEnabled || playerClockVisible), detection=\(detectionOnly), \(PiPRefreshRequestTrial.summary)")
        let start = Date()
        pipRuntimeStartedAt = start
        #if SELF_ISLAND
        if #available(iOS 16.1, *) { SelfIsland.shared.overlayChanged(start) }
        #endif
        // Both didStart and the confirmed-active watchdog reach this session once.
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
        widgetRecovery = WidgetRecovery()
        widgetSourceScene = viewIfLoaded?.window?.windowScene?.session.persistentIdentifier
        nextWidgetFrameCheck = 0
        publishCurrentWidget()
        scheduleWidgetRetry(start, reason: "startup")
        pipRuntimeDuration = 0
        pipRuntimeStoppedAtText = normalizedStoredPiPRuntimeStoppedAtText()
        let defaults = UserDefaults.standard
        defaults.set(start.timeIntervalSince1970, forKey: userDefaultsPiPRuntimeStartedAtKey)
        defaults.set(start.timeIntervalSince1970, forKey: userDefaultsPiPRuntimeLastConfirmedAtKey)
        defaults.set(
            start.addingTimeInterval(pipRuntimeHeartbeatTimeout).timeIntervalSince1970,
            forKey: userDefaultsPiPRuntimeExpectedStopAtKey
        )
        defaults.set(0, forKey: userDefaultsPiPRuntimeDurationKey)
        defaults.set(true, forKey: userDefaultsPiPRuntimeWasActiveKey)
        startPiPRuntimeTimerIfNeeded()
        updateDiagnosticsPiPState()
        updateHomeView()
    }

    private func finishPiPRuntimeSession(stoppedAt: Date = Date(), detectedAt: Date? = nil, interrupted: Bool = false) {
        cancelClockCorrection()
        clockReference = nil
        stopPiPRuntimeTimer()
        clockOverlayView?.resetReadings()
        if let pipRuntimeStartedAt {
            pipRuntimeDuration = max(0, stoppedAt.timeIntervalSince(pipRuntimeStartedAt))
            SessionArchive.shared.finish(start: pipRuntimeStartedAt, end: stoppedAt,
                                         interrupted: interrupted || detectedAt != nil, estimated: detectedAt != nil)
            AppDebugLogger.logCritical("Session ended: duration=\(Int(pipRuntimeDuration)), unexpected=\(interrupted), estimated=\(detectedAt != nil)")
        }
        let wasPublished = widgetRecovery.closed && pipRuntimeStartedAt != nil
        finishWidgetsOnExit()
        if wasPublished { PiPWidgetPublisher.reloadStatus() }
        widgetSourceScene = nil
        pipRuntimeStartedAt = nil
        #if SELF_ISLAND
        resetIslandHandoff()
        #endif
        if pendingShortcutPiPStartRetry == nil { restoreQuickHideHeight() }
        #if SELF_ISLAND
        if #available(iOS 16.1, *) { SelfIsland.shared.overlayChanged(nil) }
        #endif
        pipRuntimeStoppedAtText = formattedStopTime(stoppedAt)
        let defaults = UserDefaults.standard
        defaults.set(false, forKey: userDefaultsPiPRuntimeWasActiveKey)
        defaults.set(pipRuntimeDuration, forKey: userDefaultsPiPRuntimeDurationKey)
        defaults.set(pipRuntimeStoppedAtText, forKey: userDefaultsPiPRuntimeStoppedAtTextKey)
        defaults.set(stoppedAt.timeIntervalSince1970, forKey: userDefaultsPiPRuntimeLastConfirmedAtKey)
        defaults.removeObject(forKey: userDefaultsPiPRuntimeExpectedStopAtKey)
        LightweightRuntimeDiagnostics.recordPiPCheckpoint(
            reason: detectedAt == nil ? "PiP停止" : "再次打开时发现PiP失效",
            isActive: false,
            engineRoute: pipEngineRoute.rawValue,
            keepAlivePolicy: currentKeepAlivePolicy.rawValue,
            height: clampedPiPHeight,
            audioPlaying: shouldUsePiPOnlyKeepAlive ? false : BackgroundTaskManager.shared.isPlaying,
            force: true
        )
        updateDiagnosticsPiPState()
        AppDebugLogger.log("PiP runtime stopped at \(pipRuntimeStoppedAtText)")
        updateHomeView()
    }

    private func syncPiPRuntimeTimerState() {
        if pipRuntimeStartedAt != nil {
            startPiPRuntimeTimerIfNeeded()
        } else {
            stopPiPRuntimeTimer()
        }
    }

    private func startPiPRuntimeTimerIfNeeded() {
        guard pipRuntimeTimer == nil else { return }
        let interval: TimeInterval = 1
        let timer = Timer(timeInterval: interval, repeats: true) { [weak self] _ in
            self?.tickPiPRuntimeTimer()
        }
        timer.tolerance = interval * 0.05
        RunLoop.main.add(timer, forMode: .common)
        pipRuntimeTimer = timer
    }

    private func stopPiPRuntimeTimer() {
        pipRuntimeTimer?.invalidate()
        pipRuntimeTimer = nil
    }

    private func tickPiPRuntimeTimer() {
        guard let pipRuntimeStartedAt else {
            stopPiPRuntimeTimer()
            return
        }
        pipRuntimeDuration = max(0, Date().timeIntervalSince(pipRuntimeStartedAt))
        recordPiPRuntimeHealthCheckpoint()
        if detectionOnly, canObserveDetection, CACurrentMediaTime() - lastDetectionTick >= 1.5 {
            clockOverlayView?.render(at: Date())
        }
        guard UIApplication.shared.applicationState == .active,
              isViewLoaded, view.window != nil,
              tabBarController?.selectedViewController === self else { return }
        updateHomeView()
    }

    private func updateDiagnosticsPiPState() {
        let state = [
            "active=\(pipController?.isPictureInPictureActive ?? false)",
            "suspended=\(isPiPSuspendedAtSide)",
            "own=\(isOwnPiPConfirmedActive)",
            "ui=\(isPiPActiveForUI)",
            "wants=\(wantsPiPActive)",
            "transition=\(isPiPTransitioning)",
            "height=\(formattedHeight(clampedPiPHeight))",
            "width=\(Int(currentPiPWidth))pt",
            "clock=\(isClockModeEnabled || playerClockVisible)",
            "silent=\(isExtremeSilentModeEnabled)",
            "hideDocked=\(hidesPiPWhenDocked)",
            "render=\(playerClock != nil ? (playerClockVisible ? "playerClock" : "playerPaused") : (shouldRenderClockMode ? "clock" : "text"))",
            "route=\(pipEngineRoute.diagnosticsName)",
            "mode=\(currentKeepAlivePolicy.diagnosticsName)",
            "lockAudioBoost=\(isLockScreenAudioBoostActive)"
        ].joined(separator: ",")
        DiagnosticsRuntimeState.updatePiPState(state)
        DiagnosticsRuntimeState.updatePiPSurfaceState(pipSurfaceDiagnosticsText)
        updateDisplaySleepDiagnostics()
    }

    private func logPiPCompetitionProbe(_ event: String, controller: AVPictureInPictureController? = nil) {
        let observedController = controller ?? pipController
        maintainPiPControlsHidden(reason: event, controller: observedController)
        let appState: String
        switch UIApplication.shared.applicationState {
        case .active: appState = "active"
        case .inactive: appState = "inactive"
        case .background: appState = "background"
        @unknown default: appState = "unknown"
        }
        AppDebugLogger.logRuntime(
            "PiP competition probe [\(event)]: active=\(observedController?.isPictureInPictureActive ?? false), " +
            "suspended=\(observedController?.isPictureInPictureSuspended ?? false), " +
            "possible=\(observedController?.isPictureInPicturePossible ?? false), " +
            "app=\(appState), locked=\(!UIApplication.shared.isProtectedDataAvailable), " +
            "route=\(pipEngineRoute.diagnosticsName), height=\(formattedHeight(clampedPiPHeight)), " +
            "\(pipCoexistenceExperiment.diagnosticDescription), " +
            "wants=\(wantsPiPActive), transitioning=\(isPiPTransitioning), own=\(isOwnPiPConfirmedActive). " +
            "Suspension cause is unknown without external-app evidence."
        )
    }

    private var pipSurfaceDiagnosticsText: String {
        let contentView = videoCallContentController?.view
        let parts = [
            "size=\(formatSize(currentPiPSize))",
            "path=\(pipContentSourceDiagnosticsText)",
            "source=\(viewDiagnosticsText(pipSourceView))",
            "content=\(viewDiagnosticsText(contentView))",
            "custom=\(viewDiagnosticsText(customView))",
            "text=\(viewDiagnosticsText(textView))",
            "clock=\(viewDiagnosticsText(clockOverlayView))",
            "hiddenProbe=\(isHiddenReferenceSession ? PiPHiddenReferenceOptions.summary + ";" + (hiddenReferenceRenderView?.diagnosticSummary ?? "none") : "disabled")",
            "visibilityTrial=\(PiPVisibilityRefreshPolicy.isEnabled),group=B,pauseContent=\(shouldPauseContentRefreshForVisibilityTrial),privateStashOrLock=\(observedStashedOrUnderLock.map(String.init) ?? "unknown"),protectedDataUnavailable=\(visibilityProtectedDataUnavailable),nativeContentLink=\(nativeContentDisplayLink != nil)",
            "playerLayer=\(layerDiagnosticsText(playerLayer))"
        ]
        return "surface{\(parts.joined(separator: ";"))}"
    }

    private var pipContentSourceDiagnosticsText: String {
        if shouldUsePlayerLayerPiPCompatibility {
            return "playerLayer"
        }
        return "videoCall"
    }

    private func logPiPSurfaceDiagnostics(_ reason: String) {
        AppDebugLogger.log("PiP surface diagnostics (\(reason)): \(pipSurfaceDiagnosticsText)")
    }

    private func updateDisplaySleepDiagnostics(reason: String? = nil, shouldLog: Bool = false) {
        let text = displaySleepDiagnosticsText
        DiagnosticsRuntimeState.updateDisplaySleepState(text)
        guard shouldLog else { return }
        let reasonText = reason.map { "（\($0)）" } ?? ""
        AppDebugLogger.log("熄屏检测\(reasonText)：\(text)")
    }

    private var displaySleepDiagnosticsText: String {
        let player = playerLayer?.player
        let item = player?.currentItem
        let playerState = [
            "idleDisabled=\(UIApplication.shared.isIdleTimerDisabled)",
            "mode=\(currentKeepAlivePolicy.diagnosticsName)",
            "lockAudioBoost=\(isLockScreenAudioBoostActive)",
            "keepAlive=\(shouldKeepPiPPlaybackAlive)",
            "requiresPlayerLayer=\(requiresPlayerLayerForPiP)",
            "backingPlayer=\(shouldPrepareBackingPlayerForPlayback)",
            "shouldPlayBacking=\(shouldPlayBackingPlayerForKeepAlive)",
            "pipActive=\(pipController?.isPictureInPictureActive ?? false)",
            "pipPossible=\(pipController?.isPictureInPicturePossible ?? false)",
            "wants=\(wantsPiPActive)",
            "transition=\(isPiPTransitioning)",
            "playerRate=\(String(format: "%.2f", player?.rate ?? 0))",
            "playerControl=\(timeControlStatusText(player?.timeControlStatus))",
            "playerSleepPrevent=\(player?.preventsDisplaySleepDuringVideoPlayback.description ?? "nil")",
            "item=\(playerItemStatusText(item?.status))"
        ]
        return playerState.joined(separator: ",")
    }

    private func timeControlStatusText(_ status: AVPlayer.TimeControlStatus?) -> String {
        guard let status else { return "nil" }
        switch status {
        case .paused:
            return "paused"
        case .waitingToPlayAtSpecifiedRate:
            return "waiting"
        case .playing:
            return "playing"
        @unknown default:
            return "unknown"
        }
    }

    private func playerItemStatusText(_ status: AVPlayerItem.Status?) -> String {
        guard let status else { return "nil" }
        switch status {
        case .unknown:
            return "unknown"
        case .readyToPlay:
            return "ready"
        case .failed:
            return "failed"
        @unknown default:
            return "unknown"
        }
    }

    private func viewDiagnosticsText(_ view: UIView?) -> String {
        guard let view else { return "nil" }
        let layerColor = view.layer.backgroundColor.flatMap { UIColor(cgColor: $0).debugRGBAString } ?? "nil"
        let borderColor = view.layer.borderColor.flatMap { UIColor(cgColor: $0).debugRGBAString } ?? "nil"
        return [
            "frame=\(formatRect(view.frame))",
            "bounds=\(formatRect(view.bounds))",
            "hidden=\(view.isHidden)",
            "alpha=\(formatNumber(view.alpha))",
            "opaque=\(view.isOpaque)",
            "bg=\(view.backgroundColor?.debugRGBAString ?? "nil")",
            "layerBg=\(layerColor)",
            "layerOpacity=\(formatNumber(CGFloat(view.layer.opacity)))",
            "layerOpaque=\(view.layer.isOpaque)",
            "corner=\(formatNumber(view.layer.cornerRadius))",
            "border=\(formatNumber(view.layer.borderWidth))",
            "borderColor=\(borderColor)"
        ].joined(separator: ",")
    }

    private func layerDiagnosticsText(_ layer: CALayer?) -> String {
        guard let layer else { return "nil" }
        let layerColor = layer.backgroundColor.flatMap { UIColor(cgColor: $0).debugRGBAString } ?? "nil"
        let borderColor = layer.borderColor.flatMap { UIColor(cgColor: $0).debugRGBAString } ?? "nil"
        return [
            "frame=\(formatRect(layer.frame))",
            "bounds=\(formatRect(layer.bounds))",
            "hidden=\(layer.isHidden)",
            "opacity=\(formatNumber(CGFloat(layer.opacity)))",
            "opaque=\(layer.isOpaque)",
            "bg=\(layerColor)",
            "corner=\(formatNumber(layer.cornerRadius))",
            "border=\(formatNumber(layer.borderWidth))",
            "borderColor=\(borderColor)"
        ].joined(separator: ",")
    }

    private func formatSize(_ size: CGSize) -> String {
        "\(formatNumber(size.width))x\(formatNumber(size.height))"
    }

    private func formatRect(_ rect: CGRect) -> String {
        "\(formatNumber(rect.origin.x)),\(formatNumber(rect.origin.y)),\(formatNumber(rect.width)),\(formatNumber(rect.height))"
    }

    private func formatNumber(_ value: CGFloat) -> String {
        String(format: "%.2f", value)
    }

    private func formattedRuntime(_ duration: TimeInterval) -> String {
        let totalSeconds = max(0, Int(duration.rounded(.down)))
        let hours = totalSeconds / 3600
        let minutes = (totalSeconds % 3600) / 60
        let seconds = totalSeconds % 60
        return String(format: "%02d:%02d:%02d", hours, minutes, seconds)
    }

    private func formattedStopTime(_ date: Date) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "zh_CN")
        formatter.timeZone = TimeZone(identifier: "Asia/Shanghai")
        formatter.dateFormat = "M/d HH:mm:ss"
        return formatter.string(from: date)
    }

    private var isHiddenReferenceRequested: Bool {
        PiPHiddenReferenceMode.supports(
            systemMajorVersion: ProcessInfo.processInfo.operatingSystemVersion.majorVersion,
            isPlayerLayer: shouldUsePlayerLayerPiPCompatibility,
            isPiPOnly: currentKeepAlivePolicy == .pipOnly
        )
    }

    private var needsHiddenReferenceInfrastructureRefresh: Bool {
        pipController?.isPictureInPictureActive != true && !isPiPTransitioning
            && (isHiddenReferenceRequested != isHiddenReferenceSession || needsFreshNativeController)
    }

    private func retireNativeController(reason: String) {
        guard #available(iOS 16.0, *), usesIOS15NativeContentRefresh, !isHiddenReferenceSession,
              let controller = pipController, !controller.isPictureInPictureActive,
              !controller.isPictureInPictureSuspended, controller !== retiredNativeController else { return }
        retiredNativeController = controller
        nativeRetirementReason = reason
        AppDebugLogger.logRuntime("PiP controller retired: generation=\(pipControllerGeneration), reason=\(reason)")
    }

    private var needsFreshNativeController: Bool {
        guard #available(iOS 16.0, *), usesIOS15NativeContentRefresh, !isHiddenReferenceSession,
              let controller = pipController, controller === retiredNativeController else { return false }
        return !controller.isPictureInPictureActive && !controller.isPictureInPictureSuspended
            && !isPiPTransitioning && !isStoppingPiP
    }

    private func preparePiPInfrastructureIfNeeded() -> Bool {
        let referenceRequested = isHiddenReferenceRequested
        if hasPreparedPiPInfrastructure, referenceRequested != isHiddenReferenceSession,
           pipController?.isPictureInPictureActive != true, !isPiPTransitioning {
            teardownPiPInfrastructure()
        }
        if hasPreparedPiPInfrastructure, needsFreshNativeController {
            // Replace only the retired controller; preserve the source, content and audio observers.
            let reason = nativeRetirementReason ?? "unknown"
            visibilityObserver.reset()
            pipCoexistenceExperiment.restore()
            detachPiPController()
            setupPip()
            guard pipController != nil else {
                AppDebugLogger.logCritical("PiP controller replacement failed: \(reason)")
                teardownPiPInfrastructure()
                return false
            }
            AppDebugLogger.logCritical("Fresh native PiP controller: generation=\(pipControllerGeneration), reason=\(reason)")
        }
        guard !hasPreparedPiPInfrastructure else {
            return pipController != nil
        }

        guard AVPictureInPictureController.isPictureInPictureSupported() else {
            print("不支持画中画")
            AppDebugLogger.log("PiP unsupported")
            return false
        }

        AppDebugLogger.log("Prepare PiP infrastructure begin")
        isHiddenReferenceSession = referenceRequested
        if referenceRequested {
            hiddenReferenceSessionID = UUID()
            AppDebugLogger.logCritical("Default VideoCall beta prepared: iOS15-27/pipOnly; actualSystem=\(ProcessInfo.processInfo.operatingSystemVersionString); original centered source alpha=1; adjustable content=\(currentPiPSize); black host; no backing player; \(PiPHiddenReferenceOptions.summary); post-start delay=\(PiPCoexistenceExperiment.postStartTransitionDelay)s. iOS15-26 compatibility is experimental; other systems and policies retain the compatibility routes; runtime signatures and remote behavior require device validation.")
        }
        setupPiPSourceView()
        setupCustomView()
        if shouldUsePlayerLayerPiPCompatibility {
            preparePlayerLayerVideoOnlyAudioState(reason: "准备PlayerLayer参考素材PiP")
        } else if !shouldUsePiPOnlyKeepAlive {
            configurePiPAudioSession()
        } else {
            releaseMediaAudioSessionForPiPOnly(reason: "准备低功耗PiP")
        }
        if shouldPrepareBackingPlayerForPlayback {
            setupPlayer()
            guard playerLayer != nil else {
                AppDebugLogger.log("Prepare PiP failed: playerLayer nil")
                teardownPiPInfrastructure()
                return false
            }
        }
        setupPip()
        guard pipController != nil else {
            AppDebugLogger.log("Prepare PiP failed: pipController nil")
            teardownPiPInfrastructure()
            return false
        }
        NotificationCenter.default.addObserver(self, selector: #selector(handleAudioInterruption), name: AVAudioSession.interruptionNotification, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(handleAudioRouteChange), name: AVAudioSession.routeChangeNotification, object: nil)
        hasPreparedPiPInfrastructure = true
        AppDebugLogger.log("Prepare PiP infrastructure success")
        return true
    }

    private func detachPiPController() {
        pipController?.delegate = nil
        pipController?.removeObserver(self, forKeyPath: "isPictureInPictureSuspended")
        retiredNativeController = nil
        nativeRetirementReason = nil
        pipController = nil
        videoCallContentController = nil
    }

    private func teardownPiPInfrastructure() {
        pipControlsTraceSessionID = nil
        playerClock = nil
        playerClockVisible = false
        playerClockSource = nil
        cancelBackingVideoJob()
        preparedBackingVideo = nil
        playingVideoLease = nil
        visibilityObserver.reset()
        observedStashedOrUnderLock = nil
        endHiddenReferenceDriverSuppression()
        pipCoexistenceExperiment.restore()
        stopClockTimer()
        resetLockScreenAudioBoost(reason: "拆除悬浮窗底层")
        stopPlayerLayerActivityDisplayLink(reason: "拆除悬浮窗底层")
        cancelDelayedPiPHideCountdown(reason: "拆除悬浮窗底层")
        pendingPlayerLayerAudioReleaseWorkItem?.cancel()
        pendingPlayerLayerAudioReleaseWorkItem = nil
        if let playerEndObserver {
            NotificationCenter.default.removeObserver(playerEndObserver)
            self.playerEndObserver = nil
        }
        if let playerStallObserver {
            NotificationCenter.default.removeObserver(playerStallObserver)
            self.playerStallObserver = nil
        }
        playerPauseObserver?.invalidate()
        playerPauseObserver = nil
        playerLayerTimeControlObserver?.invalidate()
        playerLayerTimeControlObserver = nil
        NotificationCenter.default.removeObserver(self, name: AVAudioSession.interruptionNotification, object: nil)
        NotificationCenter.default.removeObserver(self, name: AVAudioSession.routeChangeNotification, object: nil)
        playerLayer?.removeFromSuperlayer()
        playerLayer = nil
        detachPiPController()
        hiddenReferenceRenderView?.stop()
        if let probe = hiddenReferenceRenderView, clockOverlayView === probe.clockOverlay {
            clockOverlayView = nil
        }
        hiddenReferenceRenderView?.removeFromSuperview()
        hiddenReferenceRenderView = nil
        customView?.removeFromSuperview()
        customView = nil
        textView = nil
        pipSourceView?.removeFromSuperview()
        pipSourceView = nil
        pipSourceWidthConstraint = nil
        pipSourceHeightConstraint = nil
        legacyCustomViewWidthConstraint = nil
        legacyCustomViewHeightConstraint = nil
        hasPreparedPiPInfrastructure = false
        isHiddenReferenceSession = false
        hiddenReferenceSessionID = nil
    }

    private func endHiddenReferenceDriverSuppression() {
        stopNativeContentRefresh()
        hiddenReferenceRenderView?.stop()
        if let token = hiddenReferenceSessionID { PiPHiddenReferenceMode.end(owner: token) }
    }

    private func configureHiddenReferenceRenderProbe(reason: String) {
        guard isHiddenReferenceSession, let host = videoCallContentController?.view else { return }
        let needsProbe = PiPHiddenReferenceOptions.animatesContent || PiPHiddenReferenceOptions.preservesMinimumSurface
        if needsProbe {
            if hiddenReferenceRenderView == nil {
                let probe = PiPHiddenReferenceRenderView(frame: host.bounds)
                probe.autoresizingMask = [.flexibleWidth, .flexibleHeight]
                clockOverlayView = probe.clockOverlay
                probe.onClockFrame = { [weak self] link in
                    guard let self, self.isHiddenReferenceSession, self.shouldRenderClockMode else { return }
                    self.checkWidgetRecovery(frameTime: link.timestamp)
                    self.renderInlineClock(fallback: link)
                }
                probe.onClockVisibilityChange = { [weak self] visible in
                    guard let self, self.isHiddenReferenceSession else { return }
                    self.lastClockRenderTick = -1
                    if visible {
                        self.renderInlineClock()
                    }
                }
                let tapGesture = UITapGestureRecognizer(target: self, action: #selector(handlePiPContentTap(_:)))
                tapGesture.cancelsTouchesInView = false
                probe.addGestureRecognizer(tapGesture)
                pipContentTapGesture = tapGesture
                host.addSubview(probe)
                hiddenReferenceRenderView = probe
            }
            hiddenReferenceRenderView?.setText(originalPiPText)
            hiddenReferenceRenderView?.setClockMode(shouldRenderClockMode, isHidden: isPiPVisuallyHidden, height: clampedPiPHeight)
            host.clipsToBounds = !PiPHiddenReferenceOptions.preservesMinimumSurface
            hiddenReferenceRenderView?.configure(isActive: !detectionOnly && pipController?.isPictureInPictureActive == true && !shouldPauseContentRefreshForVisibilityTrial)
        } else {
            hiddenReferenceRenderView?.stop()
            hiddenReferenceRenderView?.removeFromSuperview()
            hiddenReferenceRenderView = nil
            host.clipsToBounds = true
        }
        AppDebugLogger.logCritical("Hidden reference probe [\(reason)]: \(PiPHiddenReferenceOptions.summary); preferredContentSize=\(videoCallContentController?.preferredContentSize ?? .zero); actualHost=\(host.bounds.size); \(hiddenReferenceRenderView?.diagnosticSummary ?? "no render probe"); no AVPlayer introduced")
    }

    private func applyHiddenReferenceContentAppearance() {
        guard isHiddenReferenceSession else { return }
        let color: UIColor = shouldRenderClockMode ? .white : .black
        videoCallContentController?.view.backgroundColor = color
        videoCallContentController?.view.layer.backgroundColor = color.cgColor
        videoCallContentController?.view.isOpaque = true
        videoCallContentController?.view.layer.isOpaque = true
        videoCallContentController?.view.alpha = 1
    }

    private func setupPiPSourceView() {
        pipSourceView = UIView()
        pipSourceView.backgroundColor = .clear
        pipSourceView.isOpaque = false
        pipSourceView.isUserInteractionEnabled = false
        pipSourceView.layer.cornerRadius = 18
        pipSourceView.layer.cornerCurve = .continuous
        pipSourceView.clipsToBounds = true
        view.addSubview(pipSourceView)
        pipSourceView.snp.makeConstraints { make in
            make.center.equalToSuperview()
            pipSourceWidthConstraint = make.width.equalTo(currentPiPSize.width).constraint
            pipSourceHeightConstraint = make.height.equalTo(currentPiPSize.height).constraint
        }
    }

    private func setupPlayer() {
        guard let playerItem = makePlayerItem() else {
            print("未能生成画中画占位视频")
            AppDebugLogger.log("makePlayerItem failed")
            return
        }

        playerLayer = AVPlayerLayer()
        playerLayer.frame = centeredPreviewFrame()
        playerLayer.backgroundColor = UIColor.clear.cgColor
        playerLayer.isOpaque = false
        playerLayer.opacity = shouldUsePlayerLayerPiPCompatibility ? 1 : 0
        playerLayer.videoGravity = .resizeAspect
        playerLayer.needsDisplayOnBoundsChange = false

        let player = AVPlayer(playerItem: playerItem)
        configureBackingPlayerForPiP(player)
        player.actionAtItemEnd = .none
        player.isMuted = true
        player.volume = 0
        player.allowsExternalPlayback = shouldUsePlayerLayerPiPCompatibility
        playerLayer.player = player
        observeLooping(for: playerItem)
        observePlaybackHealth(for: player, item: playerItem)
        if shouldUsePlayerLayerPiPCompatibility {
            if FrameRatePreference.isHighRefreshEnabled {
                player.play()
                scheduleTransientPlayerLayerPiPAudioRelease(reason: "PlayerLayer按原作者方式创建后播放")
            } else {
                player.pause()
            }
        }

        view.layer.insertSublayer(playerLayer, at: 0)
    }

    private func configureBackingPlayerForPiP(_ player: AVPlayer) {
        player.preventsDisplaySleepDuringVideoPlayback = false
        if #available(iOS 14.0, *) {
            player.audiovisualBackgroundPlaybackPolicy = .continuesIfPossible
        }
    }

    private func setupPip() {
        if shouldUsePlayerLayerPiPCompatibility {
            guard let playerLayer else { return }
            pipController = AVPictureInPictureController(playerLayer: playerLayer)
        } else if #available(iOS 15.0, *) {
            let contentController = AVPictureInPictureVideoCallViewController()
            contentController.preferredContentSize = currentPiPSize
            contentController.view.backgroundColor = .clear
            contentController.view.isOpaque = false
            contentController.view.layer.backgroundColor = UIColor.clear.cgColor
            contentController.view.layer.isOpaque = false
            contentController.view.clipsToBounds = true
            videoCallContentController = contentController
            if isHiddenReferenceSession || clockRecovery == .reopening {
                contentController.view.frame = CGRect(origin: .zero, size: currentPiPSize)
            }
            if isHiddenReferenceSession {
                applyHiddenReferenceContentAppearance()
                configureHiddenReferenceRenderProbe(reason: "prepare")
            }
            attachCustomViewToPiPContent()

            let contentSource = AVPictureInPictureController.ContentSource(
                activeVideoCallSourceView: pipSourceView,
                contentViewController: contentController
            )
            if isHiddenReferenceSession {
                pipController = PiPHiddenReferenceControls.makeController(source: contentSource)
                AppDebugLogger.logCritical("Default VideoCall beta construction: scoped style-5 policy; first content type=4, post-start type=6 after \(PiPCoexistenceExperiment.postStartTransitionDelay)s; initial content=\(currentPiPSize). Source and content-only policy unchanged; shortened timing requires device validation")
                if let controller = pipController,
                   !pipCoexistenceExperiment.prepareHiddenReference(controller: controller) {
                    pipController = nil
                    AppDebugLogger.logCritical("Hidden reference startup canceled: early provider preparation failed; normal routes unchanged")
                }
                AppDebugLogger.logCritical("Hidden reference build refresh opt-in: CADisableMinimumFrameDurationOnPhone=\(Bundle.main.object(forInfoDictionaryKey: "CADisableMinimumFrameDurationOnPhone") ?? "absent"); \(PiPHiddenReferenceOptions.summary); source=original centered constraints, preferredContentSize=\(currentPiPSize), source alpha=\(pipSourceView.alpha)")
            } else {
                if usesIOS15NativeContentRefresh {
                    pipController = PiPHiddenReferenceControls.makeNativeController(
                        source: contentSource, systemMajorVersion: ProcessInfo.processInfo.operatingSystemVersion.majorVersion,
                        onRetainedControls: pipCoexistenceExperiment.trackRetainedControlsAdapter)
                } else {
                    pipController = AVPictureInPictureController(contentSource: contentSource)
                }
            }
            AppDebugLogger.log("PiP content source: videoCall")
        } else {
            guard let playerLayer else { return }
            pipController = AVPictureInPictureController(playerLayer: playerLayer)
            AppDebugLogger.log("PiP content source: legacy playerLayer")
        }
        guard pipController != nil else { return }
        pipControllerGeneration += 1
        AppDebugLogger.logRuntime("PiP controller created: generation=\(pipControllerGeneration), route=\(pipEngineRoute.rawValue)")
        pipController.delegate = pipDelegateProxy
        applyPiPControlsStyle()
        pipController.requiresLinearPlayback = true
        updatePiPAutomaticStartPolicy()
        // 监听侧边吸附状态变化，吸附时停掉所有活动，恢复时重启
        pipController.addObserver(self, forKeyPath: "isPictureInPictureSuspended", options: [.new], context: nil)
        logIOS15PiPStartupCheckpoint("native construction", controller: pipController)
    }

    private var shouldExperimentWithLegacyPiPControlsStyle2: Bool {
        false
    }

    private var preferredPiPControlsStyle: Int {
        if let pipControlsStyleOverride {
            return pipControlsStyleOverride
        }
        if #available(iOS 16.0, *) {
            return 2
        }
        return 1
    }

    private func applyPiPControlsStyle() {
        let style = preferredPiPControlsStyle
        guard PiPCoexistenceExperiment.setControlsStyleIfSupported(style, on: pipController) else {
            AppDebugLogger.log("PiP controls style unavailable; keeping native controls")
            return
        }
        AppDebugLogger.log("PiP controlsStyle applied: \(style), legacyExperiment=\(shouldExperimentWithLegacyPiPControlsStyle2)")
    }

    private func logPiPControlsTrace(_ event: String) {
        guard #available(iOS 16.0, *), Thread.isMainThread,
              let sessionID = pipControlsTraceSessionID, let controller = pipController else { return }
        let outerStyle = PiPCoexistenceExperiment.controlsStyle(of: controller)
        // Do not resolve the lazy system proxy just to log its state.
        let proxyStyle = visibilityObserver.proxy.flatMap { PiPCoexistenceExperiment.controlsStyle(of: $0) }
        let contentType = visibilityObserver.proxy.flatMap { PiPCoexistenceExperiment.contentType(of: $0) }
        AppDebugLogger.logRuntime(
            "PiP controls trace [\(event)]: session=\(sessionID.uuidString), generation=\(pipControllerGeneration), " +
            "outer=\(outerStyle.map(String.init) ?? "unknown"), cachedProxy=\(proxyStyle.map(String.init) ?? "unknown"), " +
            "cachedContentType=\(contentType.map(String.init) ?? "unknown"), " +
            "active=\(controller.isPictureInPictureActive), suspended=\(controller.isPictureInPictureSuspended), " +
            "stashOrLock=\(observedStashedOrUnderLock.map(String.init) ?? "unknown"), " +
            "protectedDataUnavailable=\(visibilityProtectedDataUnavailable), route=\(pipEngineRoute.diagnosticsName), " +
            "height=\(formattedHeight(clampedPiPHeight)); " +
            "local readback only; on-screen visibility unknown"
        )
    }

    private func samplePiPControls(_ reason: String, index: Int = 1) {
        #if DEBUG
        guard #available(iOS 16.0, *), index <= 40, let session = pipControlsTraceSessionID,
              let controller = pipController, usesIOS15NativeContentRefresh, !isStoppingPiP,
              !isStoppingMaintainedControls, controller.isPictureInPictureActive else { return }
        pipControlsSampleWorkItem?.cancel()
        let work = DispatchWorkItem { [weak self, weak controller] in
            guard let self, let controller, self.pipControlsTraceSessionID == session,
                  controller === self.pipController, controller.isPictureInPictureActive,
                  !self.isStoppingPiP, !self.isStoppingMaintainedControls else { return }
            self.pipControlsSampleWorkItem = nil
            self.logPiPControlsTrace("\(reason) sample \(index)")
            self.samplePiPControls(reason, index: index + 1)
        }
        pipControlsSampleWorkItem = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.25, execute: work)
        #endif
    }

    private func repairControlsAfterTransition(_ reason: String) {
        guard #available(iOS 16, *), usesIOS15NativeContentRefresh,
              let controller = pipController, controller.isPictureInPictureActive else { return }
        controlsRepair?.cancel()
        let repair = DispatchWorkItem { [weak self, weak controller] in
            guard let self, let controller, self.pipController === controller,
                  !controller.isPictureInPictureSuspended, !self.isStoppingPiP,
                  self.observedStashedOrUnderLock != true else { return }
            self.maintainPiPControlsHidden(reason: reason, controller: controller, resubmitAfterTransition: true)
        }
        controlsRepair = repair
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.35, execute: repair)
    }

    private func maintainPiPControlsHidden(reason: String, controller: AVPictureInPictureController? = nil, resubmitAfterTransition: Bool = false) {
        guard Thread.isMainThread, !isStoppingMaintainedControls,
              usesIOS15NativeContentRefresh,
              let controller = controller ?? pipController,
              controller === pipController, controller.isPictureInPictureActive,
              #available(iOS 16.0, *) else { return }
        let style = preferredPiPControlsStyle
        let before = PiPCoexistenceExperiment.controlsStyle(of: controller)
        // A matching local property does not prove controls stayed hidden after a remote state change.
        let needsRepair = resubmitAfterTransition || lastMaintainedControlsController !== controller || (before.map { $0 != style } ?? false)
        if needsRepair, !PiPCoexistenceExperiment.setControlsStyleIfSupported(style, on: controller) { return }
        let maintained = pipCoexistenceExperiment.maintainControlsHidden(
            controller: controller, systemMajorVersion: ProcessInfo.processInfo.operatingSystemVersion.majorVersion,
            resubmitAfterTransition: resubmitAfterTransition)
        if needsRepair || lastMaintainedControlsController !== controller {
            let after = PiPCoexistenceExperiment.controlsStyle(of: controller)
            AppDebugLogger.logCritical("PiP controls hiding maintained AFTER native start [\(reason)]: previous=\(before.map(String.init) ?? "unknown"), requested=\(style), after=\(after.map(String.init) ?? "unknown"), resubmittedAfterTransition=\(resubmitAfterTransition), proxyHiddenStyleConfirmedLocally=\(maintained); local state only, visible controls require device validation")
        }
        lastMaintainedControlsController = controller
    }

    private func resetPiPControlsStyleExperimentForNewStartIfNeeded(reason: String) {
        guard shouldExperimentWithLegacyPiPControlsStyle2 else { return }
        let hadFallbackState = didFallbackLegacyPiPControlsStyle || pipControlsStyleOverride != nil
        didFallbackLegacyPiPControlsStyle = false
        pipControlsStyleOverride = nil
        guard hadFallbackState,
              hasPreparedPiPInfrastructure,
              pipController?.isPictureInPictureActive != true,
              !isPiPTransitioning
        else {
            return
        }
        AppDebugLogger.log("Reset iOS15 PiP controlsStyle experiment for new start: \(reason)")
        teardownPiPInfrastructure()
    }

    private func setupCustomView() {
        guard !isHiddenReferenceSession else { return }
        customView = UIView()
        customView.backgroundColor = .white
        customView.isOpaque = true
        customView.isUserInteractionEnabled = true
        customView.clipsToBounds = true
        let tapGesture = UITapGestureRecognizer(target: self, action: #selector(handlePiPContentTap(_:)))
        tapGesture.cancelsTouchesInView = false
        customView.addGestureRecognizer(tapGesture)
        pipContentTapGesture = tapGesture

        textView = UITextView()
        textView.text = originalPiPText
        textView.backgroundColor = .black
        textView.textColor = .white
        textView.isUserInteractionEnabled = false
        customView.addSubview(textView)
        textView.snp.makeConstraints { make in
            make.edges.equalToSuperview()
        }

        clockOverlayView = ClockOverlayView()
        clockOverlayView.isHidden = true
        clockOverlayView.alpha = 0
        customView.addSubview(clockOverlayView)
        clockOverlayView.snp.makeConstraints { make in
            make.edges.equalToSuperview()
        }

        configureRunningText()
    }

    private func attachCustomViewToPiPContent() {
        guard !shouldUsePlayerLayerPiPCompatibility else { return }
        guard let hostView = videoCallContentController?.view, let customView else { return }
        if customView.superview !== hostView {
            customView.removeFromSuperview()
            hostView.addSubview(customView)
            customView.snp.remakeConstraints { make in
                make.edges.equalToSuperview()
            }
        }
        hostView.layoutIfNeeded()
    }

    private var originalPiPText: String {
        let line = L10n.text("悬浮窗运行中", "Floating window running")
        return Array(repeating: line, count: 10).joined(separator: "\n")
    }

    private func togglePiP() {
        if clockRecovery != .idle {
            stopPiPFromShortcut()
            return
        }
        DiagnosticsRuntimeState.recordUserAction((pipController?.isPictureInPictureActive ?? false) ? "点击关闭悬浮窗" : "点击开启悬浮窗")
        updateDiagnosticsPiPState()
        AppDebugLogger.log("Toggle PiP tapped, active=\(pipController?.isPictureInPictureActive ?? false), prepared=\(hasPreparedPiPInfrastructure), wants=\(wantsPiPActive)")
        if pipController?.isPictureInPictureActive != true, isHiddenReferenceRequested {
            startHiddenReferencePiP(atMinimumHeight: false, source: "首页开启")
            return
        }
        if pipController?.isPictureInPictureActive != true, !isPiPTransitioning {
            promotePlayerLayerMinimumHeightForNormalStartIfNeeded(reason: "首页普通开启")
            resetPiPControlsStyleExperimentForNewStartIfNeeded(reason: "首页普通开启")
        }
        if deferBackingVideoStartIfNeeded(resume: { [weak self] in self?.togglePiP() }) { return }
        if (pipController == nil || needsHiddenReferenceInfrastructureRefresh), !preparePiPInfrastructureIfNeeded() {
            isPiPActiveForUI = false
            showMessage(L10n.text("当前环境不支持悬浮窗", "Floating window is not supported here."))
            return
        }

        guard let pipController else {
            isPiPActiveForUI = false
            showMessage(L10n.text("当前环境不支持悬浮窗", "Floating window is not supported here."))
            return
        }

        recoverStalePiPTransitionIfNeeded(reason: "用户点击悬浮窗按钮")

        if isPiPTransitioning {
            AppDebugLogger.log("Toggle PiP ignored while transitioning")
            return
        }

        if pipController.isPictureInPictureActive {
            if requiresPiPCloseConfirmation {
                presentPiPCloseConfirmation()
            } else {
                performHomePiPClose(reason: "首页直接关闭")
            }
        } else {
            AppDebugLogger.log("Start PiP requested")
            cancelDelayedPiPHideCountdown(reason: "首页普通开启悬浮窗")
            wantsPiPActive = true
            hasPrimedPlayerLayerPiPStart = false
            updatePiPAutomaticStartPolicy()
            didRetryLegacyPiPStart = false
            isPiPActiveForUI = true
            configureRunningText()
            startPiPSmoothly()
        }
    }

    private func presentPiPCloseConfirmation() {
        let alert = UIAlertController(
            title: L10n.text("关闭悬浮窗？", "Close floating window?"),
            message: L10n.text("当前已开启防误触保护，请确认是否关闭悬浮窗。", "Confirm that you want to close the floating window."),
            preferredStyle: .alert
        )
        alert.addAction(UIAlertAction(title: L10n.cancel, style: .cancel) { _ in
            DiagnosticsRuntimeState.recordUserAction("取消关闭悬浮窗")
            AppDebugLogger.log("用户取消关闭悬浮窗")
        })
        alert.addAction(UIAlertAction(title: L10n.text("确认关闭", "Close"), style: .destructive) { [weak self] _ in
            DiagnosticsRuntimeState.recordUserAction("确认关闭悬浮窗")
            self?.performHomePiPClose(reason: "防误触确认后关闭")
        })
        present(alert, animated: true)
    }

    private func performHomePiPClose(reason: String) {
        guard pipController?.isPictureInPictureActive == true else { return }
        AppDebugLogger.log("Stop PiP requested: \(reason)")
        wantsPiPActive = false
        shouldHidePiPAfterShortcutStart = false
        cancelShortcutPiPStartRetry()
        cancelDelayedPiPHideCountdown(reason: reason)
        updatePiPAutomaticStartPolicy()
        pendingPiPStartWorkItem?.cancel()
        pipStartTimeoutWorkItem?.cancel()
        isPiPActiveForUI = false
        stopPiPSmoothly()
    }

    private func startPiPAndHideFromHome() {
        if pipController?.isPictureInPictureActive == true {
            applyOneTapMinimumHeight(source: "首页")
        } else if isHiddenReferenceRequested {
            startHiddenReferencePiP(atMinimumHeight: true, source: "首页")
        } else {
            startPiPFromShortcut(shouldHideAfterStart: true)
        }
    }

    private func startHiddenReferencePiP(atMinimumHeight: Bool, source: String, fromShortcut: Bool = false) {
        recoverStalePiPTransitionIfNeeded(reason: "\(source)隐藏路径开启")
        guard !isPiPTransitioning else {
            if isHiddenReferenceSession, wantsPiPActive, atMinimumHeight {
                shouldHidePiPAfterShortcutStart = true
            }
            AppDebugLogger.log("Hidden-path start deferred to current transition: source=\(source), minimum=\(atMinimumHeight)")
            return
        }
        if pipController?.isPictureInPictureActive == true {
            if atMinimumHeight {
                applyOneTapMinimumHeight(source: source)
            } else {
                showMessage(L10n.text("悬浮窗已开启", "Floating window is already on."))
            }
            return
        }
        DiagnosticsRuntimeState.recordUserAction("\(source)：\(atMinimumHeight ? "直接启动0.1pt悬浮窗" : "开启悬浮窗")")
        // Legacy startup retries may restore 44pt; confirm the requested height after didStart.
        shouldHidePiPAfterShortcutStart = atMinimumHeight
        cancelDelayedPiPHideCountdown(reason: "\(source)隐藏路径开启")
        if atMinimumHeight {
            commitPiPHeight(currentMinimumPiPHeight)
        }
        if (pipController == nil || needsHiddenReferenceInfrastructureRefresh), !preparePiPInfrastructureIfNeeded() {
            isPiPActiveForUI = false
            shouldHidePiPAfterShortcutStart = false
            cancelShortcutPiPStartRetry()
            showMessage(L10n.text("当前环境不支持悬浮窗", "Floating window is not supported here."))
            return
        }
        guard isHiddenReferenceSession, pipController != nil else {
            shouldHidePiPAfterShortcutStart = false
            cancelShortcutPiPStartRetry()
            return
        }
        if fromShortcut {
            prepareShortcutPiPStartRetryIfNeeded(preservingMinimumHeight: atMinimumHeight)
        } else {
            cancelShortcutPiPStartRetry()
        }
        wantsPiPActive = true
        hasPrimedPlayerLayerPiPStart = false
        updatePiPAutomaticStartPolicy()
        didRetryLegacyPiPStart = false
        isPiPActiveForUI = true
        AppDebugLogger.logCritical("Unified hidden-path start: source=\(source), directMinimum=\(atMinimumHeight), preferredContentSize=\(currentPiPSize); content-only policy; coexistence transition=\(PiPCoexistenceExperiment.postStartTransitionDelay)s AFTER didStart, not after entry tap")
        startPiPSmoothly(preservingMinimumHeight: atMinimumHeight)
    }

    @discardableResult
    func performPendingShortcutActionIfNeeded(reason: String) -> Bool {
        if PiPShortcutActionCenter.pendingAction == .toggleHiddenWindow,
           UIApplication.shared.applicationState != .active { return false }
        guard let action = PiPShortcutActionCenter.consumePendingAction() else { return false }
        DiagnosticsRuntimeState.recordUserAction("快捷方式：\(shortcutActionTitle(action))")
        AppDebugLogger.logCritical("Shortcut action requested: \(action.rawValue), reason=\(reason), system=\(ProcessInfo.processInfo.operatingSystemVersionString), route=\(pipEngineRoute.rawValue), policy=\(currentKeepAlivePolicy.rawValue), contentOnly=\(isHiddenReferenceRequested), active=\(pipController?.isPictureInPictureActive ?? false), transitioning=\(isPiPTransitioning), height=\(formattedHeight(clampedPiPHeight))")

        switch action {
        case .startFloatingWindow:
            startPiPFromShortcut(shouldHideAfterStart: false)
        case .hideFloatingWindow:
            hidePiPFromShortcut()
        case .startAndHideFloatingWindow:
            startQuickHiddenPiP()
        case .toggleHiddenWindow:
            // Decide on the current AVKit session, never on a cached Control Center value.
            return toggleFromControlLink()
        }
        return true
    }

    private func applyOneTapMinimumHeight(source: String) {
        let actionTitle = shouldUsePlayerLayerPiPCompatibility ? "一键1pt" : "一键0.1pt"
        DiagnosticsRuntimeState.recordUserAction("\(source)：\(actionTitle)")
        AppDebugLogger.log("\(source) \(actionTitle) requested")

        if isPiPTransitioning {
            if wantsPiPActive {
                shouldHidePiPAfterShortcutStart = true
            }
            AppDebugLogger.log("\(source) minimum-height action during transition: deferred=\(wantsPiPActive)")
            return
        }

        guard let pipController, pipController.isPictureInPictureActive else {
            shouldHidePiPAfterShortcutStart = false
            cancelDelayedPiPHideCountdown(reason: "\(source)\(actionTitle)但悬浮窗未开启")
            if !shouldUsePlayerLayerPiPCompatibility {
                startPiPAndHideFromHome()
                return
            }
            showMessage(L10n.text(
                "请先开启悬浮窗并拖到侧边吸附",
                "Enable PiP and dock it to the edge first."
            ))
            return
        }

        shouldHidePiPAfterShortcutStart = false
        cancelDelayedPiPHideCountdown(reason: "\(source)\(actionTitle)")
        commitPiPHeight(currentMinimumPiPHeight)
        showMessage(shouldUsePlayerLayerPiPCompatibility
            ? L10n.text("已调整到1pt", "Set to 1 pt.")
            : L10n.text("已调整到0.1pt", "Set to 0.1 pt."))
    }

    private func startPiPFromShortcut(shouldHideAfterStart: Bool) {
        if isHiddenReferenceRequested {
            startHiddenReferencePiP(atMinimumHeight: shouldHideAfterStart, source: "快捷指令", fromShortcut: true)
            return
        }
        // BETA5_ANCHOR_SHORTCUT_START_AND_HIDE:
        // Only the PlayerLayer compatibility route needs a visible start.
        let directMinimum = shouldHideAfterStart && !shouldUsePlayerLayerPiPCompatibility
        if pipController?.isPictureInPictureActive != true, !isPiPTransitioning {
            if directMinimum {
                commitPiPHeight(currentMinimumPiPHeight)
            } else {
                promotePlayerLayerMinimumHeightForNormalStartIfNeeded(reason: "快捷指令普通开启")
            }
            resetPiPControlsStyleExperimentForNewStartIfNeeded(reason: shouldHideAfterStart ? "快捷指令启用并隐藏" : "快捷指令普通开启")
        }
        if !shouldHideAfterStart {
            cancelDelayedPiPHideCountdown(reason: "普通开启悬浮窗")
        }
        if deferBackingVideoStartIfNeeded(resume: { [weak self] in
            self?.startPiPFromShortcut(shouldHideAfterStart: shouldHideAfterStart)
        }) { return }
        if (pipController == nil || needsHiddenReferenceInfrastructureRefresh), !preparePiPInfrastructureIfNeeded() {
            isPiPActiveForUI = false
            shouldHidePiPAfterShortcutStart = false
            cancelShortcutPiPStartRetry()
            cancelDelayedPiPHideCountdown(reason: "悬浮窗启动失败")
            showMessage(L10n.text("当前环境不支持悬浮窗", "Floating window is not supported here."))
            return
        }

        guard let pipController else {
            isPiPActiveForUI = false
            shouldHidePiPAfterShortcutStart = false
            cancelShortcutPiPStartRetry()
            cancelDelayedPiPHideCountdown(reason: "悬浮窗控制器为空")
            showMessage(L10n.text("当前环境不支持悬浮窗", "Floating window is not supported here."))
            return
        }

        recoverStalePiPTransitionIfNeeded(reason: "快捷方式打开悬浮窗")

        guard !isPiPTransitioning else {
            if wantsPiPActive {
                shouldHidePiPAfterShortcutStart = shouldHidePiPAfterShortcutStart || shouldHideAfterStart
            }
            AppDebugLogger.log("Shortcut start ignored: PiP transitioning")
            return
        }

        if pipController.isPictureInPictureActive {
            shouldHidePiPAfterShortcutStart = false
            if shouldHideAfterStart {
                if shouldUsePlayerLayerPiPCompatibility {
                    applyPlayerLayerMinimumHeightImmediately(reason: "悬浮窗已开启")
                } else {
                    hidePiPFromShortcut()
                }
            } else {
                showMessage(L10n.text("悬浮窗已开启", "Floating window is already on."))
            }
            return
        }

        shouldHidePiPAfterShortcutStart = shouldHideAfterStart
        AppDebugLogger.log("Shortcut start: inactive PiP -> start, hideAfterStart=\(shouldHideAfterStart)")
        prepareShortcutPiPStartRetryIfNeeded(preservingMinimumHeight: directMinimum)
        AppDebugLogger.log("Start PiP requested by shortcut")
        wantsPiPActive = true
        updatePiPAutomaticStartPolicy()
        didRetryLegacyPiPStart = false
        isPiPActiveForUI = true
        configureRunningText()
        startPiPSmoothly(preservingMinimumHeight: directMinimum)
    }

    private func prepareShortcutPiPStartRetryIfNeeded(preservingMinimumHeight: Bool = false) {
        guard pipController?.isPictureInPictureActive != true else {
            cancelShortcutPiPStartRetry()
            return
        }
        shortcutPiPStartRetryRemaining = 2
        shortcutRetryPreservesMinimumHeight = preservingMinimumHeight
        pendingShortcutPiPStartRetry?.cancel()
    }

    private func cancelShortcutPiPStartRetry() {
        pendingShortcutPiPStartRetry?.cancel()
        pendingShortcutPiPStartRetry = nil
        shortcutPiPStartRetryRemaining = 0
        shortcutRetryPreservesMinimumHeight = false
    }

    private func scheduleShortcutPiPStartRetry(reason: String) -> Bool {
        guard shortcutPiPStartRetryRemaining > 0 else { return false }
        shortcutPiPStartRetryRemaining -= 1
        pendingShortcutPiPStartRetry?.cancel()

        let delay: TimeInterval = shortcutPiPStartRetryRemaining == 1 ? 1.2 : 2.5
        AppDebugLogger.log("Shortcut PiP start retry scheduled: \(reason), delay=\(delay)s, remaining=\(shortcutPiPStartRetryRemaining)")
        let workItem = DispatchWorkItem { [weak self] in
            guard
                let self,
                self.pipController?.isPictureInPictureActive != true,
                !self.isPiPTransitioning
            else {
                return
            }
            AppDebugLogger.log("Shortcut PiP start retry fired: \(reason)")
            self.wantsPiPActive = true
            self.updatePiPAutomaticStartPolicy()
            self.isPiPActiveForUI = true
            self.configureRunningText()
            self.startPiPSmoothly(preservingMinimumHeight: self.shortcutRetryPreservesMinimumHeight)
        }
        pendingShortcutPiPStartRetry = workItem
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: workItem)
        return true
    }

    private func hidePiPFromShortcut() {
        if isHiddenReferenceRequested {
            startHiddenReferencePiP(atMinimumHeight: true, source: "快捷指令一键0.1pt", fromShortcut: true)
            return
        }
        if isPiPTransitioning {
            if wantsPiPActive {
                shouldHidePiPAfterShortcutStart = true
                AppDebugLogger.logCritical("Shortcut hide deferred until didStart: compatibility route, target=\(formattedHeight(currentMinimumPiPHeight))")
            }
            return
        }
        guard let pipController, pipController.isPictureInPictureActive else {
            shouldHidePiPAfterShortcutStart = false
            if !shouldUsePlayerLayerPiPCompatibility {
                startPiPFromShortcut(shouldHideAfterStart: true)
                return
            }
            cancelDelayedPiPHideCountdown(reason: "手动隐藏但悬浮窗未开启")
            showMessage(L10n.text("请先开启悬浮窗并吸附到侧边", "Enable PiP and dock it to the edge first."))
            return
        }

        cancelDelayedPiPHideCountdown(reason: "立即隐藏悬浮窗")
        commitPiPHeight(currentMinimumPiPHeight)
        showMessage(shouldUsePlayerLayerPiPCompatibility
            ? L10n.text("已调整到备选方案最小尺寸", "Set to the minimum size for the alternative route.")
            : L10n.text("已隐藏悬浮窗", "Floating window hidden."))
    }

    private func hidePiPAfterShortcutStartIfNeeded() {
        guard shouldHidePiPAfterShortcutStart else { return }
        guard pipController?.isPictureInPictureActive == true, wantsPiPActive,
              !shouldStopPiPAfterCurrentTransition else { return }
        shouldHidePiPAfterShortcutStart = false
        guard shouldUsePlayerLayerPiPCompatibility || clampedPiPHeight != currentMinimumPiPHeight else { return }
        AppDebugLogger.logCritical("Pending minimum-height action applied after didStart: before=\(formattedHeight(clampedPiPHeight)), target=\(formattedHeight(currentMinimumPiPHeight)), contentOnly=\(isHiddenReferenceSession)")
        if shouldUsePlayerLayerPiPCompatibility {
            applyPlayerLayerMinimumHeightImmediately(reason: "新方案启动完成")
            return
        }
        commitPiPHeight(currentMinimumPiPHeight)
        showMessage(shouldUsePlayerLayerPiPCompatibility
            ? L10n.text("已打开并调整到备选方案最小尺寸", "Floating window opened at the alternative route's minimum size.")
            : L10n.text("已打开并隐藏悬浮窗", "Floating window opened and hidden."))
    }

    private func applyPlayerLayerMinimumHeightImmediately(reason: String) {
        guard shouldUsePlayerLayerPiPCompatibility else {
            hidePiPFromShortcut()
            return
        }
        guard pipController?.isPictureInPictureActive == true else { return }

        shouldHidePiPAfterShortcutStart = false
        commitPiPHeight(currentMinimumPiPHeight)
        AppDebugLogger.log("PlayerLayer one-tap shrink applied: \(reason), height=\(formattedHeight(currentMinimumPiPHeight))")
    }

    private func cancelDelayedPiPHideCountdown(reason: String) {
        _ = reason
    }

    private func stopPiPFromShortcut() {
        if clockRecovery == .waitingForActive {
            resetPiPStartStateAfterFailure()
            return
        }
        cancelClockCorrection()
        recoverStalePiPTransitionIfNeeded(reason: "快捷方式关闭悬浮窗")

        let hadKnownPiPSession = pipController != nil && (
            pipController?.isPictureInPictureActive == true
                || isOwnPiPConfirmedActive
                || isPiPActiveForUI
                || pipRuntimeStartedAt != nil
                || wantsPiPActive
                || isPiPTransitioning
        )

        wantsPiPActive = false
        shouldHidePiPAfterShortcutStart = false
        cancelDelayedPiPHideCountdown(reason: "快捷方式关闭悬浮窗")
        updatePiPAutomaticStartPolicy()
        pendingPiPStartWorkItem?.cancel()
        pipStartTimeoutWorkItem?.cancel()
        cancelShortcutPiPStartRetry()
        isPiPActiveForUI = false

        guard !isPiPTransitioning else {
            deferShortcutPiPStopUntilTransitionFinishes(reason: "快捷方式关闭悬浮窗")
            AppDebugLogger.log("Shortcut stop deferred: PiP transitioning")
            return
        }

        guard pipController != nil, hadKnownPiPSession else {
            showMessage(L10n.text("悬浮窗未开启", "Floating window is not on."))
            return
        }

        AppDebugLogger.log("Shortcut stop PiP requested, active=\(pipController?.isPictureInPictureActive ?? false), own=\(isOwnPiPConfirmedActive), runtime=\(pipRuntimeStartedAt != nil)")
        cancelShortcutPiPStopRetry()
        stopPiPSmoothly()
    }

    private func deferShortcutPiPStopUntilTransitionFinishes(reason: String) {
        shouldStopPiPAfterCurrentTransition = true
        pendingShortcutPiPStopRetryRemaining = max(pendingShortcutPiPStopRetryRemaining, 8)
        scheduleShortcutPiPStopRetry(reason: reason)
    }

    private func scheduleShortcutPiPStopRetry(reason: String) {
        pendingShortcutPiPStopRetry?.cancel()
        let workItem = DispatchWorkItem { [weak self] in
            self?.performDeferredShortcutPiPStopIfNeeded(reason: reason)
        }
        pendingShortcutPiPStopRetry = workItem
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.35, execute: workItem)
    }

    private func performDeferredShortcutPiPStopIfNeeded(reason: String) {
        guard shouldStopPiPAfterCurrentTransition else { return }
        if isPiPTransitioning, pendingShortcutPiPStopRetryRemaining > 0 {
            pendingShortcutPiPStopRetryRemaining -= 1
            scheduleShortcutPiPStopRetry(reason: reason)
            return
        }

        shouldStopPiPAfterCurrentTransition = false
        pendingShortcutPiPStopRetryRemaining = 0
        pendingShortcutPiPStopRetry?.cancel()
        pendingShortcutPiPStopRetry = nil
        AppDebugLogger.log("Shortcut deferred stop fired: \(reason)")
        stopPiPFromShortcut()
    }

    private func cancelShortcutPiPStopRetry() {
        shouldStopPiPAfterCurrentTransition = false
        pendingShortcutPiPStopRetryRemaining = 0
        pendingShortcutPiPStopRetry?.cancel()
        pendingShortcutPiPStopRetry = nil
    }

    private func shortcutActionTitle(_ action: PiPShortcutAction) -> String {
        switch action {
        case .startFloatingWindow:
            return L10n.text("打开悬浮窗", "Open Floating Window")
        case .hideFloatingWindow:
            return L10n.text("隐藏悬浮窗", "Hide Floating Window")
        case .startAndHideFloatingWindow:
            return L10n.text("打开并隐藏悬浮窗", "Open and Hide")
        case .toggleHiddenWindow:
            return L10n.text("切换悬浮窗", "Toggle Overlay")
        }
    }

    private func observeLooping(for playerItem: AVPlayerItem) {
        if let playerEndObserver = playerEndObserver {
            NotificationCenter.default.removeObserver(playerEndObserver)
        }
        playerEndObserver = NotificationCenter.default.addObserver(
            forName: .AVPlayerItemDidPlayToEndTime,
            object: playerItem,
            queue: .main
        ) { [weak self] _ in
            self?.restartPlaybackFromBeginning()
        }
    }

    private func observePlaybackHealth(for player: AVPlayer, item: AVPlayerItem) {
        guard shouldPrepareBackingPlayerForPlayback else { return }
        if shouldUsePlayerLayerPiPCompatibility {
            // Keep the PlayerLayer route close to the original app: one playing
            // video layer plus PiP, without KVO self-healing loops competing with
            // foreground apps.
            playerStallObserver.map(NotificationCenter.default.removeObserver)
            playerStallObserver = nil
            playerPauseObserver?.invalidate()
            playerPauseObserver = nil
            playerLayerTimeControlObserver?.invalidate()
            playerLayerTimeControlObserver = nil
            return
        }
        guard !shouldUsePlayerLayerPiPCompatibility else { return }

        if let playerStallObserver = playerStallObserver {
            NotificationCenter.default.removeObserver(playerStallObserver)
        }
        playerPauseObserver?.invalidate()

        playerStallObserver = NotificationCenter.default.addObserver(
            forName: .AVPlayerItemPlaybackStalled,
            object: item,
            queue: .main
        ) { [weak self] _ in
            self?.keepPlaybackAlive()
        }

        playerPauseObserver = player.observe(\.timeControlStatus, options: [.new]) { [weak self] player, _ in
            guard
                let self,
                self.shouldKeepPiPPlaybackAlive,
                player.timeControlStatus == .paused
            else {
                return
            }
            DispatchQueue.main.async {
                self.keepPlaybackAlive()
            }
        }
    }

    private func observePlayerLayerPipelineHealth(for player: AVPlayer, item: AVPlayerItem) {
        if let playerStallObserver = playerStallObserver {
            NotificationCenter.default.removeObserver(playerStallObserver)
        }
        playerPauseObserver?.invalidate()
        playerPauseObserver = nil
        playerLayerTimeControlObserver?.invalidate()

        playerStallObserver = NotificationCenter.default.addObserver(
            forName: .AVPlayerItemPlaybackStalled,
            object: item,
            queue: .main
        ) { [weak self] _ in
            self?.recoverPlayerLayerPipelineIfNeeded(reason: "PlayerLayer播放停滞")
        }

        playerLayerTimeControlObserver = player.observe(\.timeControlStatus, options: [.new]) { [weak self] player, _ in
            guard let self, self.shouldUsePlayerLayerPiPCompatibility else { return }
            guard self.shouldKeepPiPPlaybackAlive else { return }
            guard player.timeControlStatus != .playing else { return }
            DispatchQueue.main.async {
                self.recoverPlayerLayerPipelineIfNeeded(reason: "PlayerLayer状态=\(player.timeControlStatus.rawValue)")
            }
        }
    }

    private func recoverPlayerLayerPipelineIfNeeded(reason: String) {
        guard shouldUsePlayerLayerPiPCompatibility, shouldKeepPiPPlaybackAlive else { return }
        guard let player = playerLayer?.player else { return }
        guard FrameRatePreference.isHighRefreshEnabled else {
            player.pause()
            stopPlayerLayerActivityDisplayLink(reason: "强制120关闭，跳过PlayerLayer自愈")
            resetPlayerLayerTransientStateForHighRefreshOff(reason: "强制120关闭，跳过PlayerLayer自愈")
            return
        }
        let now = CACurrentMediaTime()
        guard now - lastPlayerLayerPipelineRecoveryAt > 0.75 else { return }
        lastPlayerLayerPipelineRecoveryAt = now

        configureBackingPlayerForPiP(player)
        if player.currentItem?.status == .readyToPlay {
            player.seek(to: player.currentTime(), toleranceBefore: .zero, toleranceAfter: .zero) { [weak self, weak player] _ in
                guard let self, self.shouldUsePlayerLayerPiPCompatibility, self.shouldKeepPiPPlaybackAlive else { return }
                player?.play()
                self.scheduleTransientPlayerLayerPiPAudioRelease(reason: "PlayerLayer管线自愈：\(reason)")
                AppDebugLogger.log("PlayerLayer pipeline recovered: \(reason)")
            }
        } else {
            player.play()
            scheduleTransientPlayerLayerPiPAudioRelease(reason: "PlayerLayer管线自愈：\(reason)")
            AppDebugLogger.log("PlayerLayer pipeline recovered without ready item: \(reason)")
        }
    }

    private func restartPlaybackFromBeginning() {
        guard let player = playerLayer?.player else { return }
        if shouldUsePlayerLayerPiPCompatibility {
            guard FrameRatePreference.isHighRefreshEnabled else {
                player.pause()
                stopPlayerLayerActivityDisplayLink(reason: "强制120关闭，跳过PlayerLayer循环续播")
                resetPlayerLayerTransientStateForHighRefreshOff(reason: "强制120关闭，跳过PlayerLayer循环续播")
                return
            }
            player.seek(to: .zero) { [weak self, weak player] _ in
                guard let self, self.shouldKeepPiPPlaybackAlive else {
                    player?.pause()
                    return
                }
                player?.play()
                self.scheduleTransientPlayerLayerPiPAudioRelease(reason: "PlayerLayer视频循环续播")
            }
            return
        }
        // 单帧视频（duration ≈ 0.1s）播完后保持暂停，不循环
        // PiP 保活不需要 player 实际播放，只需 player 对象存在
        guard let item = player.currentItem, item.duration.seconds > 0.15 else {
            player.pause()  // 明确暂停，避免「播完-暂停-play()-播完」的每秒 10 次循环
            return
        }
        player.seek(to: .zero) { [weak self, weak player] _ in
            guard let self else { return }
            guard self.shouldKeepPiPPlaybackAlive else {
                player?.pause()
                return
            }
            self.updateBackingPlayerPlaybackForCurrentMode()
        }
    }

    private func keepPlaybackAlive() {
        guard shouldKeepPiPPlaybackAlive else {
            updateDisplaySleepDiagnostics(reason: "保活刷新未保活", shouldLog: true)
            return
        }
        recordPiPRuntimeHealthCheckpoint()
        if isHiddenReferenceSession {
            KeepAliveLogger.heartbeat()
            return
        }
        UIApplication.shared.isIdleTimerDisabled = false
        if shouldUsePlayerLayerPiPCompatibility {
            BackgroundTaskManager.shared.forceStopAndDeactivate()
            PowerUsageLogger.markKeepAliveStop()
            KeepAliveLogger.heartbeat()
            if isPiPTransitioning && wantsPiPActive && !isOwnPiPConfirmedActive {
                primePlayerLayerPiPStartIfNeeded(reason: "PlayerLayer视频型PiP启动保活")
            } else {
                updateBackingPlayerPlaybackForCurrentMode()
                scheduleTransientPlayerLayerPiPAudioRelease(reason: "PlayerLayer视频型PiP保活")
            }
            updateDisplaySleepDiagnostics(reason: "PlayerLayer视频型PiP保活", shouldLog: true)
            AppDebugLogger.log(isPiPTransitioning && !isOwnPiPConfirmedActive ? "PlayerLayer PiP startup is primed with video pipeline" : "PlayerLayer PiP keeps video pipeline alive")
            return
        }
        if shouldUsePiPOnlyKeepAlive {
            BackgroundTaskManager.shared.forceStopAndDeactivate()
            PowerUsageLogger.markKeepAliveStop()
            KeepAliveLogger.heartbeat()
            releaseMediaAudioSessionForPiPOnly(reason: "低功耗保活")
            updateBackingPlayerPlaybackForCurrentMode()
            updateDisplaySleepDiagnostics(reason: "低功耗保活", shouldLog: true)
            AppDebugLogger.log(shouldPlayBackingPlayerForKeepAlive ? "PiP-only keepAlive uses backing player for playerLayer compatibility" : "PiP-only keepAlive without backing player")
            return
        } else {
            configurePiPAudioSession()
            PowerUsageLogger.markKeepAliveStart()
            BackgroundTaskManager.shared.startPlay()
            KeepAliveLogger.heartbeat()
        }
        updateBackingPlayerPlaybackForCurrentMode()
        updateDisplaySleepDiagnostics(reason: "音频强保活", shouldLog: true)
    }

    private func recordPiPRuntimeHealthCheckpoint() {
        // An old in-memory session flag is not evidence that PiP is still active.
        guard let pipRuntimeStartedAt,
              pipController?.isPictureInPictureActive == true,
              !isStoppingPiP else { return }
        let now = Date()
        let defaults = UserDefaults.standard
        checkWidgetRecovery()
        let previous = defaults.double(forKey: userDefaultsPiPRuntimeLastConfirmedAtKey)
        // Save the first confirmed tick of a short run, then keep the regular 30 s cadence.
        let firstTick = previous == pipRuntimeStartedAt.timeIntervalSince1970 && now.timeIntervalSince(pipRuntimeStartedAt) >= 1
        guard firstTick || previous <= 0 || now.timeIntervalSince1970 - previous >= 30 else { return }
        defaults.set(now.timeIntervalSince1970, forKey: userDefaultsPiPRuntimeLastConfirmedAtKey)
        defaults.set(
            now.addingTimeInterval(pipRuntimeHeartbeatTimeout).timeIntervalSince1970,
            forKey: userDefaultsPiPRuntimeExpectedStopAtKey
        )
        LightweightRuntimeDiagnostics.recordPiPCheckpoint(
            reason: "PiP定时采样",
            isActive: true,
            engineRoute: pipEngineRoute.rawValue,
            keepAlivePolicy: currentKeepAlivePolicy.rawValue,
            height: clampedPiPHeight,
            audioPlaying: shouldUsePiPOnlyKeepAlive ? false : BackgroundTaskManager.shared.isPlaying
        )
    }

    private func pauseBackingPlayerIfIdle() {
        guard !shouldKeepPiPPlaybackAlive else { return }
        playerLayer?.player?.pause()
    }

    private var shouldPlayBackingPlayerForKeepAlive: Bool {
        if shouldUsePlayerLayerPiPCompatibility {
            return (isOwnPiPConfirmedActive || isPiPTransitioning) && wantsPiPActive
        }
        return !shouldUsePiPOnlyKeepAlive || shouldPrepareBackingPlayerForPlayback
    }

    private func updateBackingPlayerPlaybackForCurrentMode() {
        guard let player = playerLayer?.player else { return }
        configureBackingPlayerForPiP(player)
        if shouldUsePlayerLayerPiPCompatibility {
            guard FrameRatePreference.isHighRefreshEnabled else {
                player.pause()
                stopPlayerLayerActivityDisplayLink(reason: "强制120关闭")
                resetPlayerLayerTransientStateForHighRefreshOff(reason: "强制120关闭")
                updateDisplaySleepDiagnostics()
                return
            }
            // 仿原作者路线：PlayerLayer 持续播放，并配合 30fps 默认 RunLoop 活性驱动。
            player.play()
            startPlayerLayerActivityDisplayLinkIfNeeded(reason: "PlayerLayer视频管线续播")
            scheduleTransientPlayerLayerPiPAudioRelease(reason: "PlayerLayer视频管线续播")
        } else if shouldPlayBackingPlayerForKeepAlive {
            player.play()
        } else {
            player.pause()
        }
        updateDisplaySleepDiagnostics()
    }

    private func configurePiPAudioSession() {
        do {
            if shouldUsePlayerLayerPiPCompatibility {
                configureTransientPlayerLayerPiPStartAudioSession(reason: "PlayerLayer PiP启动")
                return
            }
            try AVAudioSession.sharedInstance().setCategory(.playback, mode: .default, options: .mixWithOthers)
            try AVAudioSession.sharedInstance().setActive(true)
        } catch {
            print(error)
        }
    }

    private func configureTransientPlayerLayerPiPStartAudioSession(reason: String) {
        guard shouldUsePlayerLayerPiPCompatibility else { return }
        guard shouldUsePlayerLayerPiPStartupAudioSession else {
            AppDebugLogger.log("PlayerLayer PiP startup audio session skipped to preserve system volume keys: \(reason)")
            return
        }
        do {
            let session = AVAudioSession.sharedInstance()
            let mode = playerLayerPiPStartAudioMode
            try session.setCategory(mode.category, mode: isReferenceIPAPureRoute ? .moviePlayback : .default, options: mode.options)
            if mode.shouldActivateSession {
                try session.setActive(true)
            }
            AppDebugLogger.log("PlayerLayer PiP transient \(mode.logName) audio session prepared: \(reason)")
        } catch {
            AppDebugLogger.log("PlayerLayer PiP transient audio prepare failed: \(reason), \(error.localizedDescription)")
        }
    }

    private func preparePlayerLayerVideoOnlyAudioState(reason: String) {
        guard shouldUsePlayerLayerPiPCompatibility else { return }
        pendingPlayerLayerAudioReleaseWorkItem?.cancel()
        pendingPlayerLayerAudioReleaseWorkItem = nil
        BackgroundTaskManager.shared.forceStopAndDeactivate()
        AppDebugLogger.log("PlayerLayer video-only audio state prepared: \(reason)")
    }

    private func primePlayerLayerPiPStartIfNeeded(reason: String) {
        guard shouldUsePlayerLayerPiPCompatibility else { return }
        guard !hasPrimedPlayerLayerPiPStart else { return }
        hasPrimedPlayerLayerPiPStart = true
        pendingPlayerLayerAudioReleaseWorkItem?.cancel()
        pendingPlayerLayerAudioReleaseWorkItem = nil
        BackgroundTaskManager.shared.forceStopAndDeactivate()
        configureTransientPlayerLayerPiPStartAudioSession(reason: reason)

        guard let player = playerLayer?.player else {
            AppDebugLogger.log("PlayerLayer PiP prime skipped: player nil, reason=\(reason)")
            return
        }
        configureBackingPlayerForPiP(player)
        player.isMuted = true
        player.volume = 0
        player.seek(to: .zero, toleranceBefore: .zero, toleranceAfter: .zero) { [weak self, weak player] _ in
            guard
                let self,
                self.shouldUsePlayerLayerPiPCompatibility,
                self.isPiPTransitioning,
                self.wantsPiPActive,
                !self.isOwnPiPConfirmedActive
            else {
                player?.pause()
                return
            }
            // 仿原作者：启动阶段就让 PlayerLayer 视频管线跑起来，避免额外空 DisplayLink。
            player?.play()
            self.updateDisplaySleepDiagnostics(reason: "PlayerLayer PiP启动预热", shouldLog: true)
            AppDebugLogger.log("PlayerLayer PiP primed video pipeline: \(reason)")
        }
    }

    private func activatePlayerLayerPiPStartAudioIfNeeded(attempt: Int) -> Bool {
        guard shouldUsePlayerLayerPiPCompatibility else { return false }
        guard shouldUsePlayerLayerPiPStartupAudioSession else {
            if attempt == playerLayerActivePlaybackFallbackAttempt {
                AppDebugLogger.log("PlayerLayer PiP playback fallback suppressed to preserve system volume keys: attempt=\(attempt)")
            }
            return false
        }
        guard playerLayerPiPStartAudioMode != .playbackActive else { return false }
        guard attempt >= playerLayerActivePlaybackFallbackAttempt else { return false }
        // 从 ambient 升级到 playback category-only，不 setActive，不劫持音量键
        playerLayerPiPStartAudioMode = .playbackCategoryOnly
        hasPrimedPlayerLayerPiPStart = false
        AppDebugLogger.log("PlayerLayer PiP fallback to active playback audio session after \(PlayerLayerPiPStartAudioMode.defaultStartupMode.logName) attempts: attempt=\(attempt)")
        primePlayerLayerPiPStartIfNeeded(reason: "PlayerLayer PiP启动兜底")
        return true
    }

    private func deactivatePiPAudioSessionIfPossible() {
        do {
            try AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
        } catch {
            AppDebugLogger.log("Deactivate audio session skipped: \(error.localizedDescription)")
        }
    }

    private func releaseMediaAudioSessionForPiPOnly(reason: String) {
        guard shouldUsePiPOnlyKeepAlive else { return }
        guard !shouldUsePlayerLayerPiPCompatibility else {
            AppDebugLogger.log("PiP-only audio release skipped for PlayerLayer route: \(reason)")
            return
        }
        do {
            let session = AVAudioSession.sharedInstance()
            try session.setActive(false, options: .notifyOthersOnDeactivation)
            try session.setCategory(.soloAmbient, mode: .default)
            AppDebugLogger.log("PiP-only released media audio session: \(reason)")
        } catch {
            AppDebugLogger.log("PiP-only audio release skipped: \(reason), \(error.localizedDescription)")
        }
    }

    private func releaseTransientPlayerLayerPiPAudioSession(reason: String) {
        guard shouldUsePlayerLayerPiPCompatibility else { return }
        pendingPlayerLayerAudioReleaseWorkItem?.cancel()
        pendingPlayerLayerAudioReleaseWorkItem = nil
        do {
            let session = AVAudioSession.sharedInstance()
            try session.setActive(false, options: .notifyOthersOnDeactivation)
            try session.setCategory(.soloAmbient, mode: .default)
            AppDebugLogger.log("PlayerLayer PiP released transient audio session: \(reason)")
        } catch {
            AppDebugLogger.log("PlayerLayer PiP audio release skipped: \(reason), \(error.localizedDescription)")
        }
    }

    private func scheduleTransientPlayerLayerPiPAudioRelease(reason: String) {
        guard shouldUsePlayerLayerPiPCompatibility else { return }
        guard shouldSettlePlayerLayerAudioAfterStart else {
            keepTransientPlayerLayerPiPAudioSession(reason: reason)
            return
        }
        guard pipController?.isPictureInPictureActive == true, !isPiPTransitioning, wantsPiPActive else { return }
        pendingPlayerLayerAudioReleaseWorkItem?.cancel()
        let workItem = DispatchWorkItem { [weak self] in
            guard
                let self,
                self.shouldUsePlayerLayerPiPCompatibility,
                self.shouldSettlePlayerLayerAudioAfterStart,
                self.pipController?.isPictureInPictureActive == true,
                !self.isPiPTransitioning,
                self.wantsPiPActive
            else {
                return
            }
            self.settleTransientPlayerLayerPiPAudioSession(reason: reason)
            self.updateDisplaySleepDiagnostics(reason: "PlayerLayer延迟切换音频类别", shouldLog: true)
        }
        pendingPlayerLayerAudioReleaseWorkItem = workItem
        DispatchQueue.main.asyncAfter(deadline: .now() + playerLayerAudioReleaseDelay, execute: workItem)
        AppDebugLogger.log("PlayerLayer PiP scheduled transient audio settle: \(reason), delay=\(String(format: "%.1f", playerLayerAudioReleaseDelay))s")
    }

    private var shouldSettlePlayerLayerAudioAfterStart: Bool {
        // PiP 启动成功后只做 setActive(false)，不改 category
        // 目标：音量键归还给系统（Ringtone），同时 PiP 仍存活
        true
    }

    private var shouldUsePlayerLayerPiPStartupAudioSession: Bool {
        // PlayerLayer PiP 需要 .playback 才能让 pipPossible=true
        true
    }

    private func keepTransientPlayerLayerPiPAudioSession(reason: String) {
        guard shouldUsePlayerLayerPiPCompatibility else { return }
        pendingPlayerLayerAudioReleaseWorkItem?.cancel()
        pendingPlayerLayerAudioReleaseWorkItem = nil
        AppDebugLogger.log("PlayerLayer PiP keeps \(playerLayerPiPStartAudioMode.logName) audio session to avoid auto stop: \(reason)")
    }

    private func settleTransientPlayerLayerPiPAudioSession(reason: String) {
        guard shouldUsePlayerLayerPiPCompatibility else { return }
        pendingPlayerLayerAudioReleaseWorkItem?.cancel()
        pendingPlayerLayerAudioReleaseWorkItem = nil
        do {
            let session = AVAudioSession.sharedInstance()
            try session.setActive(false, options: .notifyOthersOnDeactivation)
            AppDebugLogger.log("PlayerLayer PiP deactivated audio session (kept category): \(reason)")
        } catch {
            AppDebugLogger.log("PlayerLayer PiP audio deactivation skipped: \(reason), \(error.localizedDescription)")
        }
    }

    private func resetPlayerLayerTransientStateForHighRefreshOff(reason: String) {
        guard shouldUsePlayerLayerPiPCompatibility else { return }
        pendingPlayerLayerAudioReleaseWorkItem?.cancel()
        pendingPlayerLayerAudioReleaseWorkItem = nil
        hasPrimedPlayerLayerPiPStart = false
        playerLayerPiPStartAudioMode = .defaultStartupMode
        do {
            try AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
            AppDebugLogger.log("PlayerLayer transient state reset for high refresh off: \(reason)")
        } catch {
            AppDebugLogger.log("PlayerLayer high refresh off audio deactivate skipped: \(reason), \(error.localizedDescription)")
        }
    }

    private func settlePlayerLayerPiPAfterStart() {
        guard shouldUsePlayerLayerPiPCompatibility else { return }
        guard let player = playerLayer?.player else {
            preparePlayerLayerVideoOnlyAudioState(reason: "PiP启动完成但播放器不存在")
            return
        }
        guard FrameRatePreference.isHighRefreshEnabled else {
            player.pause()
            stopPlayerLayerActivityDisplayLink(reason: "PiP启动完成但强制120关闭")
            resetPlayerLayerTransientStateForHighRefreshOff(reason: "PiP启动完成但强制120关闭")
            updateDisplaySleepDiagnostics(reason: "PlayerLayer PiP启动后强制120关闭", shouldLog: true)
            return
        }
        player.play()
        scheduleTransientPlayerLayerPiPAudioRelease(reason: "PiP启动完成")
        updateDisplaySleepDiagnostics(reason: "PlayerLayer PiP启动后保持视频管线", shouldLog: true)
    }

    private var shouldKeepPiPPlaybackAlive: Bool {
        wantsPiPActive && (isOwnPiPConfirmedActive || isPiPTransitioning)
    }

    private var currentKeepAlivePolicy: KeepAlivePolicy {
        KeepAlivePolicy.current
    }

    var usesIOS15NativeContentRefresh: Bool {
        PiPNativeContentRefreshPolicy.supports(
            systemMajorVersion: ProcessInfo.processInfo.operatingSystemVersion.majorVersion,
            isPlayerLayer: shouldUsePlayerLayerPiPCompatibility,
            isPiPOnly: currentKeepAlivePolicy == .pipOnly
        )
    }

    var isRefreshRequestTrialEligible: Bool {
        usesIOS15NativeContentRefresh && wantsPiPActive && !isStoppingPiP
            && pipController?.isPictureInPictureActive == true
    }

    private var usesLegacyTrialContent: Bool {
        #if PIP_REFRESH_COMPARISON
        return usesIOS15NativeContentRefresh && PiPRefreshRequestTrial.contentMode == .legacy
        #else
        return false
        #endif
    }

    @objc private func handleRefreshRequestTrialChanged() {
        guard isRefreshRequestTrialEligible, !detectionOnly else {
            AppDebugLogger.logRuntime("Refresh trial saved; no active content request: \(PiPRefreshRequestTrial.summary)")
            return
        }
        updateNativeContentRefresh()
        AppDebugLogger.logRuntime("Refresh trial content APPLIED: active=\(isRefreshRequestTrialEligible), preferredFPS=\(nativeContentDisplayLink?.preferredFramesPerSecond ?? 0), range=\(String(describing: nativeContentDisplayLink?.preferredFrameRateRange)), legacyClock=\(clockRenderTimer != nil); \(PiPRefreshRequestTrial.summary); PiP controller not restarted")
    }


    private var shouldUsePiPOnlyKeepAlive: Bool {
        !currentKeepAlivePolicy.usesAudioContinuously && !isLockScreenAudioBoostActive
    }

    private func updateContinuousDiagnosticsForStableVideoCall(reason: String) {
        let shouldSuppress = !shouldUsePlayerLayerPiPCompatibility
            && currentKeepAlivePolicy == .pipOnly
            && shouldKeepPiPPlaybackAlive
        PerformanceDiagnosticsLogger.setRuntimeSamplingSuppressed(shouldSuppress, reason: reason)
    }

    private func updatePiPAutomaticStartPolicy() {
        guard #available(iOS 14.2, *), let pipController else { return }
        if needsFreshNativeController {
            pipController.canStartPictureInPictureAutomaticallyFromInline = false
            return
        }
        if wantsPiPActive, !isStoppingPiP, !pipController.isPictureInPictureActive, usesIOS15NativeContentRefresh {
            pipCoexistenceExperiment.prepareControlsBeforeNativeStart(
                controller: pipController, systemMajorVersion: ProcessInfo.processInfo.operatingSystemVersion.majorVersion)
        }
        pipController.canStartPictureInPictureAutomaticallyFromInline = wantsPiPActive
    }

    private func beginPiPTransition(expectedActive: Bool, reason: String) {
        didRecoverStalePiPStop = false
        if shouldUsePlayerLayerPiPCompatibility, expectedActive {
            hasPrimedPlayerLayerPiPStart = false
            playerLayerPiPStartAudioMode = .defaultStartupMode
        }
        isPiPTransitioning = true
        pipTransitionStartedAt = Date()
        pipTransitionReason = reason
        pipTransitionExpectedActive = expectedActive
        schedulePiPTransitionWatchdog(reason: reason)
        #if PIP_REFRESH_COMPARISON
        NotificationCenter.default.post(name: PiPRefreshComparisonRuntime.didChangeNotification, object: nil)
        #endif
    }

    private func finishPiPTransition() {
        pipTransitionWatchdogWorkItem?.cancel()
        pipTransitionWatchdogWorkItem = nil
        pipTransitionStartedAt = nil
        pipTransitionReason = "未知"
        pipTransitionExpectedActive = nil
        isPiPTransitioning = false
        #if PIP_REFRESH_COMPARISON
        NotificationCenter.default.post(name: PiPRefreshComparisonRuntime.didChangeNotification, object: nil)
        #endif
    }

    private func schedulePiPTransitionWatchdog(reason: String) {
        pipTransitionWatchdogWorkItem?.cancel()
        let workItem = DispatchWorkItem { [weak self] in
            self?.recoverStalePiPTransition(reason: "watchdog: \(reason)")
        }
        pipTransitionWatchdogWorkItem = workItem
        DispatchQueue.main.asyncAfter(deadline: .now() + piPTransitionWatchdogDelay, execute: workItem)
    }

    private var piPTransitionWatchdogDelay: TimeInterval {
        pipTransitionExpectedActive == false ? 6.0 : 4.0
    }

    private var piPStopTransitionGraceDelay: TimeInterval {
        1.5
    }

    private func recoverStalePiPTransition(reason: String) {
        guard isPiPTransitioning else { return }
        cancelClockCorrection()
        logIOS15PiPStartupCheckpoint("watchdog: \(reason)", controller: pipController)
        pipCoexistenceExperiment.checkpoint("transition watchdog")

        let active = pipController?.isPictureInPictureActive ?? false
        let elapsed = pipTransitionStartedAt.map { Date().timeIntervalSince($0) } ?? 0
        let expectedText = pipTransitionExpectedActive.map(String.init(describing:)) ?? "nil"
        AppDebugLogger.log(
            "PiP transition watchdog recovered: reason=\(reason), startedReason=\(pipTransitionReason), elapsed=\(String(format: "%.1f", elapsed))s, active=\(active), wants=\(wantsPiPActive), ui=\(isPiPActiveForUI), stopping=\(isStoppingPiP), expectedActive=\(expectedText)"
        )

        pendingPiPStartWorkItem?.cancel()
        pipStartTimeoutWorkItem?.cancel()
        pipTransitionWatchdogWorkItem?.cancel()
        pendingPlayerLayerAudioReleaseWorkItem?.cancel()
        pendingPlayerLayerAudioReleaseWorkItem = nil
        pendingPiPStartWorkItem = nil
        pipStartTimeoutWorkItem = nil
        hasPrimedPlayerLayerPiPStart = false
        playerLayerPiPStartAudioMode = .defaultStartupMode
        let recoveredExpectedStop = pipTransitionExpectedActive == false
        finishPiPTransition()
        isStoppingPiP = false
        didRetryLegacyPiPStart = false
        didRecoverStalePiPStop = recoveredExpectedStop

        if active {
            wantsPiPActive = true
            isOwnPiPConfirmedActive = true
            isPiPActiveForUI = true
            updatePiPAutomaticStartPolicy()
            prepareCustomViewForPiPStart()
            configureRunningText()
            showPiPContentForOpening()
            if pipRuntimeStartedAt == nil {
                beginPiPRuntimeSession()
            } else if widgetRecovery.closed {
                widgetRecovery = WidgetRecovery()
                publishCurrentWidget(recoveryReason: "stop-cancelled")
            }
            keepPlaybackAlive()
            cancelShortcutPiPStartRetry()
            hidePiPAfterShortcutStartIfNeeded()
            KeepAliveLogger.heartbeat()
        } else {
            pipCoexistenceExperiment.restore()
            releaseTransientPlayerLayerPiPAudioSession(reason: "PiP过渡状态恢复未启动")
            handleOwnPiPInvalidated(reason: "PiP过渡状态恢复：\(reason)")
        }

        updateDiagnosticsPiPState()
        updateDisplaySleepDiagnostics(reason: "PiP过渡状态恢复", shouldLog: true)
        updateHomeView()
    }

    @discardableResult
    private func recoverStalePiPTransitionIfNeeded(reason: String) -> Bool {
        if recoverStalePiPStopTransitionIfNeeded(reason: reason) {
            return true
        }
        guard isPiPTransitioning, let pipTransitionStartedAt else { return false }
        guard Date().timeIntervalSince(pipTransitionStartedAt) >= piPTransitionWatchdogDelay else { return false }
        recoverStalePiPTransition(reason: reason)
        return true
    }

    @discardableResult
    private func recoverStalePiPStopTransitionIfNeeded(reason: String) -> Bool {
        guard isPiPTransitioning, !wantsPiPActive else { return false }
        guard let pipTransitionStartedAt else {
            recoverStalePiPTransition(reason: "\(reason)：停止转场缺少开始时间")
            return true
        }
        guard Date().timeIntervalSince(pipTransitionStartedAt) >= piPStopTransitionGraceDelay else { return false }
        recoverStalePiPTransition(reason: "\(reason)：停止转场超时")
        return true
    }

    private var shouldPreviewPiPHeightLive: Bool {
        (isOwnPiPConfirmedActive || isPiPTransitioning) && !isPiPSuspendedAtSide
    }

    private var shouldRunPiPContentUpdates: Bool {
        guard !isHiddenReferenceSession else { return false }
        guard !isExtremeSilentModeEnabled else { return false }
        return (isOwnPiPConfirmedActive || isPiPTransitioning) && !isPiPSuspendedAtSide && !isPiPVisuallyHidden
    }

    private var shouldRunLowCostPiPContentUpdates: Bool {
        guard !isHiddenReferenceSession else { return false }
        return (isOwnPiPConfirmedActive || isPiPTransitioning) && !isPiPSuspendedAtSide && !isPiPVisuallyHidden
    }

    private func updateAutoHiddenOverheadState(reason: String) {
        guard !shouldUsePlayerLayerPiPCompatibility else { return }
        guard isOwnPiPConfirmedActive || isPiPTransitioning else { return }
        if isPiPVisuallyHidden {
            pauseAutoHiddenOverheadIfNeeded(reason: reason)
        } else {
            resumeAutoHiddenOverheadIfNeeded(reason: reason)
        }
    }

    private func pauseAutoHiddenOverheadIfNeeded(reason: String) {
        if isAutoHiddenOverheadPaused {
            applyStableVideoCallHiddenSurface()
            return
        }
        isAutoHiddenOverheadPaused = true
        clockOverlayView?.resetReadings()
        stopClockTimer()
        applyStableVideoCallHiddenSurface()
        AppDebugLogger.log("PiP 0.1pt hidden mode paused extra overhead: \(reason)")
    }

    private func applyStableVideoCallHiddenSurface() {
        textView?.isHidden = true
        textView?.alpha = 0
        textView?.layer.opacity = 0
        clockOverlayView?.isHidden = true
        clockOverlayView?.alpha = 0
        clockOverlayView?.layer.opacity = 0
    }

    private func resumeAutoHiddenOverheadIfNeeded(reason: String) {
        guard isAutoHiddenOverheadPaused else { return }
        isAutoHiddenOverheadPaused = false
        configureRunningText()
        if shouldRenderClockMode {
            startClockTimerIfNeeded()
        }
        AppDebugLogger.log("PiP hidden mode resumed content overhead: \(reason)")
    }

    private func handleOwnPiPInvalidated(reason: String) {
        retireNativeController(reason: "invalidated: \(reason)")
        logPiPControlsTrace("invalidated")
        pipControlsTraceSessionID = nil
        endHiddenReferenceDriverSuppression()
        pipCoexistenceExperiment.clearMaintainedControls()
        shouldHidePiPAfterShortcutStart = false
        cancelShortcutPiPStartRetry()
        let hadOwnSession = isOwnPiPConfirmedActive || pipRuntimeStartedAt != nil
        let shouldNotifyStopped = hadOwnSession
            && !isStoppingPiP
            && !isClosingPiPFromCustomContentTap
            && !KeepAliveNotificationTester.shouldSuppressPiPStoppedNotification(reason: reason)
        let stoppedMode = currentKeepAlivePolicy.diagnosticsName
        pipExpectedActiveBeforeStop = nil
        resumeAutoHiddenOverheadIfNeeded(reason: "PiP失效")
        cancelDelayedPiPHideCountdown(reason: "悬浮窗失效")
        wantsPiPActive = false
        isOwnPiPConfirmedActive = false
        isPiPActiveForUI = false
        isStoppingPiP = false
        didRetryLegacyPiPStart = false
        didRecoverStalePiPStop = false
        hasPrimedPlayerLayerPiPStart = false
        playerLayerPiPStartAudioMode = .defaultStartupMode
        updatePiPAutomaticStartPolicy()
        detachLegacyCustomViewIfNeeded()
        stopClockTimer()
        stopPlayerLayerActivityDisplayLink(reason: reason)
        resetLockScreenAudioBoost(reason: reason)
        BackgroundTaskManager.shared.stopPlay()
        releaseTransientPlayerLayerPiPAudioSession(reason: reason)
        PowerUsageLogger.markKeepAliveStop()
        pauseBackingPlayerIfIdle()
        endBackgroundTask()
        if pipRuntimeStartedAt != nil || pipRuntimeDuration > 0 {
            if reason.hasPrefix("进入前台"), let start = pipRuntimeStartedAt {
                let detectedAt = Date()
                let lastConfirmedDate = runtimeLastConfirmedDate(start: start, detectedAt: detectedAt)
                finishPiPRuntimeSession(stoppedAt: lastConfirmedDate, detectedAt: detectedAt)
                AppDebugLogger.log(
                    "PiP invalidation discovered in foreground, lastConfirmed=\(formattedStopTime(lastConfirmedDate)), detectedAt=\(formattedStopTime(detectedAt))"
                )
            } else {
                finishPiPRuntimeSession()
            }
        }
        if hadOwnSession {
            KeepAliveLogger.markPiPStopped(reason: reason)
        }
        restoreQuickHideHeight()
        if shouldNotifyStopped {
            KeepAliveNotificationTester.schedulePiPStoppedNotification(mode: stoppedMode, reason: reason)
        }
        updateContinuousDiagnosticsForStableVideoCall(reason: "PiP失效")
        ProcessTerminationDiagnostics.recordCheckpoint(reason: "PiP失效：\(reason)")
        AppDebugLogger.log("Own PiP invalidated: \(reason)")
    }

    private func validateOwnPiPState(reason: String) {
        guard isOwnPiPConfirmedActive, !isStoppingPiP, !isPiPTransitioning,
              pipController?.isPictureInPictureActive != true else { return }
        guard pipController?.isPictureInPictureSuspended != true else {
            AppDebugLogger.logRuntime("\(reason)：本App悬浮窗由系统挂起，保留会话等待恢复")
            return
        }
        handleOwnPiPInvalidated(reason: "\(reason)：系统未报告本App悬浮窗活跃或挂起，未确认停止原因")
        updateDiagnosticsPiPState()
        updateHomeView()
    }

    private var isPlayerReadyForPiP: Bool {
        guard requiresPlayerLayerForPiP else {
            return true
        }
        guard
            let player = playerLayer?.player,
            let item = player.currentItem,
            item.status == .readyToPlay
        else {
            return false
        }
        return player.status != .failed
    }

    private var requiresPlayerLayerForPiP: Bool {
        if shouldUsePlayerLayerPiPCompatibility {
            return true
        }
        if #available(iOS 15.0, *) {
            return false
        }
        return true
    }

    private var shouldPrepareBackingPlayerForPlayback: Bool {
        // BETA4_ANCHOR_BILIBILI_DANMAKU_FIX:
        // 回归 beta3：iOS 15+ VideoCall contentSource 不额外准备 PlayerLayer backing player。
        return requiresPlayerLayerForPiP
    }

    private struct BackingVideoSpec: Equatable {
        let size: CGSize
        let text: String
        let longVideo: Bool
        var filename: String {
            let kind = longVideo ? "pip-playerlayer-long-h264" : "pip-static-h264-clear"
            let language = text.isEmpty ? "blank" : (text == "Floating window running" ? "en" : "zh")
            return "\(kind)-atomic-v1-\(Int(size.width))x\(Int(size.height))-\(language).mov"
        }
    }

    private var backingVideoSpec: BackingVideoSpec {
        let scale = max(UIScreen.main.scale, 1)
        let size = CGSize(width: evenVideoDimension(max(currentPiPSize.width * scale, 2)),
                          height: evenVideoDimension(max(currentPiPSize.height * scale, 2)))
        let long = shouldUsePlayerLayerPiPCompatibility && pipEngineRoute != .videoCall
        return BackingVideoSpec(size: size,
                                text: !long && shouldRenderClockMode ? "" : L10n.text("悬浮窗运行中", "Floating window running"),
                                longVideo: long)
    }

    private func cancelBackingVideoJob() {
        backingVideoJob?.cancel()
        backingVideoJob = nil
        pendingVideoSpec = nil
        onBackingVideoReady = nil
    }

    private func deferBackingVideoStartIfNeeded(resume: @escaping () -> Void) -> Bool {
        guard shouldPrepareBackingPlayerForPlayback, pipController == nil,
              preparedBackingVideo?.spec != backingVideoSpec else { return false }
        prepareBackingVideo(backingVideoSpec) { [weak self] in
            guard let self, self.pipController == nil, !self.isPiPTransitioning,
                  UIApplication.shared.applicationState != .background else { return }
            resume()
        }
        return true
    }

    private func prepareBackingVideo(_ spec: BackingVideoSpec, onReady: @escaping () -> Void) {
        if preparedBackingVideo?.spec == spec {
            cancelBackingVideoJob()
            onReady()
            return
        }
        if pendingVideoSpec == spec {
            onBackingVideoReady = onReady
            return
        }
        cancelBackingVideoJob()
        let job = BlockOperation()
        pendingVideoSpec = spec
        backingVideoJob = job
        onBackingVideoReady = onReady
        job.addExecutionBlock { [weak self, weak job] in
            guard let job, !job.isCancelled else { return }
            let result = Result { () -> GeneratedPiPVideoCache.Lease in
                let url = GeneratedPiPVideoCache.videoURL(named: spec.filename)
                try PlaceholderVideoFactory.prepare(at: url, size: spec.size, text: spec.text,
                                                    longVideo: spec.longVideo, cancelled: { job.isCancelled })
                let lease = GeneratedPiPVideoCache.Lease(url)
                GeneratedPiPVideoCache.trim(excluding: [url])
                return lease
            }
            DispatchQueue.main.async { [weak self, weak job] in
                guard let self, let job, self.backingVideoJob === job, !job.isCancelled else { return }
                let completion = self.onBackingVideoReady
                self.backingVideoJob = nil
                self.pendingVideoSpec = nil
                self.onBackingVideoReady = nil
                guard self.shouldPrepareBackingPlayerForPlayback else { return }
                if self.backingVideoSpec != spec {
                    if let completion { self.prepareBackingVideo(self.backingVideoSpec, onReady: completion) }
                    return
                }
                switch result {
                case .success(let lease):
                    self.preparedBackingVideo = (spec, lease)
                    completion?()
                case .failure(let error):
                    AppDebugLogger.logRuntime("PlayerLayer video unavailable: \((error as NSError).domain) \((error as NSError).code)")
                    if self.pipController == nil, self.viewIfLoaded?.window != nil, self.presentedViewController == nil {
                        self.showMessage(L10n.text("未能生成悬浮窗视频，请重试。", "Could not prepare the PiP video. Please try again."))
                    }
                }
            }
        }
        GeneratedPiPVideoCache.queue.async { job.start() }
    }

    private func makePlayerItem() -> AVPlayerItem? {
        guard let ready = preparedBackingVideo, ready.spec == backingVideoSpec else { return nil }
        playingVideoLease = ready.lease
        let item = AVPlayerItem(url: ready.lease.url)
        playerClock = nil
        playerClockVisible = false
        guard hasPlayerClock else { return item }
        let clock = PlayerClockFeed()
        if let composition = ReferenceStyleTimeVideoComposition.make(
            asset: item.asset, renderSize: ready.spec.size, clock: clock
        ) {
            playerClock = clock
            updatePlayerClock()
            item.videoComposition = composition
        } else {
            AppDebugLogger.logCritical("PlayerLayer readout unavailable; using the original backing video")
        }
        return item
    }

    private func makeReferenceIPAPresetPlayerItem() -> AVPlayerItem? {
        guard let preset = referenceIPAPreset(for: currentPiPSize),
              let url = Bundle.main.url(forResource: preset.resourceName, withExtension: "mov") else {
            AppDebugLogger.log("Reference IPA route missing preset for size=\(formatSize(currentPiPSize)); fallback generated video")
            return nil
        }

        let sourceAsset = AVAsset(url: url)
        guard let timelineAsset = makeReferenceIPATimelineAsset(from: sourceAsset) else {
            AppDebugLogger.log("Reference IPA route uses direct asset: \(preset.resourceName)")
            return AVPlayerItem(asset: sourceAsset)
        }

        let item = AVPlayerItem(asset: timelineAsset)
        let videoComposition = AVMutableVideoComposition(propertiesOf: timelineAsset)
        videoComposition.frameDuration = CMTime(value: 1, timescale: 30)
        item.videoComposition = videoComposition
        item.audioMix = mutedAudioMix(for: timelineAsset)
        item.preferredForwardBufferDuration = 0
        AppDebugLogger.log("Reference IPA route uses \(preset.resourceName), target=\(formatSize(currentPiPSize)), duration=\(String(format: "%.1f", referenceIPATimelineDuration.seconds))s")
        return item
    }

    private func makeReferenceIPAPurePlayerItem() -> AVPlayerItem? {
        guard let preset = referenceIPAPreset(for: currentPiPSize),
              let url = Bundle.main.url(forResource: preset.resourceName, withExtension: "mov") else {
            AppDebugLogger.log("Reference pure route missing preset for size=\(formatSize(currentPiPSize))")
            return nil
        }

        let sourceAsset = AVAsset(url: url)
        guard let timelineAsset = makeReferenceIPATimelineAsset(from: sourceAsset) else {
            AppDebugLogger.log("Reference pure route failed to build repeated timeline: \(preset.resourceName)")
            return nil
        }
        let item = AVPlayerItem(asset: timelineAsset)
        if let videoComposition = ReferenceStyleTimeVideoComposition.make(
            asset: timelineAsset,
            renderSize: referenceRenderSize(for: timelineAsset),
            duration: referenceIPATimelineDuration
        ) {
            item.videoComposition = videoComposition
        }
        item.preferredForwardBufferDuration = 0
        AppDebugLogger.log("Reference pure route uses repeated \(preset.resourceName), target=\(formatSize(currentPiPSize)), render=\(formatSize(referenceRenderSize(for: timelineAsset))), duration=\(String(format: "%.1f", referenceIPATimelineDuration.seconds))s")
        return item
    }

    private func referenceIPAPreset(for size: CGSize) -> ReferenceIPAVideoPreset? {
        guard !referenceIPAVideoPresets.isEmpty else { return nil }
        let targetAspectRatio = max(size.width, 1) / max(size.height, 1)
        return referenceIPAVideoPresets.min { lhs, rhs in
            abs(log(Double(lhs.aspectRatio / targetAspectRatio))) < abs(log(Double(rhs.aspectRatio / targetAspectRatio)))
        }
    }

    private func makeReferenceIPATimelineAsset(from sourceAsset: AVAsset) -> AVMutableComposition? {
        guard let sourceTrack = sourceAsset.tracks(withMediaType: .video).first else { return nil }
        let sourceDuration = sourceAsset.duration.seconds > 0
            ? sourceAsset.duration
            : CMTime(value: 1, timescale: 10)
        let composition = AVMutableComposition()
        guard let compositionTrack = composition.addMutableTrack(
            withMediaType: .video,
            preferredTrackID: kCMPersistentTrackID_Invalid
        ) else {
            return nil
        }

        do {
            var insertionTime = CMTime.zero
            while CMTimeCompare(insertionTime, referenceIPATimelineDuration) < 0 {
                let remaining = CMTimeSubtract(referenceIPATimelineDuration, insertionTime)
                let insertDuration = CMTimeMinimum(sourceDuration, remaining)
                try compositionTrack.insertTimeRange(
                    CMTimeRange(start: .zero, duration: insertDuration),
                    of: sourceTrack,
                    at: insertionTime
                )
                insertionTime = CMTimeAdd(insertionTime, insertDuration)
            }
            compositionTrack.preferredTransform = sourceTrack.preferredTransform
            return composition
        } catch {
            AppDebugLogger.log("Reference IPA timeline failed: \(error.localizedDescription)")
            return nil
        }
    }

    private func mutedAudioMix(for asset: AVAsset) -> AVAudioMix? {
        let parameters = asset.tracks(withMediaType: .audio).map { track -> AVMutableAudioMixInputParameters in
            let inputParameters = AVMutableAudioMixInputParameters(track: track)
            inputParameters.setVolume(0, at: .zero)
            return inputParameters
        }
        guard !parameters.isEmpty else { return nil }
        let audioMix = AVMutableAudioMix()
        audioMix.inputParameters = parameters
        return audioMix
    }

    private func playerLayerReferenceVideoURL() -> URL? {
        Bundle.main.url(forResource: "pip_reference_10_1", withExtension: "mov")
            ?? Bundle.main.url(forResource: "playerlayer_video_noaudio", withExtension: "mp4")
            ?? Bundle.main.url(forResource: "vertical_video", withExtension: "mp4")
    }

    private func referenceRenderSize(for asset: AVAsset) -> CGSize {
        guard let track = asset.tracks(withMediaType: .video).first else {
            let scale = max(UIScreen.main.scale, 1)
            return CGSize(
                width: evenVideoDimension(max(currentPiPSize.width * scale, 2)),
                height: evenVideoDimension(max(currentPiPSize.height * scale, 2))
            )
        }
        let transformedSize = track.naturalSize.applying(track.preferredTransform)
        return CGSize(
            width: evenVideoDimension(max(abs(transformedSize.width), 2)),
            height: evenVideoDimension(max(abs(transformedSize.height), 2))
        )
    }


    private func evenVideoDimension(_ value: CGFloat) -> CGFloat {
        max(2, ceil(value / 2) * 2)
    }

    private func evenVideoDimensionFloor(_ value: CGFloat) -> CGFloat {
        max(2, floor(value / 2) * 2)
    }

    private func beginBackgroundTaskIfNeeded() {
        endBackgroundTask()
        backgroundTask = UIApplication.shared.beginBackgroundTask(withName: "PiPKeepAlive") { [weak self] in
            self?.endBackgroundTask()
        }
    }

    private func endBackgroundTask() {
        guard backgroundTask != .invalid else { return }
        UIApplication.shared.endBackgroundTask(backgroundTask)
        backgroundTask = .invalid
    }

    @objc private func refreshDetectionMode() {
        let off = !DemoFrameRatePreference.isHighRefreshEnabled
        guard detectionOnly != off else { return }
        detectionOnly = off
        clockOverlayView?.resetReadings()
        stopClockTimer()
        stopNativeContentRefresh()
        if off {
            stopPlayerLayerActivityDisplayLink(reason: "检测模式")
            updateDetectionObserver()
        } else {
            updateVisibilityDrivenContentRefresh(reason: "detection disabled")
            if shouldRenderClockMode { startClockTimerIfNeeded() }
            startPlayerLayerActivityDisplayLinkIfNeeded(reason: "恢复刷新请求")
        }
        AppDebugLogger.logRuntime("Detection mode=\(off), session=\(pipRuntimeStartedAt != nil), contentDriver=\(nativeContentDisplayLink != nil)")
    }

    private var canObserveDetection: Bool {
        #if SELF_ISLAND
        if islandRateTier != nil { return detectionOnly && !visibilityProtectedDataUnavailable && !isStoppingPiP }
        #endif
        return detectionOnly && canObserveClock
    }

    private var canObserveClock: Bool {
        wantsPiPActive && !isStoppingPiP && (shouldRenderClockMode || playerClockVisible)
            && clockOverlayView != nil && !visibilityProtectedDataUnavailable
            && observedStashedOrUnderLock != true && !isPiPSuspendedAtSide
            && pipController?.isPictureInPictureActive == true
    }

    private func updateDetectionObserver() {
        hiddenReferenceRenderView?.stop()
        guard canObserveDetection, UIApplication.shared.applicationState == .background else {
            stopDetectionObserver()
            return
        }
        guard detectionObserver == nil else { return }
        // Match the store sampler's adaptive range without the separate high-rate driver.
        let observer = CADisplayLink(target: nativeContentTarget, selector: #selector(NativeContentTarget.sample(_:)))
        let maximum = Float(UIScreen.main.maximumFramesPerSecond)
        if #available(iOS 15.0, *), maximum > 60 {
            observer.preferredFrameRateRange = CAFrameRateRange(minimum: 30, maximum: maximum, preferred: 0)
        }
        observer.add(to: .main, forMode: .common)
        detectionObserver = observer
        AppDebugLogger.logRuntime("Detection: background adaptive observer, max=\(maximum), no preferred tier, no forced redraw")
    }

    private func stopDetectionObserver() {
        detectionObserver?.invalidate()
        detectionObserver = nil
        lastDetectionTick = 0
    }

    func observeRefreshDriver(_ link: CADisplayLink) {
        if playerClock != nil {
            if playerClockVisible, UIApplication.shared.applicationState == .active, detectionObserver == nil {
                sampleDetection(link)
            }
            return
        }
        #if SELF_ISLAND
        if islandRateTier != nil, !detectionOnly { observeIslandRate(link) }
        #endif
        guard detectionOnly, detectionObserver == nil, pipRuntimeStartedAt != nil else { return }
        sampleDetection(link)
    }

    private func sampleDetection(_ link: CADisplayLink) {
        #if SELF_ISLAND
        if islandRateTier != nil { observeIslandRate(link) }
        #endif
        if detectionOnly { checkWidgetRecovery(frameTime: link.timestamp) }
        guard canObserveClock, let clockOverlayView else {
            if link === detectionObserver && !canObserveDetection { stopDetectionObserver() }
            return
        }
        let background = link === detectionObserver || UIApplication.shared.applicationState == .background
        let tierChanged = clockOverlayView.observe(link, background: background)
        if let playerClock {
            guard tierChanged || link.timestamp - lastDetectionTick >= 0.25 else { return }
            lastDetectionTick = link.timestamp
            let hz = clockOverlayView.currentHz
            let source = link === playerLayerActivityDisplayLink ? "adaptive-player" :
                (link === detectionObserver ? "adaptive-detection" : "foreground")
            if let hz, source != playerClockSource {
                playerClockSource = source
                AppDebugLogger.logRuntime("PlayerLayer readout: source=\(source), sampled=\(hz) Hz")
            }
            playerClock.publish(hz: hz, traffic: clockOverlayView.updateTraffic(), timestamp: link.timestamp)
            return
        }
        let interval = isContentExtremeModeEnabled ? 1.0 : 0.1
        // A confirmed tier change must not wait for the next clock or traffic tick.
        guard tierChanged || link.timestamp - lastDetectionTick >= interval - 0.001 else { return }
        lastDetectionTick = link.timestamp
        if shouldPreviewPiPHeightLive { clockOverlayView.render(at: Date()) }
        clockOverlayView.logDetectionWindow(at: link.timestamp)
    }

    private func updateNativeContentRefresh() {
        if detectionOnly {
            updateDetectionObserver()
            return
        }
        #if PIP_REFRESH_COMPARISON
        defer {
            if presentedViewController is PiPRefreshComparisonViewController {
                NotificationCenter.default.post(name: PiPRefreshComparisonRuntime.didChangeNotification, object: nil)
            }
        }
        #endif
        if usesLegacyTrialContent {
            stopNativeContentRefresh()
            let shouldRenderLegacy = shouldRunPiPContentUpdates && wantsPiPActive && !isStoppingPiP
                && !shouldPauseContentRefreshForVisibilityTrial
            if shouldRenderClockMode, shouldRenderLegacy {
                if clockRenderTimer == nil { startClockTimerIfNeeded() }
            } else {
                if clockRenderTimer != nil { stopClockTimer() }
            }
            return
        }
        guard usesIOS15NativeContentRefresh,
              !shouldPauseContentRefreshForVisibilityTrial,
              wantsPiPActive, !isStoppingPiP,
              pipController?.isPictureInPictureActive == true,
              customView != nil else {
            stopNativeContentRefresh()
            return
        }
        // The original host stays in place; text/clock visibility never owns this link.
        stopClockTimer()
        if let link = nativeContentDisplayLink {
            PiPRefreshRequestTrial.configureContent(link, maximumFPS: UIScreen.main.maximumFramesPerSecond)
            return
        }
        let link = CADisplayLink(target: nativeContentTarget, selector: #selector(NativeContentTarget.tick(_:)))
        PiPRefreshRequestTrial.configureContent(link, maximumFPS: UIScreen.main.maximumFramesPerSecond)
        link.add(to: .main, forMode: .common)
        nativeContentDisplayLink = link
        nativeContentLastLogTimestamp = nil
        nativeContentTickCount = 0
        AppDebugLogger.logCritical("Native content refresh started: preferredFPS=\(link.preferredFramesPerSecond), range=\(link.preferredFrameRateRange), originalHost=true; \(PiPRefreshRequestTrial.summary); coexistence negotiated separately; actual rendering, global refresh and coexistence require device verification")
    }

    private func stopNativeContentRefresh() {
        stopDetectionObserver()
        let hadLink = nativeContentDisplayLink != nil
        nativeContentDisplayLink?.invalidate()
        nativeContentDisplayLink = nil
        nativeContentLastLogTimestamp = nil
        nativeContentTickCount = 0
        if hadLink { AppDebugLogger.log("iOS15 native content refresh stopped") }
    }

    private func updateNativeContent(_ link: CADisplayLink) {
        guard link === nativeContentDisplayLink, !detectionOnly else { return }
        guard usesIOS15NativeContentRefresh, !shouldPauseContentRefreshForVisibilityTrial, wantsPiPActive, !isStoppingPiP,
              pipController?.isPictureInPictureActive == true, let customView else {
            stopNativeContentRefresh()
            return
        }
        checkWidgetRecovery(frameTime: link.timestamp)
        customView.setNeedsDisplay()
        customView.layer.setNeedsDisplay()
        if !isPiPVisuallyHidden, !isPiPSuspendedAtSide {
            if shouldRenderClockMode {
                renderInlineClock()
                clockOverlayView?.setNeedsDisplay()
            } else {
                textView?.setNeedsDisplay()
            }
        }
        nativeContentTickCount += 1
        if nativeContentLastLogTimestamp == nil || link.timestamp - (nativeContentLastLogTimestamp ?? 0) >= 10 {
            AppDebugLogger.log("iOS15 native content refresh: ticks=\(nativeContentTickCount), preferredFPS=\(link.preferredFramesPerSecond), host=\(customView.bounds.size), attached=\(customView.window != nil), hidden=\(isPiPVisuallyHidden), suspended=\(isPiPSuspendedAtSide); callbacks do not prove rendered frames or global120")
            nativeContentLastLogTimestamp = link.timestamp
            nativeContentTickCount = 0
        }
    }

    private func updatePlayerClock() {
        guard let playerClock else { return }
        let style = ClockStyle.saved.displayed(saver: false)
        let visible = hasPlayerClock && wantsPiPActive && !isStoppingPiP && clampedPiPHeight >= 12
            && !visibilityProtectedDataUnavailable && !isPiPSuspendedAtSide
        if visible != playerClockVisible {
            clockOverlayView?.resetReadings()
            playerClockSource = nil
            lastDetectionTick = 0
            AppDebugLogger.logRuntime("PlayerLayer readout: visible=\(visible), height=\(clampedPiPHeight)")
        }
        playerClockVisible = visible
        clockOverlayView?.configure(height: clampedPiPHeight, hidden: !visible, style: style, saver: false)
        playerClock.configure(style: style, height: clampedPiPHeight, visible: visible)
        if let link = playerLayerActivityDisplayLink { configurePlayerClockDriver(link) }
    }

    private func configurePlayerClockDriver(_ link: CADisplayLink) {
        // The movie's 30 fps cadence is not a screen measurement. Reuse its existing
        // maintenance link adaptively only when the foreground driver is unavailable.
        if playerClockVisible, UIApplication.shared.applicationState == .background {
            let maximum = Float(UIScreen.main.maximumFramesPerSecond)
            link.preferredFrameRateRange = CAFrameRateRange(minimum: min(30, maximum), maximum: maximum, preferred: 0)
        } else {
            link.preferredFramesPerSecond = 30
        }
    }

    private func startPlayerLayerActivityDisplayLinkIfNeeded(reason: String) {
        guard !detectionOnly else { return }
        guard shouldUsePlayerLayerPiPCompatibility else { return }
        guard FrameRatePreference.isHighRefreshEnabled else {
            stopPlayerLayerActivityDisplayLink(reason: "强制120关闭")
            return
        }
        guard pipController?.isPictureInPictureActive == true || isPiPTransitioning else { return }
        guard playerLayerActivityDisplayLink == nil else { return }

        let displayLink = CADisplayLink(target: self, selector: #selector(stepPlayerLayerActivityDriver(_:)))
        configurePlayerClockDriver(displayLink)
        displayLink.add(to: .main, forMode: .default)
        playerLayerActivityDisplayLink = displayLink
        lastPlayerLayerActivityNudgeAt = 0
        AppDebugLogger.log("PlayerLayer original-style activity displayLink started: \(reason)")
    }

    private func stopPlayerLayerActivityDisplayLink(reason: String) {
        let hadDisplayLink = playerLayerActivityDisplayLink != nil
        playerLayerActivityDisplayLink?.invalidate()
        playerLayerActivityDisplayLink = nil
        lastPlayerLayerActivityNudgeAt = 0
        if hadDisplayLink {
            AppDebugLogger.log("PlayerLayer original-style activity displayLink stopped: \(reason)")
        }
    }

    @objc private func stepPlayerLayerActivityDriver(_ displayLink: CADisplayLink) {
        guard shouldUsePlayerLayerPiPCompatibility,
              FrameRatePreference.isHighRefreshEnabled,
              pipController?.isPictureInPictureActive == true,
              wantsPiPActive
        else {
            stopPlayerLayerActivityDisplayLink(reason: "状态变化")
            return
        }

        if playerClockVisible, UIApplication.shared.applicationState == .background {
            sampleDetection(displayLink)
        }
        guard displayLink.timestamp - lastPlayerLayerActivityNudgeAt >= 1.0 else { return }
        lastPlayerLayerActivityNudgeAt = displayLink.timestamp
        guard let player = playerLayer?.player else { return }
        if player.timeControlStatus != .playing {
            player.play()
            scheduleTransientPlayerLayerPiPAudioRelease(reason: "PlayerLayer原作者式活性驱动恢复播放")
        }
    }

    private func startClockTimerIfNeeded() {
        if detectionOnly { updateDetectionObserver(); return }
        guard !shouldPauseContentRefreshForVisibilityTrial else {
            stopClockTimer()
            return
        }
        if usesIOS15NativeContentRefresh, !usesLegacyTrialContent {
            updateNativeContentRefresh()
            return
        }
        guard !shouldUsePlayerLayerPiPCompatibility || shouldAttachCustomViewInPlayerLayerPiP else { return }
        let shouldRun = isContentExtremeModeEnabled ? shouldRunLowCostPiPContentUpdates : shouldRunPiPContentUpdates
        guard isClockModeEnabled, shouldRun else {
            stopClockTimer()
            return
        }
        stopClockTimer()
        renderInlineClock()
        let interval = isContentExtremeModeEnabled ? 1.0 : 0.1
        let timer = Timer(timeInterval: interval, target: self, selector: #selector(updateClockLabel), userInfo: nil, repeats: true)
        timer.tolerance = interval * 0.05
        RunLoop.main.add(timer, forMode: .common)
        clockRenderTimer = timer
    }

    private func stopClockTimer() {
        stopDetectionObserver()
        clockRenderTimer?.invalidate()
        clockRenderTimer = nil
        lastClockRenderTick = -1
    }

    @objc private func handleFrameRatePreferenceDidChange() {
        if !FrameRatePreference.isHighRefreshEnabled {
            stopPlayerLayerActivityDisplayLink(reason: "强制120关闭")
            playerLayer?.player?.pause()
            resetPlayerLayerTransientStateForHighRefreshOff(reason: "强制120开关关闭")
        }
    }

    @objc private func handlePiPContentTap(_ gesture: UITapGestureRecognizer) {
        guard gesture.state == .ended else { return }
        guard pipController?.isPictureInPictureActive == true else { return }
        DiagnosticsRuntimeState.recordUserAction("点击悬浮窗内容关闭PiP")
        AppDebugLogger.log("PiP content tapped, stop requested")
        closePiPFromFloatingContent(reason: "点击悬浮窗内容")
    }

    @objc private func handlePiPDirectCloseTap(_ gesture: UITapGestureRecognizer) {
        guard gesture.state == .ended else { return }
        guard pipController?.isPictureInPictureActive == true else { return }
        DiagnosticsRuntimeState.recordUserAction("点击透明悬浮窗关闭层")
        AppDebugLogger.log("PiP direct close gesture tapped")
        closePiPFromFloatingContent(reason: "透明关闭层")
    }

    private func closePiPFromFloatingContent(reason: String) {
        isClosingPiPFromCustomContentTap = true
        wantsPiPActive = false
        updatePiPAutomaticStartPolicy()
        stopPiPSmoothly()
    }

    @objc private func updateClockLabel() {
        checkWidgetRecovery(frameTime: CACurrentMediaTime())
        let shouldRun = isContentExtremeModeEnabled ? shouldRunLowCostPiPContentUpdates : shouldRunPiPContentUpdates
        guard shouldRenderClockMode, shouldRun else {
            stopClockTimer()
            return
        }
        renderInlineClock()
    }

    override func observeValue(forKeyPath keyPath: String?, of object: Any?, change: [NSKeyValueChangeKey : Any]?, context: UnsafeMutableRawPointer?) {
        if keyPath == "isPictureInPictureSuspended" {
            guard let observed = object as? AVPictureInPictureController else { return }
            DispatchQueue.main.async { [weak self, weak observed] in
                guard let self, let observed, observed === self.pipController else { return }
                let isSuspended = observed.isPictureInPictureSuspended
                #if SELF_ISLAND
                if #available(iOS 16.1, *) { SelfIsland.shared.suspensionChanged() }
                if !isSuspended { self.scheduleIslandHandoff() }
                #endif
                self.logPiPControlsTrace(isSuspended ? "suspended" : "suspension cleared")
                if isSuspended {
                    self.cancelWidgetRetry()
                    self.publishCurrentWidget()
                } else {
                    self.publishCurrentWidget(recoveryReason: self.widgetRecovery.pendingUnlock ? "unlock" : "resumed")
                    self.samplePiPControls("resumed")
                    self.repairControlsAfterTransition("resumed")
                }
                self.logPiPCompetitionProbe("suspended changed to \(isSuspended)")
                AppDebugLogger.log("PiP suspend state changed: \(isSuspended), height=\(self.formattedHeight(self.clampedPiPHeight)), clock=\(self.shouldRenderClockMode)")
                if self.shouldUsePlayerLayerPiPCompatibility {
                    if self.playerClock != nil { self.updateVisibilityDrivenContentRefresh(reason: "PlayerLayer suspension") }
                    self.updateDiagnosticsPiPState()
                    return
                }
                defer { self.updateVisibilityDrivenContentRefresh(reason: "public suspension changed") }
                if isSuspended {
                    self.clockOverlayView?.resetReadings()
                    self.stopClockTimer()
                    self.updateBackingPlayerPlaybackForCurrentMode()
                    self.recoverPlayerLayerPipelineIfNeeded(reason: "PiP侧边吸附")
                    self.releaseMediaAudioSessionForPiPOnly(reason: "侧边吸附静默")
                    // Auto-hide on dock is temporarily disabled.
                } else {
                    if self.shouldRenderClockMode {
                        self.startClockTimerIfNeeded()
                    }
                    self.updateBackingPlayerPlaybackForCurrentMode()
                    self.recoverPlayerLayerPipelineIfNeeded(reason: "PiP离开侧边吸附")
                }
                self.updateDiagnosticsPiPState()
            }
        }
    }

    private func hidePiPForCurrentSuspendedStateIfNeeded(reason: String) {
        // Auto-hide on dock is temporarily disabled.
    }

    private func hidePiPForDockedStateIfNeeded(reason: String) {
        // Auto-hide on dock is temporarily disabled.
    }

    private func hidePiPForDockedState(reason: String) {
        guard pipController?.isPictureInPictureActive == true else { return }
        guard clampedPiPHeight > currentMinimumPiPHeight + 0.01 else { return }

        AppDebugLogger.log("Auto hide PiP when docked: \(reason), target=\(formattedHeight(currentMinimumPiPHeight))")
        DiagnosticsRuntimeState.recordUserAction("吸附后自动隐藏悬浮窗")
        commitPiPHeight(currentMinimumPiPHeight)
    }

    private func renderInlineClock(fallback: CADisplayLink? = nil) {
        guard let clockOverlayView, shouldRenderClockMode, !isPiPSuspendedAtSide,
              observedStashedOrUnderLock != true, !visibilityProtectedDataUnavailable else { return }
        let wholeSeconds = isContentExtremeModeEnabled
        let driver = (tabBarController as? MainTabBarController)?.refreshDisplayLink
        let now = Date()
        let tick = Int(now.timeIntervalSince1970 * (wholeSeconds ? 1 : 10))
        if !wholeSeconds || lastClockRenderTick != tick,
           let link = driver ?? fallback ?? nativeContentDisplayLink {
            _ = clockOverlayView.observe(link)
        }
        guard lastClockRenderTick != tick else { return }
        lastClockRenderTick = tick
        if shouldPreviewPiPHeightLive { clockOverlayView.render(at: now) }
    }

    private func startPiPSmoothly(preservingMinimumHeight: Bool = false) {
        guard pipController != nil else {
            isPiPActiveForUI = false
            return
        }
        if shouldUsePlayerLayerPiPCompatibility {
            startLegacyPlayerLayerPiP()
            return
        }

        guard !isPiPTransitioning else {
            isPiPActiveForUI = pipController.isPictureInPictureActive
            return
        }
        // Shortcut and legacy retries can bypass the home screen's preparation check.
        if needsFreshNativeController, !preparePiPInfrastructureIfNeeded() {
            resetPiPStartStateAfterFailure()
            return
        }
        if usesIOS15NativeContentRefresh {
            let reuse = lastStartedGeneration == pipControllerGeneration
            AppDebugLogger.logRuntime("PiP controller start: generation=\(pipControllerGeneration), reused=\(reuse)")
            lastStartedGeneration = pipControllerGeneration
        }
        if !didRetryLegacyPiPStart { legacyRetryHeight = nil }
        if preservingMinimumHeight && clampedPiPHeight != currentMinimumPiPHeight {
            commitPiPHeight(currentMinimumPiPHeight)
        } else if !preservingMinimumHeight && !didRetryLegacyPiPStart {
            applyNormalStartHeightIfNeeded()
        }
        if isPiPVisuallyHidden, let content = videoCallContentController {
            content.preferredContentSize = currentPiPSize
            content.view.frame = CGRect(origin: .zero, size: currentPiPSize)
        }
        beginPiPTransition(expectedActive: true, reason: "start smooth")
        isStoppingPiP = false
        AppDebugLogger.log("Start PiP smoothly, legacy=\(needsLegacyPiPCompatibility), size=\(currentPiPSize)")
        prepareCustomViewForPiPStart()
        restorePiPVisualSurfaces()
        showPiPContentForOpening()
        prepareSourceLayerForPiP()
        keepPlaybackAlive()
        if needsLegacyPiPCompatibility {
            schedulePiPStartTimeout()
        }
        requestPiPStartWhenReady()
    }

    private func startLegacyPlayerLayerPiP() {
        guard pipController != nil else {
            isPiPActiveForUI = false
            return
        }
        guard !isPiPTransitioning else {
            isPiPActiveForUI = pipController.isPictureInPictureActive
            return
        }
        captureWindowsBeforePiPStart()
        beginPiPTransition(expectedActive: true, reason: "start legacy")
        isStoppingPiP = false
        prepareCustomViewForPiPStart()
        restorePiPVisualSurfaces()
        showPiPContentForOpening()
        prepareSourceLayerForPiP()
        primePlayerLayerPiPStartIfNeeded(reason: "PlayerLayer PiP开始启动")
        schedulePiPStartTimeout()
        requestLegacyPlayerLayerPiPStartWhenReady()
    }

    private func requestLegacyPlayerLayerPiPStartWhenReady(attempt: Int = 0) {
        pendingPiPStartWorkItem?.cancel()
        let workItem = DispatchWorkItem { [weak self] in
            guard
                let self,
                self.isPiPTransitioning,
                let pipController = self.pipController,
                !pipController.isPictureInPictureActive
            else {
                return
            }
            guard self.isPlayerReadyForPiP && pipController.isPictureInPicturePossible else {
                AppDebugLogger.log("Wait PlayerLayer PiP: attempt=\(attempt), possible=\(pipController.isPictureInPicturePossible), playerReady=\(self.isPlayerReadyForPiP)")
                if attempt < self.maximumPiPStartAttempts {
                    _ = self.activatePlayerLayerPiPStartAudioIfNeeded(attempt: attempt)
                    self.requestLegacyPlayerLayerPiPStartWhenReady(attempt: attempt + 1)
                } else {
                    if self.retryPiPStartWithLegacyControlsStyleFallbackIfNeeded(reason: "PlayerLayer PiP暂时不可启动：possible=\(pipController.isPictureInPicturePossible), playerReady=\(self.isPlayerReadyForPiP)") {
                        return
                    }
                    self.resetPiPStartStateAfterFailure()
                    let message = "PlayerLayer PiP暂时不可启动：possible=\(pipController.isPictureInPicturePossible), playerReady=\(self.isPlayerReadyForPiP)"
                    AppDebugLogger.log(message)
                    print(message)
                }
                return
            }
            AppDebugLogger.log("PlayerLayer PiP startPictureInPicture requested at attempt=\(attempt)")
            pipController.startPictureInPicture()
            self.schedulePlayerLayerPiPStartConfirmationRetry(afterStartAttempt: attempt)
        }
        pendingPiPStartWorkItem = workItem
        DispatchQueue.main.asyncAfter(deadline: .now() + piPStartRetryDelay(for: attempt), execute: workItem)
    }

    private func schedulePlayerLayerPiPStartConfirmationRetry(afterStartAttempt attempt: Int) {
        guard shouldUsePlayerLayerPiPCompatibility else { return }
        let workItem = DispatchWorkItem { [weak self] in
            guard
                let self,
                self.shouldUsePlayerLayerPiPCompatibility,
                self.isPiPTransitioning,
                self.wantsPiPActive,
                let pipController = self.pipController,
                !pipController.isPictureInPictureActive
            else {
                return
            }
            guard attempt < self.maximumPiPStartAttempts else {
                if self.retryPiPStartWithLegacyControlsStyleFallbackIfNeeded(reason: "PlayerLayer PiP start ignored and retries exhausted: attempt=\(attempt)") {
                    return
                }
                self.resetPiPStartStateAfterFailure()
                AppDebugLogger.log("PlayerLayer PiP start ignored and retries exhausted: attempt=\(attempt)")
                return
            }
            AppDebugLogger.log("PlayerLayer PiP start request was ignored; retrying, attempt=\(attempt + 1), possible=\(pipController.isPictureInPicturePossible), playerReady=\(self.isPlayerReadyForPiP)")
            self.requestLegacyPlayerLayerPiPStartWhenReady(attempt: attempt + 1)
        }
        pendingPiPStartWorkItem = workItem
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.85, execute: workItem)
    }

    private func applyNormalStartHeightIfNeeded() {
        guard !shouldUsePlayerLayerPiPCompatibility else { return }
        let saved = remembersPiPHeight ? UserDefaults.standard.object(forKey: userDefaultsPiPHeightKey) as? NSNumber : nil
        let target = saved.map { clampedHeight(CGFloat($0.doubleValue)) } ?? (clampedPiPHeight <= 1.01 ? clampedPiPHeight : compactPiPHeight)
        guard clampedPiPHeight != target else { return }
        pipHeight = target
        isCompactPiPStyle = abs(target - compactPiPHeight) < 0.5
        updatePiPSourceGeometry()
        videoCallContentController?.preferredContentSize = currentPiPSize
        reloadPlayerItemIfNeededForCurrentSize()
        configureRunningText()
        updateHomeView()
    }

    private func stopPiPSmoothly() {
        cancelBackingVideoJob()
        guard pipController != nil else {
            isPiPActiveForUI = false
            return
        }
        guard !isPiPTransitioning else {
            pendingPiPStartWorkItem?.cancel()
            finishPiPTransition()
            isPiPActiveForUI = pipController.isPictureInPictureActive
            return
        }
        wantsPiPActive = false
        updatePiPAutomaticStartPolicy()
        beginPiPTransition(expectedActive: false, reason: "stop smooth")
        #if SELF_ISLAND
        resetIslandHandoff()
        #endif
        isStoppingPiP = true
        pendingPiPStartWorkItem?.cancel()
        pipStartTimeoutWorkItem?.cancel()
        stopClockTimer()
        stopPlayerLayerActivityDisplayLink(reason: "手动关闭悬浮窗")
        if shouldUseVideoCallOffscreenCloseAnimation {
            movePiPSourceViewOffscreenForClosing()
        } else {
            hidePiPContentForClosing()
            preparePiPVisualSurfacesForClosing()
            movePiPSourceViewOffscreenForClosing()
        }
        pipController.stopPictureInPicture()
    }

    private func resignForegroundAfterPiPCloseIfNeeded(reason: String) {
        guard shouldResignForegroundAfterPiPClose else { return }
        hideForegroundWindowsForPiPClose(reason: reason)
        let selector = NSSelectorFromString("suspend")
        guard UIApplication.shared.responds(to: selector) else {
            AppDebugLogger.log("PiP close cannot resign foreground: suspend selector unavailable, reason=\(reason)")
            shouldResignForegroundAfterPiPClose = false
            restoreForegroundWindowsHiddenForPiPCloseIfNeeded()
            return
        }

        if UIApplication.shared.applicationState != .background {
            AppDebugLogger.log("PiP close resign foreground immediately: reason=\(reason), state=\(UIApplication.shared.applicationState.rawValue)")
            _ = UIApplication.shared.perform(selector)
        }

        let delays: [TimeInterval] = [0, 0.03, 0.12, 0.3]
        for (index, delay) in delays.enumerated() {
            DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in
                guard let self, self.shouldResignForegroundAfterPiPClose else { return }
                if UIApplication.shared.applicationState != .background {
                    AppDebugLogger.log("PiP close resign foreground: reason=\(reason), delay=\(delay)")
                    _ = UIApplication.shared.perform(selector)
                } else if UIApplication.shared.applicationState == .background {
                    self.shouldResignForegroundAfterPiPClose = false
                }
                if index == delays.indices.last {
                    self.shouldResignForegroundAfterPiPClose = false
                }
            }
        }
    }

    private func hideForegroundWindowsForPiPClose(reason: String) {
        guard windowsHiddenForPiPClose.isEmpty else { return }
        let windows = UIApplication.shared.connectedScenes
            .compactMap { $0 as? UIWindowScene }
            .flatMap(\.windows)
            .filter { !$0.isHidden && $0.alpha > 0.001 }
        guard !windows.isEmpty else { return }
        windowsHiddenForPiPClose = windows.map { ($0, $0.alpha) }
        UIView.performWithoutAnimation {
            windows.forEach { $0.alpha = 0 }
        }
        AppDebugLogger.log("Hide app windows before PiP close foreground restore: reason=\(reason), count=\(windows.count)")
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { [weak self] in
            guard let self, !self.shouldResignForegroundAfterPiPClose else { return }
            self.restoreForegroundWindowsHiddenForPiPCloseIfNeeded()
        }
    }

    private func restoreForegroundWindowsHiddenForPiPCloseIfNeeded() {
        guard !windowsHiddenForPiPClose.isEmpty else { return }
        UIView.performWithoutAnimation {
            windowsHiddenForPiPClose.forEach { item in
                item.window.alpha = item.alpha
            }
        }
        windowsHiddenForPiPClose.removeAll()
        AppDebugLogger.log("Restore app windows hidden for PiP close")
    }

    @discardableResult
    private func triggerSystemPiPCloseControlIfAvailable(reason: String) -> Bool {
        guard pipController?.isPictureInPictureActive == true else { return false }
        let controls = systemPiPControls()
        let diagnostics = controls.map(systemPiPControlDescription).joined(separator: ";")
        let sortedControls = controls.sorted { lhs, rhs in
            let lhsFrame = lhs.convert(lhs.bounds, to: nil)
            let rhsFrame = rhs.convert(rhs.bounds, to: nil)
            if abs(lhsFrame.midY - rhsFrame.midY) > 2 {
                return lhsFrame.midY < rhsFrame.midY
            }
            return lhsFrame.midX < rhsFrame.midX
        }
        guard let control = sortedControls.first(where: isLikelySystemPiPCloseControl) else {
            AppDebugLogger.log("System PiP close control unavailable: reason=\(reason), controls=\(diagnostics)")
            return false
        }

        AppDebugLogger.log("Trigger system PiP close control: reason=\(reason), control=\(systemPiPControlDescription(control))")
        wantsPiPActive = false
        isPiPActiveForUI = false
        updatePiPAutomaticStartPolicy()
        if !control.accessibilityActivate() {
            control.sendActions(for: [.touchUpInside, .primaryActionTriggered])
        }
        return true
    }

    private func systemPiPControls() -> [UIControl] {
        allApplicationWindows()
            .filter { window in
                window !== view.window
                    && !window.isHidden
                    && window.alpha > 0
            }
            .flatMap { window in
                visibleControls(in: window)
            }
            .filter { control in
                control !== customView
                    && control.window !== view.window
                    && isControlOutsideCustomPiPContent(control)
            }
    }

    private func installDirectCloseGestureForSystemPiPControls(reason: String) {
        guard pipController?.isPictureInPictureActive == true else { return }
        guard let host = candidatePiPGestureHostView() else {
            AppDebugLogger.log("Skip install PiP direct close gesture: host unavailable, reason=\(reason), windows=\(windowDiagnosticsForPiPAttach())")
            return
        }
        if pipDirectCloseGestureHost !== host {
            if let gesture = pipDirectCloseTapGesture {
                pipDirectCloseGestureHost?.removeGestureRecognizer(gesture)
            }
            let gesture = UITapGestureRecognizer(target: self, action: #selector(handlePiPDirectCloseTap(_:)))
            gesture.cancelsTouchesInView = true
            gesture.delaysTouchesBegan = false
            gesture.delaysTouchesEnded = false
            host.addGestureRecognizer(gesture)
            pipDirectCloseTapGesture = gesture
            pipDirectCloseGestureHost = host
            AppDebugLogger.log("Install PiP direct close gesture: reason=\(reason), host=\(type(of: host)), bounds=\(host.bounds), window=\(type(of: host.window))")
        }
        updateSystemPiPControlsForDirectClose(reason: reason)
    }

    private func removeDirectCloseGestureForSystemPiPControls() {
        if let gesture = pipDirectCloseTapGesture {
            pipDirectCloseGestureHost?.removeGestureRecognizer(gesture)
        }
        pipDirectCloseTapGesture = nil
        pipDirectCloseGestureHost = nil
    }

    private func candidatePiPGestureHostView() -> UIView? {
        let visibleWindows = allApplicationWindows().filter {
            $0 !== view.window
                && !$0.isHidden
                && $0.alpha > 0
                && $0.bounds.width > 1
                && $0.bounds.height > 1
        }
        if let newWindow = visibleWindows.first(where: { !windowsBeforePiPStart.contains(ObjectIdentifier($0)) }) {
            return newWindow
        }
        return visibleWindows.first
    }

    private func updateSystemPiPControlsForDirectClose(reason: String) {
        let controls = systemPiPControls()
        guard !controls.isEmpty else {
            AppDebugLogger.log("No system PiP controls to adjust: reason=\(reason)")
            return
        }
        for control in controls {
            let frame = control.convert(control.bounds, to: nil)
            let screen = control.window?.screen.bounds ?? UIScreen.main.bounds
            let isLeftCloseArea = frame.minX <= screen.width * 0.40
            control.alpha = 0.01
            control.isHidden = false
            control.isUserInteractionEnabled = isLeftCloseArea
            AppDebugLogger.log("Adjust PiP system control: reason=\(reason), left=\(isLeftCloseArea), control=\(systemPiPControlDescription(control))")
        }
    }

    private func visibleControls(in rootView: UIView) -> [UIControl] {
        var controls: [UIControl] = []
        func visit(_ view: UIView) {
            if let control = view as? UIControl {
                controls.append(control)
            }
            view.subviews.forEach(visit)
        }
        visit(rootView)
        return controls
    }

    private func isControlOutsideCustomPiPContent(_ control: UIControl) -> Bool {
        var current: UIView? = control
        while let view = current {
            if view === customView || view === textView || view === clockOverlayView {
                return false
            }
            current = view.superview
        }
        return true
    }

    private func isLikelySystemPiPCloseControl(_ control: UIControl) -> Bool {
        let text = [
            String(describing: type(of: control)),
            control.accessibilityLabel,
            control.accessibilityIdentifier,
            control.accessibilityHint
        ]
        .compactMap { $0 }
        .joined(separator: " ")
        .lowercased()

        if text.contains("close")
            || text.contains("dismiss")
            || text.contains("stop")
            || text.contains("关闭")
            || text.contains("結束")
            || text.contains("退出")
            || text.contains("xmark") {
            return true
        }

        let frame = control.convert(control.bounds, to: nil)
        let screen = control.window?.screen.bounds ?? UIScreen.main.bounds
        let maxSide = max(frame.width, frame.height)
        let minSide = min(frame.width, frame.height)
        let isSmallButton = maxSide <= 72 && minSide >= 16
        let isNearTopLeft = frame.minY <= screen.height * 0.28
            && frame.minX <= screen.width * 0.40
        return isSmallButton && isNearTopLeft && control.allTargets.count > 0
    }

    private func systemPiPControlDescription(_ control: UIControl) -> String {
        let frame = control.convert(control.bounds, to: nil)
        let label = control.accessibilityLabel ?? "-"
        let identifier = control.accessibilityIdentifier ?? "-"
        return "\(type(of: control)){hidden=\(control.isHidden),alpha=\(String(format: "%.2f", control.alpha)),enabled=\(control.isEnabled),frame=\(formatRect(frame)),label=\(label),id=\(identifier),targets=\(control.allTargets.count)}"
    }

    private var shouldLogIOS15PiPStartup: Bool {
        ProcessInfo.processInfo.operatingSystemVersion.majorVersion == 15
            && !shouldUsePlayerLayerPiPCompatibility
    }

    private func logIOS15PiPStartupCheckpoint(_ event: String,
                                             controller: AVPictureInPictureController?,
                                             attempt: Int? = nil) {
        guard shouldLogIOS15PiPStartup else { return }
        let source = pipSourceView
        let sourceReady = source.map { !$0.bounds.isEmpty && $0.window != nil } ?? false
        let elapsed = pipTransitionStartedAt.map { Date().timeIntervalSince($0) } ?? 0
        let message = "iOS15 PiP startup [\(event)]: route=native-v1.1.0, contentOnly=\(isHiddenReferenceSession), customHostAttached=\(customView?.superview != nil), controlsStyle=\(preferredPiPControlsStyle), attempt=\(attempt.map(String.init) ?? "-")/\(maximumPiPStartAttempts), elapsed=\(String(format: "%.2f", elapsed))s, possible=\(controller?.isPictureInPicturePossible ?? false), active=\(controller?.isPictureInPictureActive ?? false), playerReady=\(isPlayerReadyForPiP), sourceReady=\(sourceReady), sourceBounds=\(source?.bounds ?? .zero), sourceInWindow=\(source?.window != nil), sourceHidden=\(source?.isHidden ?? true), sourceAlpha=\(source?.alpha ?? 0), wants=\(wantsPiPActive), transition=\(isPiPTransitioning), stopping=\(isStoppingPiP), legacyRetried=\(didRetryLegacyPiPStart), appState=\(UIApplication.shared.applicationState.rawValue), startupTimeout=\(piPStartTimeoutDuration)s, watchdog=\(piPTransitionWatchdogDelay)s"
        // Readiness polling stays buffered so logging does not add synchronous disk flushes.
        if attempt != nil {
            AppDebugLogger.log(message)
        } else {
            AppDebugLogger.logCritical(message)
        }
    }

    private func requestPiPStartWhenReady(attempt: Int = 0) {
        pendingPiPStartWorkItem?.cancel()
        let workItem = DispatchWorkItem { [weak self] in
            guard let self else { return }

            self.prepareCustomViewForPiPStart()
            self.restorePiPVisualSurfaces()
            self.showPiPContentForOpening()
            self.prepareSourceLayerForPiP()
            self.keepPlaybackAlive()

            guard let pipSourceView = self.pipSourceView, let pipController = self.pipController else {
                self.resetPiPStartStateAfterFailure()
                return
            }

            // Auto Layout can round a 0.1pt source to zero pixels; do not enlarge the experiment's source.
            let acceptsSubpixelSource = !self.shouldUsePlayerLayerPiPCompatibility && self.clampedPiPHeight <= 1.01
                && pipSourceView.bounds.width > 0
            let sourceReady = (!pipSourceView.bounds.isEmpty || acceptsSubpixelSource)
                && pipSourceView.window != nil
            if self.isPlayerReadyForPiP && sourceReady {
                if let token = self.hiddenReferenceSessionID {
                    PiPHiddenReferenceMode.begin(owner: token)
                }
                let prepared = self.pipCoexistenceExperiment.prepareForStartIfRequested(
                    controller: pipController,
                    isVideoCall: !self.shouldUsePlayerLayerPiPCompatibility
                )
                if self.isHiddenReferenceSession, !prepared {
                    AppDebugLogger.logCritical("Hidden reference beta canceled: private content-type setup unavailable; no fallback to ordinary VideoCall")
                    self.resetPiPStartStateAfterFailure()
                    self.showMessage(L10n.text("当前系统无法准备默认方案，已取消启动。可在更多设置中尝试PlayerLayer兼容方案。", "The default route is unavailable on this system; startup was canceled. Try the PlayerLayer compatibility route in More Settings."))
                    return
                }
            }
            let canStartNow = self.isPlayerReadyForPiP && sourceReady && pipController.isPictureInPicturePossible
            self.logIOS15PiPStartupCheckpoint("readiness", controller: pipController, attempt: attempt)

            if canStartNow {
                self.pendingPiPStartWorkItem = nil
                self.logIOS15PiPStartupCheckpoint("startPictureInPicture requested", controller: pipController)
                pipController.startPictureInPicture()
                return
            }

            if attempt < self.maximumPiPStartAttempts {
                self.requestPiPStartWhenReady(attempt: attempt + 1)
            } else {
                if self.retryPiPStartWithLegacyControlsStyleFallbackIfNeeded(reason: "画中画暂时不可启动：possible=\(pipController.isPictureInPicturePossible), playerReady=\(self.isPlayerReadyForPiP), sourceReady=\(sourceReady)") {
                    return
                }
                if self.retryLegacyPiPStartIfNeeded(reason: "画中画暂时不可启动：possible=\(pipController.isPictureInPicturePossible), playerReady=\(self.isPlayerReadyForPiP), sourceReady=\(sourceReady)") {
                    return
                }
                self.resetPiPStartStateAfterFailure()
                let message = "画中画暂时不可启动：possible=\(pipController.isPictureInPicturePossible), playerReady=\(self.isPlayerReadyForPiP), sourceReady=\(sourceReady)"
                AppDebugLogger.log(message)
                print(message)
            }
        }

        pendingPiPStartWorkItem = workItem
        DispatchQueue.main.asyncAfter(deadline: .now() + piPStartRetryDelay(for: attempt), execute: workItem)
    }

    private var maximumPiPStartAttempts: Int {
        if shouldUsePlayerLayerPiPCompatibility {
            return 36
        }
        guard needsLegacyPiPCompatibility else {
            return 8
        }
        return 36
    }

    private func piPStartRetryDelay(for attempt: Int) -> TimeInterval {
        if shouldUsePlayerLayerPiPCompatibility {
            return attempt == 0 ? 0.18 : 0.15
        }
        guard needsLegacyPiPCompatibility else {
            return attempt == 0 ? 0.02 : 0.12
        }
        if attempt == 0 {
            return 0.05
        }
        return 0.15
    }

    private func schedulePiPStartTimeout() {
        pipStartTimeoutWorkItem?.cancel()
        let workItem = DispatchWorkItem { [weak self] in
            guard
                let self,
                self.isPiPTransitioning,
                let pipController = self.pipController,
                !pipController.isPictureInPictureActive
            else {
                return
            }
            self.logIOS15PiPStartupCheckpoint("startup timeout", controller: pipController)
            self.retireNativeController(reason: "startup timeout")
            if self.retryPiPStartWithLegacyControlsStyleFallbackIfNeeded(reason: "画中画启动超时") {
                return
            }
            if self.retryLegacyPiPStartIfNeeded(reason: "画中画启动超时") {
                return
            }
            self.resetPiPStartStateAfterFailure()
            AppDebugLogger.log("PiP start timeout")
            print("画中画启动超时，已恢复按钮状态")
        }
        pipStartTimeoutWorkItem = workItem
        DispatchQueue.main.asyncAfter(deadline: .now() + piPStartTimeoutDuration, execute: workItem)
    }

    private var piPStartTimeoutDuration: TimeInterval {
        shouldUsePlayerLayerPiPCompatibility ? 8.0 : 8.0
    }

    private func resetPiPStartStateAfterFailure(preservingShortcutRetry: Bool = false) {
        cancelClockCorrection()
        retireNativeController(reason: preservingShortcutRetry ? "shortcut retry" : "startup failure")
        cancelBackingVideoJob()
        if !preservingShortcutRetry {
            shouldHidePiPAfterShortcutStart = false
            cancelShortcutPiPStartRetry()
        }
        endHiddenReferenceDriverSuppression()
        pipCoexistenceExperiment.restore()
        pendingPiPStartWorkItem?.cancel()
        pipStartTimeoutWorkItem?.cancel()
        pipTransitionWatchdogWorkItem?.cancel()
        cancelDelayedPiPHideCountdown(reason: "悬浮窗启动失败")
        pipExpectedActiveBeforeStop = nil
        pendingPiPStartWorkItem = nil
        pipStartTimeoutWorkItem = nil
        hasPrimedPlayerLayerPiPStart = false
        isLegacyPlayerLayerFallbackActive = false
        playerLayerPiPStartAudioMode = .defaultStartupMode
        wantsPiPActive = false
        isOwnPiPConfirmedActive = pipController?.isPictureInPictureActive ?? false
        updatePiPAutomaticStartPolicy()
        detachLegacyCustomViewIfNeeded()
        isPiPActiveForUI = pipController?.isPictureInPictureActive ?? false
        isStoppingPiP = false
        finishPiPTransition()
        if pipController?.isPictureInPictureActive != true {
            finishPiPRuntimeSession()
        }
        if pipController?.isPictureInPictureActive != true {
            BackgroundTaskManager.shared.stopPlay()
            pauseBackingPlayerIfIdle()
            releaseTransientPlayerLayerPiPAudioSession(reason: "PiP启动失败恢复")
            endBackgroundTask()
        }
    }

    private func retryPiPStartWithLegacyControlsStyleFallbackIfNeeded(reason: String) -> Bool {
        guard shouldExperimentWithLegacyPiPControlsStyle2,
              preferredPiPControlsStyle == 2,
              !didFallbackLegacyPiPControlsStyle
        else {
            return false
        }

        didFallbackLegacyPiPControlsStyle = true
        pipControlsStyleOverride = 1
        pendingPiPStartWorkItem?.cancel()
        pipStartTimeoutWorkItem?.cancel()
        pipTransitionWatchdogWorkItem?.cancel()
        pendingPlayerLayerAudioReleaseWorkItem?.cancel()
        pendingPiPStartWorkItem = nil
        pipStartTimeoutWorkItem = nil
        pendingPlayerLayerAudioReleaseWorkItem = nil
        hasPrimedPlayerLayerPiPStart = false
        playerLayerPiPStartAudioMode = .defaultStartupMode

        AppDebugLogger.log("\(reason), iOS15 controlsStyle=2 failed; fallback to controlsStyle=1")
        teardownPiPInfrastructure()
        wantsPiPActive = true
        isPiPActiveForUI = true
        guard preparePiPInfrastructureIfNeeded() else {
            resetPiPStartStateAfterFailure()
            AppDebugLogger.log("PiP controlsStyle fallback prepare failed")
            return true
        }
        updatePiPAutomaticStartPolicy()
        configureRunningText()
        updateHomeView()
        finishPiPTransition()

        let retry = DispatchWorkItem { [weak self] in
            guard
                let self,
                self.isPiPActiveForUI,
                self.pipController?.isPictureInPictureActive != true
            else {
                return
            }
            self.startPiPSmoothly(preservingMinimumHeight: self.shortcutRetryPreservesMinimumHeight)
        }
        pendingPiPStartWorkItem = retry
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.2, execute: retry)
        return true
    }

    private func retryLegacyPiPStartIfNeeded(reason: String) -> Bool {
        guard needsLegacyPiPCompatibility, !shouldUsePlayerLayerPiPCompatibility, !didRetryLegacyPiPStart,
              !shortcutRetryPreservesMinimumHeight else {
            return false
        }
        didRetryLegacyPiPStart = true
        retireNativeController(reason: "legacy retry")
        pendingPiPStartWorkItem?.cancel()
        pipStartTimeoutWorkItem?.cancel()
        pendingPiPStartWorkItem = nil
        pipStartTimeoutWorkItem = nil

        print("\(reason)，低版本兼容模式重试一次")
        AppDebugLogger.log("\(reason), retry legacy compatibility once")
        if clampedPiPHeight <= 1.01 { legacyRetryHeight = clampedPiPHeight }
        pipHeight = compactPiPHeight
        isCompactPiPStyle = true
        updatePiPSourceGeometry()
        videoCallContentController?.preferredContentSize = currentPiPSize
        reloadPlayerItemIfNeededForCurrentSize()
        configureRunningText()
        updateHomeView()

        finishPiPTransition()
        let retry = DispatchWorkItem { [weak self] in
            guard
                let self,
                self.isPiPActiveForUI,
                let pipController = self.pipController,
                !pipController.isPictureInPictureActive
            else {
                return
            }
            self.startPiPSmoothly()
        }
        pendingPiPStartWorkItem = retry
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.2, execute: retry)
        return true
    }

    private func prepareCustomViewForPiPStart() {
        if shouldUsePlayerLayerPiPCompatibility {
            guard shouldAttachCustomViewInPlayerLayerPiP else {
                detachLegacyCustomViewIfNeeded()
                return
            }
            attachCustomViewToPiPWindowIfAvailable(reason: "prepare start")
        } else {
            attachCustomViewToPiPContent()
        }
    }

    private func attachCustomViewToKeyWindow() {
        guard shouldAttachCustomViewInPlayerLayerPiP else { return }
        attachCustomViewToPiPWindowIfAvailable(reason: "legacy fallback")
    }

    private func captureWindowsBeforePiPStart() {
        windowsBeforePiPStart = Set(allApplicationWindows().map { ObjectIdentifier($0) })
    }

    @discardableResult
    private func attachCustomViewToPiPWindowIfAvailable(reason: String) -> Bool {
        guard shouldUsePlayerLayerPiPCompatibility, let customView else { return false }
        guard let hostView = candidatePiPHostViewForCustomView() else {
            AppDebugLogger.log("Skip attach custom view: PiP host unavailable, reason=\(reason), windows=\(windowDiagnosticsForPiPAttach())")
            return false
        }
        if customView.superview !== hostView {
            customView.removeFromSuperview()
            hostView.addSubview(customView)
            AppDebugLogger.log("Attach custom view to PiP host, reason=\(reason), host=\(type(of: hostView)), bounds=\(hostView.bounds), window=\(type(of: hostView.window))")
        }
        updateLegacyCustomViewGeometry()
        hostView.layoutIfNeeded()
        return true
    }

    private func allApplicationWindows() -> [UIWindow] {
        UIApplication.shared.connectedScenes
            .compactMap { $0 as? UIWindowScene }
            .flatMap(\.windows)
    }

    private func candidatePiPHostViewForCustomView() -> UIView? {
        let windows = allApplicationWindows()
        let visibleWindows = windows.filter {
            !$0.isHidden
                && $0.alpha > 0
                && $0.bounds.width > 1
                && $0.bounds.height > 1
        }

        if let currentHost = customView?.superview,
           currentHost !== view,
           currentHost.window !== view.window,
           isSafePiPHostView(currentHost) {
            return currentHost
        }

        let newWindows = visibleWindows.filter { window in
            window !== view.window && !windowsBeforePiPStart.contains(ObjectIdentifier(window))
        }
        if let host = newWindows.compactMap({ safePiPHostView(in: $0) }).first {
            return host
        }

        if pipController?.isPictureInPictureActive == true {
            let nonMainWindows = visibleWindows.filter { $0 !== view.window }
            if let host = nonMainWindows.compactMap({ safePiPHostView(in: $0) }).first {
                return host
            }
        }

        return nil
    }

    private func safePiPHostView(in window: UIWindow) -> UIView? {
        if isSafePiPHostView(window) {
            return window
        }
        return safePiPSubviewCandidates(in: window).first
    }

    private func safePiPSubviewCandidates(in rootView: UIView) -> [UIView] {
        var candidates: [UIView] = []
        func visit(_ candidate: UIView) {
            if isSafePiPHostView(candidate) {
                candidates.append(candidate)
            }
            candidate.subviews.forEach(visit)
        }
        rootView.subviews.forEach(visit)
        return candidates.sorted { lhs, rhs in
            let lhsArea = lhs.bounds.width * lhs.bounds.height
            let rhsArea = rhs.bounds.width * rhs.bounds.height
            return lhsArea > rhsArea
        }
    }

    private func isSafePiPHostView(_ candidate: UIView) -> Bool {
        guard !candidate.isHidden, candidate.alpha > 0 else { return false }
        let bounds = candidate.bounds
        guard bounds.width >= currentPiPSize.width * 0.5,
              bounds.height >= currentPiPSize.height * 0.5 else {
            return false
        }

        let screenBounds = candidate.window?.screen.bounds ?? UIScreen.main.bounds
        let screenWidth = max(screenBounds.width, screenBounds.height)
        let screenHeight = min(screenBounds.width, screenBounds.height)
        let candidateWidth = max(bounds.width, bounds.height)
        let candidateHeight = min(bounds.width, bounds.height)
        let isFullscreenLike = candidateWidth >= screenWidth * 0.92
            && candidateHeight >= screenHeight * 0.92
        return !isFullscreenLike
    }

    private func windowDiagnosticsForPiPAttach() -> String {
        allApplicationWindows().enumerated().map { index, window in
            let marker = windowsBeforePiPStart.contains(ObjectIdentifier(window)) ? "old" : "new"
            let isMain = window === view.window ? "main" : "other"
            return "#\(index){\(marker),\(isMain),hidden=\(window.isHidden),alpha=\(String(format: "%.2f", window.alpha)),bounds=\(formatRect(window.bounds)),type=\(type(of: window))}"
        }.joined(separator: ";")
    }

    private func detachLegacyCustomViewIfNeeded() {
        guard shouldUsePlayerLayerPiPCompatibility, let customView else { return }
        customView.removeFromSuperview()
        legacyCustomViewWidthConstraint = nil
        legacyCustomViewHeightConstraint = nil
    }

    private func hidePiPContentForClosing() {
        guard let customView, let textView else { return }
        UIView.performWithoutAnimation {
            customView.layer.removeAllAnimations()
            customView.alpha = 0
            customView.layer.opacity = 0
            textView.alpha = 0
            textView.layer.opacity = 0
            clockOverlayView?.alpha = 0
            clockOverlayView?.layer.opacity = 0
            customView.superview?.layoutIfNeeded()
        }
    }

    private func showPiPContentForOpening() {
        guard let customView, let textView else { return }
        guard !shouldUsePlayerLayerPiPCompatibility || shouldAttachCustomViewInPlayerLayerPiP else {
            hidePiPContentForClosing()
            return
        }
        if shouldRenderClockMode {
            updateClockAppearance()
            renderInlineClock()
        }
        UIView.performWithoutAnimation {
            textView.alpha = 1
            customView.alpha = 1
            customView.layer.opacity = 1
            textView.layer.opacity = textView.isHidden ? 0 : 1
            clockOverlayView?.layer.opacity = (shouldRenderClockMode && !isPiPVisuallyHidden) ? 1 : 0
            clockOverlayView?.alpha = (shouldRenderClockMode && !isPiPVisuallyHidden) ? 1 : 0
            customView.superview?.layoutIfNeeded()
        }
    }

    private func preparePiPVisualSurfacesForClosing() {
        guard let pipSourceView else { return }
        UIView.performWithoutAnimation {
            pipSourceView.backgroundColor = .clear
            pipSourceView.layer.backgroundColor = UIColor.clear.cgColor
            pipSourceView.alpha = 0.01
            videoCallContentController?.preferredContentSize = CGSize(width: 1, height: 1)
            videoCallContentController?.view.backgroundColor = .clear
            videoCallContentController?.view.layer.backgroundColor = UIColor.clear.cgColor
            videoCallContentController?.view.alpha = 0.01
            playerLayer?.opacity = 0
            playerLayer?.backgroundColor = UIColor.clear.cgColor
            playerLayer?.removeAllAnimations()
            view.layoutIfNeeded()
            CATransaction.flush()
        }
    }

    private func restorePiPVisualSurfaces() {
        guard let pipSourceView else { return }
        UIView.performWithoutAnimation {
            restorePiPSourceViewFrame()
            pipSourceView.alpha = 1
            pipSourceView.layer.opacity = 1
            pipSourceView.backgroundColor = .clear
            pipSourceView.layer.backgroundColor = UIColor.clear.cgColor
            pipSourceView.isOpaque = false
            pipSourceView.layer.isOpaque = false
            videoCallContentController?.preferredContentSize = currentPiPSize
            videoCallContentController?.view.alpha = 1
            videoCallContentController?.view.backgroundColor = .clear
            videoCallContentController?.view.layer.backgroundColor = UIColor.clear.cgColor
            videoCallContentController?.view.isOpaque = false
            videoCallContentController?.view.layer.isOpaque = false
            applyHiddenReferenceContentAppearance()
            playerLayer?.opacity = shouldUsePlayerLayerPiPCompatibility ? 1 : 0
            playerLayer?.backgroundColor = UIColor.clear.cgColor
            view.layoutIfNeeded()
        }
    }

    private func movePiPSourceViewOffscreenForClosing() {
        guard let pipSourceView else { return }
        guard !needsLegacyPiPCompatibility else {
            view.layoutIfNeeded()
            CATransaction.flush()
            return
        }
        UIView.performWithoutAnimation {
            pipSourceWidthConstraint = nil
            pipSourceHeightConstraint = nil
            pipSourceView.snp.remakeConstraints { make in
                make.top.equalTo(view.snp.top).offset(-8)
                make.leading.equalTo(view.snp.leading).offset(-8)
                make.width.height.equalTo(1)
            }
            view.layoutIfNeeded()
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            playerLayer?.frame = CGRect(x: -8, y: -8, width: 1, height: 1)
            playerLayer?.removeAllAnimations()
            CATransaction.commit()
            CATransaction.flush()
        }
    }

    private func restorePiPSourceViewFrame() {
        updatePiPSourceGeometry()
    }

    private func updatePiPSourceGeometry() {
        guard let pipSourceView else { return }
        if let pipSourceWidthConstraint, let pipSourceHeightConstraint {
            pipSourceWidthConstraint.update(offset: currentPiPSize.width)
            pipSourceHeightConstraint.update(offset: currentPiPSize.height)
        } else {
            pipSourceView.snp.remakeConstraints { make in
                make.center.equalToSuperview()
                pipSourceWidthConstraint = make.width.equalTo(currentPiPSize.width).constraint
                pipSourceHeightConstraint = make.height.equalTo(currentPiPSize.height).constraint
            }
        }
        pipSourceView.alpha = 1
        pipSourceView.layer.opacity = 1
        videoCallContentController?.view.alpha = 1
        playerLayer?.opacity = shouldUsePlayerLayerPiPCompatibility ? 1 : 0
        view.layoutIfNeeded()
        centerPlayerLayer()
        updateLegacyCustomViewGeometry()
    }

    private func updateLegacyCustomViewGeometry() {
        guard shouldUsePlayerLayerPiPCompatibility, let customView, customView.superview != nil else { return }
        customView.snp.remakeConstraints { make in
            make.edges.equalToSuperview()
        }
        legacyCustomViewWidthConstraint = nil
        legacyCustomViewHeightConstraint = nil
        customView.superview?.layoutIfNeeded()
    }

    private func configureRunningText() {
        defer { updateVisibilityDrivenContentRefresh(reason: "content mode or height changed") }
        if isHiddenReferenceSession {
            stopClockTimer()
            applyHiddenReferenceContentAppearance()
            configureHiddenReferenceRenderProbe(reason: "content mode or height changed")
            return
        }
        guard let textView else { return }
        if shouldUsePlayerLayerPiPCompatibility && !shouldAttachCustomViewInPlayerLayerPiP {
            stopClockTimer()
            customView?.removeFromSuperview()
            textView.isHidden = true
            clockOverlayView?.isHidden = true
            return
        }
        if isPiPVisuallyHidden {
            stopClockTimer()
            applyStableVideoCallHiddenSurface()
            return
        }
        if shouldRenderClockMode {
            customView?.backgroundColor = .white
            customView?.layer.backgroundColor = UIColor.white.cgColor
            customView?.layer.opacity = 1
            customView?.layer.isOpaque = true
            customView?.isOpaque = true
            pipSourceView?.backgroundColor = .clear
            pipSourceView?.layer.backgroundColor = UIColor.clear.cgColor
            pipSourceView?.isOpaque = false
            pipSourceView?.layer.isOpaque = false
            videoCallContentController?.view.backgroundColor = .clear
            videoCallContentController?.view.layer.backgroundColor = UIColor.clear.cgColor
            videoCallContentController?.view.isOpaque = false
            videoCallContentController?.view.layer.isOpaque = false
            textView.isHidden = true
            textView.alpha = 0
            textView.layer.opacity = 0
            clockOverlayView?.isHidden = false
            clockOverlayView?.alpha = 1
            clockOverlayView?.layer.opacity = 1
            updateClockAppearance()
            if shouldPreviewPiPHeightLive {
                startClockTimerIfNeeded()
            } else {
                stopClockTimer()
            }
            return
        }

        stopClockTimer()
        customView?.backgroundColor = .white
        customView?.layer.backgroundColor = UIColor.white.cgColor
        customView?.layer.opacity = 1
        customView?.layer.isOpaque = true
        customView?.isOpaque = true
        clockOverlayView?.isHidden = true
        clockOverlayView?.alpha = 0
        clockOverlayView?.layer.opacity = 0
        pipSourceView?.backgroundColor = .clear
        pipSourceView?.layer.backgroundColor = UIColor.clear.cgColor
        pipSourceView?.isOpaque = false
        pipSourceView?.layer.isOpaque = false
        videoCallContentController?.view.backgroundColor = .clear
        videoCallContentController?.view.layer.backgroundColor = UIColor.clear.cgColor
        videoCallContentController?.view.isOpaque = false
        videoCallContentController?.view.layer.isOpaque = false
        textView.isHidden = false
        textView.alpha = 1
        textView.text = originalPiPText
        textView.backgroundColor = .black
        textView.layer.backgroundColor = UIColor.black.cgColor
        textView.layer.opacity = 1
        textView.layer.isOpaque = true
        textView.textColor = .white
        textView.isOpaque = true
        textView.setContentOffset(.zero, animated: false)
        textView.layoutIfNeeded()
    }

    private func updateClockAppearance() {
        let shouldHideClockSurface = isPiPVisuallyHidden
        clockOverlayView?.configure(height: clampedPiPHeight, hidden: shouldHideClockSurface,
                                    style: .saved, saver: isContentExtremeModeEnabled)
        lastClockRenderTick = -1
        customView?.backgroundColor = clockOverlayView?.backgroundColor
        customView?.layer.opacity = shouldHideClockSurface ? 0 : 1
        customView?.layer.isOpaque = !shouldHideClockSurface
        customView?.isOpaque = !shouldHideClockSurface
        pipSourceView?.backgroundColor = .clear
        pipSourceView?.layer.backgroundColor = UIColor.clear.cgColor
        pipSourceView?.isOpaque = false
        pipSourceView?.layer.isOpaque = false
        videoCallContentController?.view.backgroundColor = .clear
        videoCallContentController?.view.layer.backgroundColor = UIColor.clear.cgColor
        videoCallContentController?.view.isOpaque = false
        videoCallContentController?.view.layer.isOpaque = false
        textView?.isHidden = true
        textView?.backgroundColor = .clear
        textView?.layer.backgroundColor = UIColor.clear.cgColor
        textView?.alpha = 0
        textView?.layer.opacity = 0
        textView?.layer.isOpaque = false
        textView?.textColor = .clear
        textView?.isOpaque = false
        renderInlineClock()
    }

    private func presentTutorial() {
        DiagnosticsRuntimeState.recordUserAction("打开使用教程")
        let tutorialController = TutorialTabBarController()
        let navigationController = UINavigationController(rootViewController: tutorialController)
        navigationController.modalPresentationStyle = .fullScreen
        present(navigationController, animated: true)
    }

    private func presentPiPHeightEditor() {
        DiagnosticsRuntimeState.recordUserAction("打开自定义悬浮窗高度")
        let editor = PiPHeightEditorViewController(
            height: clampedPiPHeight,
            range: currentMinimumPiPHeight...maxPiPHeight,
            step: currentPiPHeightStep,
            minimumHintText: shouldUsePlayerLayerPiPCompatibility
                ? L10n.text("当前为 PlayerLayer 备选方案，最低1pt，调节精度为1pt", "PlayerLayer alternative route: minimum 1 pt, step 1 pt.")
                : L10n.text("当前为默认老方案，最低0.1pt，调节精度为0.1pt", "Default route: minimum 0.1 pt, step 0.1 pt."),
            onChange: { [weak self] height in
                self?.previewPiPHeight(height)
            },
            onFinish: { [weak self] height in
                self?.commitPiPHeight(height)
            },
            onReset: { [weak self] in
                self?.commitPiPHeight(self?.compactPiPHeight ?? 44)
            }
        )
        editor.configureAdaptivePageSheet(preferredHeightRatio: 0.52)
        present(editor, animated: true)
    }

    private func presentSelfTool(_ tool: SelfTool) {
        guard presentedViewController == nil else { return }
        let panel = SelfToolSheetController(tool)
        panel.configureAdaptivePageSheet(preferredHeightRatio: 0.58)
        present(panel, animated: true)
    }

    private func presentRefreshComparison() {
        #if PIP_REFRESH_COMPARISON
        guard usesIOS15NativeContentRefresh, presentedViewController == nil else { return }
        let panel = PiPRefreshComparisonViewController(
            readRuntime: { [weak self] in
                self?.readRefreshComparisonRuntime() ?? PiPRefreshComparisonRuntime(canEdit: false)
            },
            onSelect: { [weak self] configuration in self?.applyRefreshComparisonConfiguration(configuration) == true }
        )
        panel.configureStrategySheet()
        present(panel, animated: true)
        #endif
    }

    #if PIP_REFRESH_COMPARISON
    private func applyRefreshComparisonConfiguration(_ configuration: PiPRefreshRequestTrial.Configuration) -> Bool {
        guard usesIOS15NativeContentRefresh, !isPiPTransitioning || isStoppingPiP else { return false }
        // Publish both settings together. The content and background drivers own their updates.
        PiPRefreshRequestTrial.select(configuration)
        DiagnosticsRuntimeState.recordUserAction("应用刷新实验配置")
        return true
    }

    private func readRefreshComparisonRuntime() -> PiPRefreshComparisonRuntime {
        let phase: PiPRefreshComparisonRuntime.Phase
        if isStoppingPiP {
            phase = .stopping
        } else if isRefreshRequestTrialEligible {
            phase = .running
        } else {
            phase = isPiPTransitioning ? .starting : .idle
        }
        return .init(canEdit: usesIOS15NativeContentRefresh && (!isPiPTransitioning || isStoppingPiP),
                     phase: phase)
    }
    #endif

    private func previewPiPHeight(_ height: CGFloat) {
        clockResizeRevision &+= 1
        pendingStandardCheck = nil
        defer { maintainPiPControlsHidden(reason: "height preview") }
        isPreviewingPiPHeight = true
        pipHeight = clampedHeight(height)
        updateAutoHiddenOverheadState(reason: "预览高度 \(formattedHeight(clampedPiPHeight))")
        guard shouldPreviewPiPHeightLive else {
            return
        }
        UIView.performWithoutAnimation {
            applyClockSurface()
            updatePiPSourceGeometry()
            if isHiddenReferenceSession {
                hiddenReferenceRenderView?.setClockMode(shouldRenderClockMode, isHidden: isPiPVisuallyHidden, height: clampedPiPHeight)
            }
            if textView != nil, shouldRenderClockMode {
                updateClockAppearance()
            }
        }
        if isPiPVisuallyHidden {
            configureRunningText()
        }
        if !isPiPVisuallyHidden {
            schedulePlayerItemReloadForCurrentSize()
        }
    }

    private func commitPiPHeight(_ height: CGFloat, pairedResize: Bool = false, remember: Bool = true) {
        isPreviewingPiPHeight = false
        previewPiPHeight(height)
        isPreviewingPiPHeight = false
        isCompactPiPStyle = abs(clampedPiPHeight - compactPiPHeight) < 0.5
        if clampedPiPHeight != currentMinimumPiPHeight { heightBeforeQuickHide = nil }
        if remember && remembersPiPHeight {
            saveCurrentPiPHeightPreference()
        }
        if pipSourceView != nil, !pairedResize || !shouldPreviewPiPHeightLive {
            videoCallContentController?.preferredContentSize = currentPiPSize
            updatePiPSourceGeometry()
        }
        updateHomeView()
        if !isPiPVisuallyHidden {
            reloadPlayerItemIfNeededForCurrentSize()
        }
        if shouldUsePlayerLayerPiPCompatibility {
            updatePiPSourceGeometry()
        }
        if textView != nil || isHiddenReferenceSession {
            configureRunningText()
        }
        updateAutoHiddenOverheadState(reason: "提交高度 \(formattedHeight(clampedPiPHeight))")
        updateDiagnosticsPiPState()
        AppDebugLogger.log("PiP height committed: \(formattedHeight(clampedPiPHeight))")
        logPiPSurfaceDiagnostics("height committed")
        if isPiPVisuallyHidden, !isStoppingPiP {
            // Resizing may refresh the system controls even when the proxy cache still says hidden.
            maintainPiPControlsHidden(reason: "minimum height committed", resubmitAfterTransition: true)
            logPiPControlsTrace("minimum height committed")
            samplePiPControls("minimum height")
        }
    }

    private func formattedHeight(_ height: CGFloat) -> String {
        let roundedHeight = (height * 10).rounded() / 10
        if roundedHeight.truncatingRemainder(dividingBy: 1) == 0 {
            return "\(Int(roundedHeight))pt"
        }
        return String(format: "%.1fpt", roundedHeight)
    }

    private func reloadPlayerItemIfNeededForCurrentSize() {
        pendingPlayerItemReloadWorkItem?.cancel()
        pendingPlayerItemReloadWorkItem = nil
        guard shouldPrepareBackingPlayerForPlayback else { return }
        guard let playerLayer, !isStoppingPiP else { return }
        prepareBackingVideo(backingVideoSpec) { [weak self, weak playerLayer] in
            guard let self, let playerLayer, playerLayer === self.playerLayer, !self.isStoppingPiP else { return }
            self.replacePreparedPlayerItem(in: playerLayer)
        }
    }

    private func replacePreparedPlayerItem(in playerLayer: AVPlayerLayer) {
        guard let playerItem = makePlayerItem() else { return }
        observeLooping(for: playerItem)
        if let player = playerLayer.player {
            configureBackingPlayerForPiP(player)
            observePlaybackHealth(for: player, item: playerItem)
        }
        playerLayer.player?.replaceCurrentItem(with: playerItem)
        if shouldKeepPiPPlaybackAlive {
            updateBackingPlayerPlaybackForCurrentMode()
        } else {
            playerLayer.player?.pause()
        }
    }

    private func schedulePlayerItemReloadForCurrentSize() {
        guard shouldUsePlayerLayerPiPCompatibility, shouldPreviewPiPHeightLive else { return }
        pendingPlayerItemReloadWorkItem?.cancel()
        let workItem = DispatchWorkItem { [weak self] in
            guard let self, self.isPreviewingPiPHeight else { return }
            self.reloadPlayerItemIfNeededForCurrentSize()
        }
        pendingPlayerItemReloadWorkItem = workItem
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.08, execute: workItem)
    }

    private func applyClockSurface(opening: Bool = false) {
        guard let content = videoCallContentController else { return }
        let target = currentPiPSize
        if shouldRenderClockMode, target == ClockWindowPreset.roomy.size,
           isOwnPiPConfirmedActive, opening || content.preferredContentSize != target {
            content.preferredContentSize = CGSize(width: target.width, height: ClockSizeDraft.defaultSize.height)
        }
        content.preferredContentSize = target
    }

    private func resizeClockWindow(_ size: CGSize, action: ClockResizeAction) {
        guard isClockModeEnabled else { return }
        if clockRecovery != .idle || (isPiPTransitioning && pipTransitionExpectedActive == true) {
            // Only the final choice can be applied to a replacement window.
            if action != .preview { deferredClockSize = (size, action) }
            return
        }
        if action != .preview, isOwnPiPConfirmedActive, !isPiPTransitioning {
            recordClockPresentation(opening: false)
        }
        let height = clampedHeight(size.height)
        if action == .preview {
            if height != clampedPiPHeight { previewPiPHeight(height) }
            return
        }
        let standardTap = action != .commit && size == ClockSizeDraft.defaultSize
        DiagnosticsRuntimeState.recordUserAction("悬浮窗尺寸：\(formatSize(size))pt")
        commitPiPHeight(height, pairedResize: true)
        checkClockPresentation(standardTap ? "standard" : "size")
    }

    private var clockPreviewSize: CGSize? {
        guard clockRecovery == .idle, pendingStandardCheck == nil,
              shouldRenderClockMode, isOwnPiPConfirmedActive, !isPiPTransitioning, !isStoppingPiP,
              let host = videoCallContentController?.viewIfLoaded, host.window != nil,
              host.bounds.size != currentPiPSize else { return nil }
        return host.bounds.size
    }

    private func resumeCorrectedClock() {
        guard canCorrectClock, currentPiPSize == ClockSizeDraft.defaultSize, pipController != nil else {
            resetPiPStartStateAfterFailure()
            return
        }
        clockRecovery = .reopening
        wantsPiPActive = true
        updatePiPAutomaticStartPolicy()
        videoCallContentController?.view.frame = CGRect(origin: .zero, size: currentPiPSize)
        startPiPSmoothly()
    }

    private func recordClockPresentation(opening: Bool) {
        guard isClockModeEnabled, !isPiPSuspendedAtSide, let display = pipSourceView?.window?.screen.bounds.size,
              let host = videoCallContentController?.viewIfLoaded, host.window != nil else { return }
        if clockReference?.display != display { clockReference = ClockSizeReference(display: display) }
        clockReference?.record(host.bounds.size, for: currentPiPSize, opening: opening)
    }

    private func checkClockPresentation(_ reason: String, first: CGSize? = nil) {
        guard isClockModeEnabled, let controller = videoCallContentController,
              shouldPreviewPiPHeightLive, !isStoppingPiP else { return }
        let target = currentPiPSize
        let revision = clockResizeRevision
        let generation = pipControllerGeneration
        let standard = reason == "standard" && target == ClockSizeDraft.defaultSize
        if standard { pendingStandardCheck = revision }
        DispatchQueue.main.asyncAfter(deadline: .now() + (first == nil ? 0.7 : 0.2)) { [weak self, weak controller] in
            guard let self, self.clockResizeRevision == revision else { return }
            self.pendingStandardCheck = nil
            guard let controller, self.videoCallContentController === controller,
                  self.pipControllerGeneration == generation, self.currentPiPSize == target,
                  self.isOwnPiPConfirmedActive, !self.isStoppingPiP, !self.isPiPTransitioning,
                  !self.isPiPSuspendedAtSide, let host = controller.viewIfLoaded, host.window != nil else { return }
            let actual = host.bounds.size
            self.recordClockPresentation(opening: reason == "start")
            AppDebugLogger.logRuntime("Clock resize: target=\(self.formatSize(target)), content=\(self.formatSize(actual)), reason=\(reason)")
            guard standard, self.clockRecovery == .idle, self.canCorrectClock,
                  self.wantsPiPActive, self.pipController?.isPictureInPictureActive == true,
                  let display = self.pipSourceView?.window?.screen.bounds.size,
                  self.clockReference?.isEnlarged(actual, standard: target, display: display) == true else { return }
            guard let first else {
                self.checkClockPresentation(reason, first: actual)
                return
            }
            guard abs(actual.width - first.width) <= 1, abs(actual.height - first.height) <= 1 else { return }
            self.clockRecovery = .stopping
            self.stopPiPSmoothly()
        }
    }

    private func togglePiPStyle() {
        DiagnosticsRuntimeState.recordUserAction("修改悬浮窗样式")
        if isClockModeEnabled || hasPlayerClock {
            let editor = ClockStyleEditor(draft: ClockSizeDraft(height: clampedPiPHeight),
                                          fixedWidth: hasPlayerClock ? textPiPWidth : nil,
                                          saver: isContentExtremeModeEnabled, source: { [weak self] in
                guard let self, self.canObserveClock else { return nil }
                return self.clockOverlayView
            }, liveSize: { [weak self] in self?.clockPreviewSize },
            driver: { [weak self] in (self?.tabBarController as? MainTabBarController)?.refreshDisplayLink },
            resize: { [weak self] in self?.resizeClockWindow($0, action: $1) },
            changed: { [weak self] in
                guard let self else { return }
                if self.hasPlayerClock { self.updatePlayerClock(); return }
                guard self.shouldRenderClockMode, self.clockOverlayView != nil else { return }
                self.updateClockAppearance()
            })
            present(UIHostingController(rootView: editor), animated: true)
            return
        }
        presentPiPHeightEditor()
    }

    private func showMessage(_ message: String) {
        let alert = UIAlertController(title: message, message: nil, preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: L10n.ok, style: .default))
        present(alert, animated: true)
    }

    private func prepareSourceLayerForPiP() {
        view.layoutIfNeeded()
        centerPlayerLayer()
        let surfaceAlpha: Float = isPiPVisuallyHidden ? 0.01 : 1
        playerLayer?.opacity = shouldUsePlayerLayerPiPCompatibility ? surfaceAlpha : 0
        CATransaction.flush()
    }

    private func centerPlayerLayer() {
        guard let playerLayer else { return }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        playerLayer.frame = centeredPreviewFrame()
        playerLayer.zPosition = -1
        playerLayer.removeAllAnimations()
        CATransaction.commit()
    }

    private func centeredPreviewFrame() -> CGRect {
        let bounds = view.bounds.isEmpty ? UIScreen.main.bounds : view.bounds
        let safeBounds = bounds.inset(by: view.safeAreaInsets)
        let origin = CGPoint(
            x: safeBounds.midX - currentPiPSize.width / 2,
            y: safeBounds.midY - currentPiPSize.height / 2
        )
        return CGRect(origin: origin, size: currentPiPSize)
    }

    private func activateLockScreenAudioBoostIfNeeded(reason: String) {
        guard currentKeepAlivePolicy.usesAudioWhileLocked else { return }
        guard !shouldUsePlayerLayerPiPCompatibility else {
            AppDebugLogger.log("锁屏音频增强未介入PlayerLayer，保持原视频管线：\(reason)")
            return
        }
        guard shouldKeepPiPPlaybackAlive else {
            AppDebugLogger.log("锁屏音频增强未启动：当前无活动PiP，原因=\(reason)")
            return
        }
        guard !isLockScreenAudioBoostActive else { return }

        isLockScreenAudioBoostActive = true
        keepPlaybackAlive()
        updateDiagnosticsPiPState()
        ProcessTerminationDiagnostics.recordCheckpoint(reason: "锁屏音频增强启动")
        AppDebugLogger.log("锁屏音频增强-BETA启动：\(reason)")
    }

    private func deactivateLockScreenAudioBoostIfNeeded(reason: String) {
        guard isLockScreenAudioBoostActive else { return }
        guard UIApplication.shared.isProtectedDataAvailable else {
            AppDebugLogger.log("锁屏音频增强仍保持：设备尚未解锁，原因=\(reason)")
            return
        }

        isLockScreenAudioBoostActive = false
        if shouldKeepPiPPlaybackAlive {
            keepPlaybackAlive()
        } else {
            BackgroundTaskManager.shared.forceStopAndDeactivate()
            PowerUsageLogger.markKeepAliveStop()
        }
        updateDiagnosticsPiPState()
        ProcessTerminationDiagnostics.recordCheckpoint(reason: "锁屏音频增强结束")
        AppDebugLogger.log("锁屏音频增强-BETA结束，已恢复仅PiP：\(reason)")
    }

    private func resetLockScreenAudioBoost(reason: String) {
        guard isLockScreenAudioBoostActive else { return }
        isLockScreenAudioBoostActive = false
        AppDebugLogger.log("锁屏音频增强状态重置：\(reason)")
    }

    private var lastWidgetProbe = Date.distantPast
    private var lastTimelineCheck = Date.distantPast

    @objc private func confirmTimeline(_ note: Notification) {
        let control = note.name == .selfControlProbe
        guard PiPWidgetPublisher.enabled, !widgetRecovery.closed, !isStoppingPiP, !isPiPTransitioning,
              let start = pipRuntimeStartedAt, let controller = pipController, controller.isPictureInPictureActive,
              control || Date().timeIntervalSince(lastTimelineCheck) >= 1 else { return }
        if !control { lastTimelineCheck = Date() }
        PiPWidgetPublisher.confirmForTimeline(start, paused: controller.isPictureInPictureSuspended, forControl: control,
            late: note.userInfo?["late"] as? Bool == true)
    }

    @objc private func refreshWidgetOnDemand() {
        guard Date().timeIntervalSince(lastWidgetProbe) > 0.5, !isPiPTransitioning, !isStoppingPiP else { return }
        lastWidgetProbe = Date()
        let active = pipController?.isPictureInPictureActive == true
        if active, !visibilityProtectedDataUnavailable, UIApplication.shared.isProtectedDataAvailable {
            publishCurrentWidget()
        } else if pipRuntimeStartedAt != nil, !widgetRecovery.closed {
            // Reread the last real proof without changing its timestamp.
            PiPWidgetPublisher.reloadStatus()
        } else if !active, pipController?.isPictureInPictureSuspended != true {
            PiPWidgetPublisher.publish(nil)
        }
        AppDebugLogger.logRuntime("Widget manual check: active=\(active)")
    }

    @objc private func widgetSceneDisconnected(_ notification: Notification) {
        guard let scene = notification.object as? UIWindowScene, pipRuntimeStartedAt != nil,
              scene.session.persistentIdentifier == widgetSourceScene else { return }
        finishWidgetsOnExit()
        AppDebugLogger.logRuntime("Widget PiP source disconnected")
    }

    @objc private func finishWidgetsOnExit() {
        lockedWindowPulse.stop()
        guard !widgetRecovery.closed else { return }
        cancelWidgetRetry()
        widgetRecovery.close()
        PiPWidgetPublisher.finishOnExit()
    }

    @objc private func handleProtectedDataWillBecomeUnavailable() {
        #if SELF_ISLAND
        interruptIslandHandoff()
        #endif
        visibilityProtectedDataUnavailable = true
        cancelWidgetRetry()
        widgetRecovery.pendingUnlock = false
        if PiPWidgetPublisher.enabled, let start = pipRuntimeStartedAt, !widgetRecovery.closed,
           let controller = pipController {
            widgetRecovery.pendingUnlock = true
            AppDebugLogger.logRuntime("Widget lock: retaining last PiP proof")
            lockedWindowPulse.start { [weak self, weak controller] in
                guard let self else { return }
                guard self.visibilityProtectedDataUnavailable,
                      !self.widgetRecovery.closed, !self.isStoppingPiP,
                      self.pipRuntimeStartedAt == start, let controller, self.pipController === controller else {
                    self.lockedWindowPulse.stop()
                    return
                }
                if UIApplication.shared.isProtectedDataAvailable {
                    AppDebugLogger.logRuntime("Widget unlock recovered by locked pulse")
                    self.handleProtectedDataDidBecomeAvailable()
                    return
                }
                guard controller.isPictureInPictureActive else { return }
                let paused = controller.isPictureInPictureSuspended
                PiPWidgetPublisher.publish(start, suspended: paused, transition: false, heartbeat: true, locked: true)
                AppDebugLogger.logRuntime("Widget locked PiP proof paused=\(paused)")
            }
        }
        logPiPControlsTrace("protected data becoming unavailable")
        updateVisibilityDrivenContentRefresh(reason: "protected data becoming unavailable")
        AppDebugLogger.logRuntime("收到设备锁定事件：policy=\(currentKeepAlivePolicy.diagnosticsName)，PiP=\(shouldKeepPiPPlaybackAlive)")
        activateLockScreenAudioBoostIfNeeded(reason: "protectedDataWillBecomeUnavailable")
    }

    @objc private func handleProtectedDataDidBecomeAvailable() {
        lockedWindowPulse.stop()
        visibilityProtectedDataUnavailable = false
        nextWidgetFrameCheck = 0
        cancelWidgetRetry()
        widgetRecovery.pendingUnlock = !widgetRecovery.closed && pipRuntimeStartedAt != nil && PiPWidgetPublisher.enabled
        publishCurrentWidget(recoveryReason: "unlock")
        logPiPControlsTrace("protected data available")
        samplePiPControls("unlock")
        updateVisibilityDrivenContentRefresh(reason: "protected data available")
        #if SELF_ISLAND
        scheduleIslandHandoff()
        #endif
        AppDebugLogger.logRuntime("收到设备解锁事件：policy=\(currentKeepAlivePolicy.diagnosticsName)")
        deactivateLockScreenAudioBoostIfNeeded(reason: "protectedDataDidBecomeAvailable")
    }

    @objc private func handleEnterForeground() {
        lockedWindowPulse.stop()
        print("进入前台")
        startSystemAppearanceFollowTimerIfNeeded()
        if shouldResignForegroundAfterPiPClose {
            DiagnosticsRuntimeState.updateAppState("PiP关闭后阻止回前台")
            AppDebugLogger.log("Suppress foreground restore after PiP close: willEnterForeground")
            resignForegroundAfterPiPCloseIfNeeded(reason: "即将回前台")
            return
        }
        restoreForegroundWindowsHiddenForPiPCloseIfNeeded()
        DiagnosticsRuntimeState.updateAppState("即将回前台")
        recoverStalePiPTransitionIfNeeded(reason: "进入前台")
        validateOwnPiPState(reason: "进入前台")
        if widgetRecovery.closed, widgetSourceScene != nil, isPiPRuntimeActive,
           !isPiPTransitioning, !isStoppingPiP, wantsPiPActive {
            widgetRecovery = WidgetRecovery()
        }
        if widgetRetry == nil { publishCurrentWidget(recoveryReason: "foreground") }
        if UIApplication.shared.isProtectedDataAvailable {
            deactivateLockScreenAudioBoostIfNeeded(reason: "App回到前台")
        }
        updateDiagnosticsPiPState()
        PowerUsageLogger.markForegroundStart()
        AppDebugLogger.logRuntime("Enter foreground, keepAlive=\(shouldKeepPiPPlaybackAlive), policy=\(currentKeepAlivePolicy.diagnosticsName)")
        if shouldKeepPiPPlaybackAlive {
            pipRuntimeDuration = pipRuntimeStartedAt.map { max(0, Date().timeIntervalSince($0)) } ?? pipRuntimeDuration
            updateHomeView()
        }
        if shouldRenderClockMode {
            startClockTimerIfNeeded()
        }
        updateAutoHiddenOverheadState(reason: "进入前台")
        if shouldKeepPiPPlaybackAlive {
            KeepAliveLogger.markEnterForeground()
        }
        endBackgroundTask()
        if needsLegacyPiPCompatibility && shouldKeepPiPPlaybackAlive {
            keepPlaybackAlive()
        } else {
            BackgroundTaskManager.shared.stopPlay()
            PowerUsageLogger.markKeepAliveStop()
            pauseBackingPlayerIfIdle()
        }
        updateDisplaySleepDiagnostics(reason: "进入前台", shouldLog: true)
        KeepAliveNotificationTester.presentPendingLocalNotificationAlertIfNeeded(from: self)
    }

    @objc private func handleDidBecomeActive() {
        if clockRecovery == .waitingForActive { resumeCorrectedClock() }
        #if SELF_ISLAND
        if islandHandoffState == .waitingForForeground, islandHandoff == nil {
            islandHandoffState = .pending
        }
        if #available(iOS 16.1, *) { SelfIsland.shared.appear() }
        #endif
        repairControlsAfterTransition("foreground")
        visibilityProtectedDataUnavailable = !UIApplication.shared.isProtectedDataAvailable
        #if SELF_ISLAND
        scheduleIslandHandoff()
        if #available(iOS 16.1, *), islandHandoff == nil { IslandHandoff.resumeCleanup() }
        #endif
        if widgetRecovery.pendingUnlock && (widgetActive || isPiPSuspendedAtSide) {
            publishCurrentWidget(recoveryReason: "unlock")
        }
        updateVisibilityDrivenContentRefresh(reason: "App became active")
        if UIApplication.shared.isProtectedDataAvailable {
            deactivateLockScreenAudioBoostIfNeeded(reason: "App已活跃")
        }
        guard shouldResignForegroundAfterPiPClose else { return }
        DiagnosticsRuntimeState.updateAppState("PiP关闭后阻止激活")
        AppDebugLogger.log("Suppress foreground restore after PiP close: didBecomeActive")
        resignForegroundAfterPiPCloseIfNeeded(reason: "已激活")
    }

    @objc private func handleEnterBackground() {
        if clockRecovery == .waitingForActive { resetPiPStartStateAfterFailure() }
        PiPWidgetPublisher.finishStartup()
        #if SELF_ISLAND
        if #available(iOS 16.1, *) { SelfIsland.shared.background() }
        #endif
        print("进入后台")
        stopSystemAppearanceFollowTimer()
        if shouldResignForegroundAfterPiPClose {
            shouldResignForegroundAfterPiPClose = false
        }
        DiagnosticsRuntimeState.updateAppState("后台")
        if currentKeepAlivePolicy.usesAudioWhileLocked {
            if UIApplication.shared.isProtectedDataAvailable {
                AppDebugLogger.log("锁屏音频增强-BETA等待系统锁屏事件，当前保持仅PiP")
            } else {
                activateLockScreenAudioBoostIfNeeded(reason: "进入后台时设备已锁定")
            }
        }
        recoverStalePiPTransitionIfNeeded(reason: "进入后台")
        updateDiagnosticsPiPState()
        PowerUsageLogger.markBackgroundStart()
        AppDebugLogger.logRuntime("Enter background, keepAlive=\(shouldKeepPiPPlaybackAlive), policy=\(currentKeepAlivePolicy.diagnosticsName)")
        if playerClock != nil { updateVisibilityDrivenContentRefresh(reason: "PlayerLayer background") }
        guard shouldKeepPiPPlaybackAlive else {
            BackgroundTaskManager.shared.stopPlay()
            PowerUsageLogger.markKeepAliveStop()
            pauseBackingPlayerIfIdle()
            endBackgroundTask()
            KeepAliveNotificationTester.cancelBackgroundInterruptionProbe(reason: "进入后台未保活")
            updateDisplaySleepDiagnostics(reason: "进入后台未保活", shouldLog: true)
            return
        }
        if widgetActive {
            let handoff = widgetRecovery.pendingStartupHandoff
            widgetRecovery.pendingStartupHandoff = false
            if handoff { AppDebugLogger.logRuntime("Widget startup: background handoff") }
            publishCurrentWidget(transition: handoff)
        }
        beginBackgroundTaskIfNeeded()
        KeepAliveLogger.markEnterBackground(mode: currentKeepAlivePolicy.diagnosticsName)
        keepPlaybackAlive()
        if shouldRenderClockMode {
            startClockTimerIfNeeded()
        }
        updateAutoHiddenOverheadState(reason: "进入后台")
        #if SELF_ISLAND
        // The hidden window stops its clock, but an active rate display still needs background callbacks.
        if detectionOnly, islandRateTier != nil { updateDetectionObserver() }
        #endif
        updateDisplaySleepDiagnostics(reason: "进入后台保活", shouldLog: true)
    }

    @objc private func handleKeepAliveModeDidChange() {
        if ProcessInfo.processInfo.operatingSystemVersion.majorVersion == 15 {
            configureRunningText()
            NotificationCenter.default.post(name: Self.piPEngineRuntimeModeDidChangeNotification, object: nil)
        }
        if currentKeepAlivePolicy.usesAudioWhileLocked,
           !UIApplication.shared.isProtectedDataAvailable,
           shouldKeepPiPPlaybackAlive,
           !shouldUsePlayerLayerPiPCompatibility {
            isLockScreenAudioBoostActive = true
        } else {
            isLockScreenAudioBoostActive = false
        }
        updateDiagnosticsPiPState()
        AppDebugLogger.logRuntime("KeepAlive mode changed, policy=\(currentKeepAlivePolicy.diagnosticsName), PiPOnly=\(shouldUsePiPOnlyKeepAlive), active=\(shouldKeepPiPPlaybackAlive)")
        updateContinuousDiagnosticsForStableVideoCall(reason: "保活方案切换")
        updateHomeView()
        if shouldUsePiPOnlyKeepAlive {
            BackgroundTaskManager.shared.forceStopAndDeactivate()
            PowerUsageLogger.markKeepAliveStop()
            releaseMediaAudioSessionForPiPOnly(reason: "保活方案切换为低功耗")
        }
        guard shouldKeepPiPPlaybackAlive else { return }
        keepPlaybackAlive()
        KeepAliveLogger.markPiPStarted(mode: currentKeepAlivePolicy.diagnosticsName)
        updateDisplaySleepDiagnostics(reason: "保活方案切换", shouldLog: true)
    }

    @objc private func handleLanguageDidChange() {
        pipRuntimeStoppedAtText = normalizedStoredPiPRuntimeStoppedAtText()
        updateHomeView()
    }

    @objc private func handleAudioInterruption(_ notification: Notification) {
        guard
            let info = notification.userInfo,
            let rawType = info[AVAudioSessionInterruptionTypeKey] as? UInt,
            let type = AVAudioSession.InterruptionType(rawValue: rawType)
        else {
            return
        }

        switch type {
        case .began:
            AppDebugLogger.logRuntime("Audio interruption began")
            KeepAliveNotificationTester.markAudioInterruptionBegan()
            BackgroundTaskManager.shared.stopPlay()
            PowerUsageLogger.markKeepAliveStop()
        case .ended:
            KeepAliveNotificationTester.markAudioInterruptionEnded()
            guard shouldKeepPiPPlaybackAlive else { return }
            AppDebugLogger.logRuntime("Audio interruption ended, resume keepAlive")
            keepPlaybackAlive()
        @unknown default:
            break
        }
    }

    @objc private func handleAudioRouteChange(_ notification: Notification) {
        AppDebugLogger.logRuntime("Audio route changed: \(currentAudioRouteDescription), external=\(hasExternalAudioRoute)")
        guard shouldKeepPiPPlaybackAlive else { return }
        guard !shouldUsePiPOnlyKeepAlive else { return }
        keepPlaybackAlive()
    }

    private var hasExternalAudioRoute: Bool {
        AVAudioSession.sharedInstance().currentRoute.outputs.contains { output in
            switch output.portType {
            case .airPlay, .bluetoothA2DP, .bluetoothHFP, .bluetoothLE:
                return true
            default:
                return false
            }
        }
    }

    private var currentAudioRouteDescription: String {
        AVAudioSession.sharedInstance().currentRoute.outputs
            .map { "\($0.portType.rawValue):\($0.portName)" }
            .joined(separator: ",")
    }

    func pictureInPictureControllerWillStartPictureInPicture(_ pictureInPictureController: AVPictureInPictureController) {
        guard pictureInPictureController === pipController else { return }
        if #available(iOS 16.0, *) { pipControlsTraceSessionID = UUID() }
        logPiPControlsTrace("willStart")
        logIOS15PiPStartupCheckpoint("willStart callback", controller: pictureInPictureController)
        pipCoexistenceExperiment.checkpoint("willStart")
        AppDebugLogger.log("画中画初始化后，应用窗口数：\(allApplicationWindows().count)")
        updateDiagnosticsPiPState()
        AppDebugLogger.log("PiP will start")
        prepareCustomViewForPiPStart()
        showPiPContentForOpening()
        scheduleLegacyCustomViewAttachRetries()
    }

    func pictureInPictureControllerDidStartPictureInPicture(_ pictureInPictureController: AVPictureInPictureController) {
        guard pictureInPictureController === pipController else { return }
        if #available(iOS 16.0, *), pipControlsTraceSessionID == nil { pipControlsTraceSessionID = UUID() }
        logPiPControlsTrace("didStart before maintenance")
        isStoppingMaintainedControls = false
        pipCoexistenceExperiment.onPostStartStateApplied = { [weak self, weak pictureInPictureController] in
            guard let self, let pictureInPictureController else { return }
            self.maintainPiPControlsHidden(reason: "post-start state applied", controller: pictureInPictureController, resubmitAfterTransition: true)
            if pictureInPictureController === self.pipController {
                self.logPiPControlsTrace("post-start state applied")
                #if SELF_ISLAND
                guard self.wantsPiPActive, !self.isStoppingPiP, !self.isStoppingMaintainedControls else { return }
                self.islandReadyController = pictureInPictureController
                self.scheduleIslandHandoff()
                #endif
            }
        }
        logIOS15PiPStartupCheckpoint("didStart callback", controller: pictureInPictureController)
        configureHiddenReferenceRenderProbe(reason: "didStart")
        pipCoexistenceExperiment.checkpoint("didStart")
        logPiPCompetitionProbe("didStart", controller: pictureInPictureController)
        pendingPiPStartWorkItem?.cancel()
        pipStartTimeoutWorkItem?.cancel()
        pendingPiPStartWorkItem = nil
        pipStartTimeoutWorkItem = nil
        if didRetryLegacyPiPStart && remembersPiPHeight && !shouldHidePiPAfterShortcutStart {
            applyNormalStartHeightIfNeeded()
        }
        didRetryLegacyPiPStart = false
        cancelShortcutPiPStartRetry()
        wantsPiPActive = true
        updatePiPAutomaticStartPolicy()
        prepareCustomViewForPiPStart()
        configureRunningText()
        showPiPContentForOpening()
        scheduleLegacyCustomViewAttachRetries()
        finishPiPTransition()
        hasPrimedPlayerLayerPiPStart = false
        isOwnPiPConfirmedActive = true
        isPiPActiveForUI = true
        let resumedClock = clockRecovery == .reopening
        clockRecovery = .idle
        if !resumedClock { clockReference = nil }
        recordClockPresentation(opening: true)
        if currentKeepAlivePolicy.usesAudioWhileLocked,
           !UIApplication.shared.isProtectedDataAvailable,
           !shouldUsePlayerLayerPiPCompatibility {
            isLockScreenAudioBoostActive = true
            AppDebugLogger.log("PiP启动时设备已锁定，锁屏音频增强-BETA立即生效")
        }
        beginPiPRuntimeSession()
        if playerClock != nil { updateVisibilityDrivenContentRefresh(reason: "PlayerLayer started") }
        updateContinuousDiagnosticsForStableVideoCall(reason: "PiP启动完成")
        if usesIOS15NativeContentRefresh { updateNativeContentRefresh() }
        settlePlayerLayerPiPAfterStart()
        startPlayerLayerActivityDisplayLinkIfNeeded(reason: "PiP启动完成")
        if !shouldUsePlayerLayerPiPCompatibility {
            keepPlaybackAlive()
        }
        updateAutoHiddenOverheadState(reason: "PiP启动完成")
        if resumedClock {
            publishCurrentWidget(recoveryReason: "resize")
        } else {
            PowerUsageLogger.markPiPStart()
            KeepAliveLogger.markPiPStarted(mode: currentKeepAlivePolicy.diagnosticsName)
        }
        LightweightRuntimeDiagnostics.recordPiPCheckpoint(
            reason: "PiP启动完成",
            isActive: true,
            engineRoute: pipEngineRoute.rawValue,
            keepAlivePolicy: currentKeepAlivePolicy.rawValue,
            height: clampedPiPHeight,
            audioPlaying: shouldUsePiPOnlyKeepAlive ? false : BackgroundTaskManager.shared.isPlaying,
            force: true
        )
        updateDiagnosticsPiPState()
        updateDisplaySleepDiagnostics(reason: "PiP启动完成", shouldLog: true)
        ProcessTerminationDiagnostics.recordCheckpoint(reason: "PiP启动完成")
        hidePiPAfterShortcutStartIfNeeded()
        hidePiPForCurrentSuspendedStateIfNeeded(reason: "PiP启动后已吸附")
        performDeferredShortcutPiPStopIfNeeded(reason: "PiP启动完成")
        AppDebugLogger.logRuntime("PiP did start")
        if shouldRenderClockMode { UIView.performWithoutAnimation { applyClockSurface(opening: true) } }
        checkClockPresentation("start")
        if let (size, action) = deferredClockSize, !isStoppingPiP, wantsPiPActive {
            deferredClockSize = nil
            resizeClockWindow(size, action: action)
        }
        observePiPVisibilityAfterStart(pictureInPictureController)
        #if SELF_ISLAND
        let prepareIsland = islandPresentationReady
        #else
        let prepareIsland = false
        #endif
        pipCoexistenceExperiment.schedulePostStartUpdateIfRequested(controller: pictureInPictureController, useNativePostStart: usesIOS15NativeContentRefresh, liveActivityReady: prepareIsland) { [weak self, weak pictureInPictureController] in
            guard let self, let pictureInPictureController else { return false }
            return self.pipController === pictureInPictureController && self.wantsPiPActive && !self.isStoppingPiP
                && !self.shouldUsePlayerLayerPiPCompatibility && self.currentKeepAlivePolicy == .pipOnly
        }
        maintainPiPControlsHidden(reason: "didStart completed", controller: pictureInPictureController)
        logPiPControlsTrace("didStart completed")
        samplePiPControls("didStart")
        AppDebugLogger.log("画中画弹出后，应用窗口数：\(allApplicationWindows().count)")
    }

    private func scheduleSystemPiPDirectCloseGestureRetries(reason: String) {
        let delays: [TimeInterval] = [0, 0.08, 0.2, 0.5, 1.0]
        for delay in delays {
            DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in
                guard let self, self.pipController?.isPictureInPictureActive == true else { return }
                self.installDirectCloseGestureForSystemPiPControls(reason: "\(reason) retry \(String(format: "%.2f", delay))")
            }
        }
    }

    private func scheduleLegacyCustomViewAttachRetries() {
        guard shouldUsePlayerLayerPiPCompatibility, shouldAttachCustomViewInPlayerLayerPiP else { return }
        let delays: [TimeInterval] = [0, 0.08, 0.2, 0.5, 1.0]
        for delay in delays {
            DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in
                guard
                    let self,
                    self.shouldUsePlayerLayerPiPCompatibility,
                    self.pipController?.isPictureInPictureActive == true
                else {
                    return
                }
                _ = self.attachCustomViewToPiPWindowIfAvailable(reason: "did start retry \(String(format: "%.2f", delay))")
                self.showPiPContentForOpening()
            }
        }
    }

    func pictureInPictureControllerWillStopPictureInPicture(_ pictureInPictureController: AVPictureInPictureController) {
        guard pictureInPictureController === pipController else { return }
        #if SELF_ISLAND
        resetIslandHandoff()
        #endif
        controlsRepair?.cancel()
        if clockRecovery != .stopping { finishWidgetsOnExit() }
        logPiPControlsTrace("willStop")
        pipControlsSampleWorkItem?.cancel()
        pipControlsSampleWorkItem = nil
        cancelBackingVideoJob()
        visibilityObserver.reset()
        observedStashedOrUnderLock = nil
        isStoppingMaintainedControls = true
        lastMaintainedControlsController = nil
        pipCoexistenceExperiment.cancelPendingTransition()
        // Keep the adapter's hiding policy through the closing animation. didStop restores it.
        logPiPCompetitionProbe("willStop", controller: pictureInPictureController)
        pipExpectedActiveBeforeStop = wantsPiPActive
            && !isStoppingPiP
            && !isClosingPiPFromCustomContentTap
            && pipTransitionExpectedActive != false
        removeDirectCloseGestureForSystemPiPControls()
        cancelDelayedPiPHideCountdown(reason: "悬浮窗即将停止")
        pendingPiPStartWorkItem?.cancel()
        pipStartTimeoutWorkItem?.cancel()
        pipTransitionWatchdogWorkItem?.cancel()
        cancelShortcutPiPStartRetry()
        pendingPlayerLayerAudioReleaseWorkItem?.cancel()
        pendingPlayerLayerAudioReleaseWorkItem = nil
        pendingPiPStartWorkItem = nil
        pipStartTimeoutWorkItem = nil
        pendingPlayerItemReloadWorkItem?.cancel()
        pendingPlayerItemReloadWorkItem = nil
        hasPrimedPlayerLayerPiPStart = false
        playerLayerPiPStartAudioMode = .defaultStartupMode
        shouldHidePiPAfterShortcutStart = false
        cancelShortcutPiPStopRetry()
        wantsPiPActive = false
        updatePiPAutomaticStartPolicy()
        beginPiPTransition(expectedActive: false, reason: "will stop")
        if needsLegacyPiPCompatibility {
            isStoppingPiP = true
        } else if clockRecovery != .stopping {
            isPiPActiveForUI = false
        }
        stopClockTimer()
        stopPlayerLayerActivityDisplayLink(reason: "PiP即将停止")
        updateDiagnosticsPiPState()
        updateDisplaySleepDiagnostics(reason: "PiP即将停止", shouldLog: true)
        AppDebugLogger.log("PiP will stop")
        if shouldUseVideoCallOffscreenCloseAnimation {
            movePiPSourceViewOffscreenForClosing()
        } else {
            hidePiPContentForClosing()
            preparePiPVisualSurfacesForClosing()
            movePiPSourceViewOffscreenForClosing()
        }
    }

    func pictureInPictureControllerDidStopPictureInPicture(_ pictureInPictureController: AVPictureInPictureController) {
        guard pictureInPictureController === pipController else { return }
        logPiPControlsTrace("didStop")
        retireNativeController(reason: "didStop")
        pipControlsTraceSessionID = nil
        visibilityObserver.reset()
        observedStashedOrUnderLock = nil
        isStoppingMaintainedControls = true
        lastMaintainedControlsController = nil
        endHiddenReferenceDriverSuppression()
        logPiPCompetitionProbe("didStop", controller: pictureInPictureController)
        pipCoexistenceExperiment.restore()
        hidePiPContentForClosing()
        let expectedActiveBeforeStop = pipExpectedActiveBeforeStop ?? (
            wantsPiPActive
                && !isStoppingPiP
                && !isClosingPiPFromCustomContentTap
                && pipTransitionExpectedActive != false
        )
        pipExpectedActiveBeforeStop = nil
        // `isStoppingPiP` is also used as a legacy animation state on iOS 15-18.
        // The value captured in willStop preserves whether the stop was user initiated.
        let wasExpectedStop = !expectedActiveBeforeStop || didRecoverStalePiPStop
        let stoppedMode = currentKeepAlivePolicy.diagnosticsName
        detachLegacyCustomViewIfNeeded()
        restorePiPVisualSurfaces()
        isOwnPiPConfirmedActive = false
        isStoppingPiP = false
        if clockRecovery == .stopping, UIApplication.shared.applicationState != .background,
           UIApplication.shared.isProtectedDataAvailable, pendingPiPEngineRouteAfterStop == nil,
           !isClosingPiPFromCustomContentTap, currentPiPSize == ClockSizeDraft.defaultSize {
            // A permission sheet can interrupt a resize. Never relaunch from background.
            finishPiPTransition()
            clockRecovery = .waitingForActive
            // AVKit needs to release the previous presentation before creating the next one.
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.16) { [weak self, weak pictureInPictureController] in
                guard let self, let pictureInPictureController, self.pipController === pictureInPictureController,
                      self.clockRecovery == .waitingForActive, UIApplication.shared.applicationState == .active else { return }
                self.resumeCorrectedClock()
            }
            return
        }
        isPiPActiveForUI = false
        let shouldSuppressStopNotification = !wasExpectedStop
            && KeepAliveNotificationTester.shouldSuppressPiPStoppedNotification(
                reason: "悬浮窗异常停止",
                allowWhileLocked: true
            )
        finishPiPTransition()
        finishPiPRuntimeSession(interrupted: !wasExpectedStop)
        didRetryLegacyPiPStart = false
        didRecoverStalePiPStop = false
        hasPrimedPlayerLayerPiPStart = false
        isLegacyPlayerLayerFallbackActive = false
        playerLayerPiPStartAudioMode = .defaultStartupMode
        wantsPiPActive = false
        updatePiPAutomaticStartPolicy()
        updateContinuousDiagnosticsForStableVideoCall(reason: "PiP停止完成")
        updateVisibilityDrivenContentRefresh(reason: "PiP stopped")
        resetLockScreenAudioBoost(reason: "PiP停止完成")
        BackgroundTaskManager.shared.stopPlay()
        pauseBackingPlayerIfIdle()
        releaseTransientPlayerLayerPiPAudioSession(reason: "PiP停止完成")
        PowerUsageLogger.markPiPStop()
        PowerUsageLogger.markKeepAliveStop()
        KeepAliveLogger.markPiPStopped(reason: "PiP did stop")
        if !wasExpectedStop, !shouldSuppressStopNotification {
            KeepAliveNotificationTester.schedulePiPStoppedNotification(mode: stoppedMode, reason: "悬浮窗异常停止")
        }
        endBackgroundTask()
        updateDisplaySleepDiagnostics(reason: "PiP停止完成", shouldLog: true)
        updateDiagnosticsPiPState()
        ProcessTerminationDiagnostics.recordCheckpoint(
            reason: wasExpectedStop ? "PiP正常停止" : "PiP异常停止"
        )
        AppDebugLogger.logRuntime("PiP did stop: expected=\(wasExpectedStop), stopNotificationSuppressed=\(shouldSuppressStopNotification), policy=\(stoppedMode)")
        resignForegroundAfterPiPCloseIfNeeded(reason: "PiP停止完成")
        isClosingPiPFromCustomContentTap = false
        if let pendingRoute = pendingPiPEngineRouteAfterStop {
        pendingPiPEngineRouteAfterStop = nil
            DispatchQueue.main.async { [weak self] in
                self?.applyPiPEngineRoute(pendingRoute)
            }
        }
        cancelShortcutPiPStopRetry()

    }

    func pictureInPictureController(
        _ pictureInPictureController: AVPictureInPictureController,
        restoreUserInterfaceForPictureInPictureStopWithCompletionHandler completionHandler: @escaping (Bool) -> Void
    ) {
        guard pictureInPictureController === pipController else { completionHandler(false); return }
        if isClosingPiPFromCustomContentTap || isStoppingPiP || pipTransitionExpectedActive == false {
            DiagnosticsRuntimeState.recordUserAction("自定义悬浮窗关闭PiP")
            AppDebugLogger.log("PiP restore UI requested during expected close; keep app out of foreground")
            wantsPiPActive = false
            isPiPActiveForUI = false
            shouldResignForegroundAfterPiPClose = false
            restoreForegroundWindowsHiddenForPiPCloseIfNeeded()
            updatePiPAutomaticStartPolicy()
            completionHandler(false)
            return
        }

        DiagnosticsRuntimeState.recordUserAction("系统悬浮窗控件还原App")
        AppDebugLogger.log("PiP restore UI requested by system control, suppress app foreground restore")
        wantsPiPActive = false
        isPiPActiveForUI = false
        updatePiPAutomaticStartPolicy()
        shouldResignForegroundAfterPiPClose = true
        resignForegroundAfterPiPCloseIfNeeded(reason: "系统请求恢复UI")
        completionHandler(false)
    }

    func pictureInPictureController(_ pictureInPictureController: AVPictureInPictureController, failedToStartPictureInPictureWithError error: Error) {
        guard pictureInPictureController === pipController else { return }
        logPiPControlsTrace("failedToStart")
        pipControlsTraceSessionID = nil
        logIOS15PiPStartupCheckpoint("failedToStart callback", controller: pictureInPictureController)
        if shouldLogIOS15PiPStartup {
            let systemError = error as NSError
            AppDebugLogger.logCritical("iOS15 PiP startup error: domain=\(systemError.domain), code=\(systemError.code), description=\(systemError.localizedDescription), failureReason=\(systemError.localizedFailureReason ?? "none")")
        }
        AppDebugLogger.logRuntime("PiP failed to start: \(error.localizedDescription)")
        if retryPiPStartWithLegacyControlsStyleFallbackIfNeeded(reason: "画中画启动失败：\(error.localizedDescription)") {
            return
        }
        if retryLegacyPiPStartIfNeeded(reason: "画中画启动失败：\(error.localizedDescription)") {
            return
        }
        if scheduleShortcutPiPStartRetry(reason: "画中画启动失败：\(error.localizedDescription)") {
            resetPiPStartStateAfterFailure(preservingShortcutRetry: true)
            return
        }
        resetPiPStartStateAfterFailure()
        PiPWidgetPublisher.finishStartup()
        releaseTransientPlayerLayerPiPAudioSession(reason: "PiP启动失败")
        print(error)
    }

}

private extension UIColor {
    var debugRGBAString: String {
        var red: CGFloat = 0
        var green: CGFloat = 0
        var blue: CGFloat = 0
        var alpha: CGFloat = 0
        guard getRed(&red, green: &green, blue: &blue, alpha: &alpha) else {
            return "unresolved"
        }
        return String(format: "%.2f,%.2f,%.2f,%.2f", red, green, blue, alpha)
    }
}

private final class PiPHeightEditorViewController: UIViewController {
    private let range: ClosedRange<CGFloat>
    private let step: CGFloat
    private let minimumHintText: String
    private let onChange: (CGFloat) -> Void
    private let onFinish: (CGFloat) -> Void
    private let onReset: () -> Void

    private let inputField = UITextField()
    private let slider = UISlider()
    private let initialHeight: CGFloat
    private var isUpdatingInputFieldProgrammatically = false
    private var inputFieldWidthConstraint: Constraint?

    init(
        height: CGFloat,
        range: ClosedRange<CGFloat>,
        step: CGFloat,
        minimumHintText: String,
        onChange: @escaping (CGFloat) -> Void,
        onFinish: @escaping (CGFloat) -> Void,
        onReset: @escaping () -> Void
    ) {
        self.range = range
        self.step = step
        self.minimumHintText = minimumHintText
        self.onChange = onChange
        self.onFinish = onFinish
        self.onReset = onReset
        self.initialHeight = height
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) {
        nil
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        let contentView = applyLegacyGlassSheetBackground()

        let titleLabel = UILabel()
        titleLabel.text = L10n.text("自定义悬浮窗高度", "Custom PiP Height")
        titleLabel.font = .systemFont(ofSize: 24, weight: .black)
        titleLabel.textColor = .label

        inputField.keyboardType = .decimalPad
        inputField.textAlignment = .right
        inputField.font = .monospacedDigitSystemFont(ofSize: 18, weight: .black)
        inputField.textColor = .label
        inputField.tintColor = .systemBlue
        inputField.placeholder = "44"
        inputField.borderStyle = .none
        inputField.backgroundColor = UIColor.secondarySystemGroupedBackground.withAlphaComponent(0.82)
        inputField.clearButtonMode = .whileEditing
        inputField.layer.cornerRadius = 12
        inputField.layer.cornerCurve = .continuous
        inputField.layer.borderWidth = 1
        inputField.layer.borderColor = UIColor.systemBlue.withAlphaComponent(0.28).cgColor
        inputField.clipsToBounds = true
        inputField.addTarget(self, action: #selector(handleHeightInputChange), for: .editingChanged)
        inputField.addTarget(self, action: #selector(handleHeightInputBegin), for: .editingDidBegin)
        inputField.addTarget(self, action: #selector(handleHeightInputEnd), for: [.editingDidEnd, .editingDidEndOnExit])
        inputField.inputAccessoryView = makeInputAccessoryToolbar()
        let inputLeftPadding = UIView(frame: CGRect(x: 0, y: 0, width: 4, height: 1))
        inputField.leftView = inputLeftPadding
        inputField.leftViewMode = .always

        let unitLabel = UILabel()
        unitLabel.text = "pt"
        unitLabel.font = .monospacedDigitSystemFont(ofSize: 18, weight: .black)
        unitLabel.textColor = .secondaryLabel
        unitLabel.sizeToFit()
        let unitContainer = UIView(frame: CGRect(x: 0, y: 0, width: 26, height: 24))
        unitContainer.addSubview(unitLabel)
        unitLabel.frame = CGRect(x: 0, y: 0, width: 24, height: 24)
        inputField.rightView = unitContainer
        inputField.rightViewMode = .always
        inputField.setContentHuggingPriority(.defaultHigh, for: .horizontal)
        inputField.snp.makeConstraints { make in
            inputFieldWidthConstraint = make.width.equalTo(adaptiveInputFieldWidth(for: "44")).constraint
            make.height.equalTo(36)
        }

        let headerStack = UIStackView(arrangedSubviews: [titleLabel, inputField])
        headerStack.axis = .horizontal
        headerStack.alignment = .firstBaseline
        headerStack.spacing = 12

        slider.minimumValue = Float(range.lowerBound)
        slider.maximumValue = Float(range.upperBound)
        slider.value = Float(min(max(initialHeight, range.lowerBound), range.upperBound))
        slider.minimumTrackTintColor = .systemBlue
        slider.maximumTrackTintColor = .tertiaryLabel
        slider.thumbTintColor = .systemBlue
        slider.isContinuous = true
        slider.addTarget(self, action: #selector(handleSliderChange), for: .valueChanged)
        slider.addTarget(self, action: #selector(handleSliderFinish), for: [.touchUpInside, .touchUpOutside, .touchCancel])

        let sliderContainer = makeSliderGlassContainer()
        sliderContainer.contentView.addSubview(slider)
        slider.snp.makeConstraints { make in
            make.leading.trailing.equalToSuperview().inset(18)
            make.centerY.equalToSuperview()
        }
        sliderContainer.snp.makeConstraints { make in
            make.height.equalTo(72)
        }

        let hintLabel = UILabel()
        hintLabel.text = [
            L10n.text("滑动时会实时调整已打开悬浮窗的高度", "Drag to adjust the active floating window height in real time."),
            minimumHintText,
            L10n.text("可根据自身喜好调节侧边吸附框大小", "Use it to tune the side dock size.")
        ].joined(separator: "\n")
        hintLabel.font = .systemFont(ofSize: 14, weight: .semibold)
        hintLabel.textColor = .secondaryLabel
        hintLabel.numberOfLines = 0

        let resetButton = makeGlassButton(title: L10n.text("恢复默认值 44pt", "Reset to 44 pt"), isPrimary: false)
        resetButton.addTarget(self, action: #selector(handleReset), for: .touchUpInside)

        let doneButton = makeGlassButton(title: L10n.text("完成", "Done"), isPrimary: true)
        doneButton.addTarget(self, action: #selector(handleDone), for: .touchUpInside)

        let buttonStack = UIStackView(arrangedSubviews: [resetButton, doneButton])
        buttonStack.axis = .horizontal
        buttonStack.distribution = .fillEqually
        buttonStack.spacing = 12
        buttonStack.snp.makeConstraints { make in
            make.height.equalTo(52)
        }

        let stackView = UIStackView(arrangedSubviews: [headerStack, sliderContainer, hintLabel, buttonStack])
        stackView.axis = .vertical
        stackView.spacing = 20
        contentView.addSubview(stackView)
        stackView.snp.makeConstraints { make in
            make.leading.trailing.equalTo(contentView).inset(24)
            make.top.equalTo(contentView.safeAreaLayoutGuide).offset(28)
        }

        updateValueLabel()
        updateInputField()
    }

    private func makeSliderGlassContainer() -> UIVisualEffectView {
        let effectView: UIVisualEffectView
        if #available(iOS 26.0, *) {
            let effect = UIGlassEffect(style: .regular)
            effect.isInteractive = true
            effect.tintColor = UIColor.systemBlue.withAlphaComponent(0.08)
            effectView = UIVisualEffectView(effect: effect)
        } else {
            effectView = UIVisualEffectView(effect: UIBlurEffect(style: .systemMaterial))
        }

        effectView.layer.cornerRadius = 24
        effectView.layer.cornerCurve = .continuous
        effectView.clipsToBounds = true
        effectView.contentView.backgroundColor = UIColor.secondarySystemGroupedBackground.withAlphaComponent(0.28)
        effectView.layer.borderWidth = 1
        effectView.layer.borderColor = UIColor.white.withAlphaComponent(0.22).cgColor
        return effectView
    }

    private func makeGlassButton(title: String, isPrimary: Bool) -> UIButton {
        let button = UIButton(type: .system)
        button.setTitle(title, for: .normal)
        button.titleLabel?.font = .systemFont(ofSize: 17, weight: isPrimary ? .black : .bold)
        button.tintColor = isPrimary ? .white : .systemBlue
        button.backgroundColor = isPrimary
            ? UIColor.systemBlue.withAlphaComponent(0.88)
            : UIColor.secondarySystemGroupedBackground.withAlphaComponent(0.74)
        button.layer.cornerRadius = 18
        button.layer.cornerCurve = .continuous
        button.layer.borderWidth = 1
        button.layer.borderColor = (isPrimary
            ? UIColor.white.withAlphaComponent(0.32)
            : UIColor.black.withAlphaComponent(0.46)
        ).cgColor
        button.clipsToBounds = true
        return button
    }

    private func makeInputAccessoryToolbar() -> UIToolbar {
        let toolbar = UIToolbar()
        toolbar.sizeToFit()
        let flexibleSpace = UIBarButtonItem(barButtonSystemItem: .flexibleSpace, target: nil, action: nil)
        let doneItem = UIBarButtonItem(
            title: L10n.text("完成", "Done"),
            style: .done,
            target: self,
            action: #selector(handleInputAccessoryDone)
        )
        toolbar.items = [flexibleSpace, doneItem]
        return toolbar
    }

    @objc private func handleSliderChange() {
        syncSliderToCurrentHeight(animated: false)
        updateValueLabel()
        updateInputField()
        onChange(currentHeight)
    }

    @objc private func handleSliderFinish() {
        syncSliderToCurrentHeight(animated: true)
        updateValueLabel()
        updateInputField()
        onFinish(currentHeight)
    }

    @objc private func handleHeightInputBegin() {
        updateInputFieldAppearance(isEditing: true)
    }

    @objc private func handleHeightInputChange() {
        updateInputFieldWidth(for: inputField.text ?? "44")
        guard !isUpdatingInputFieldProgrammatically, let parsedHeight = parsedInputHeight else { return }
        applyInputHeight(parsedHeight, shouldCommit: false)
    }

    @objc private func handleHeightInputEnd() {
        updateInputFieldAppearance(isEditing: false)
        guard let parsedHeight = parsedInputHeight else {
            updateInputField()
            return
        }
        applyInputHeight(parsedHeight, shouldCommit: true)
    }

    @objc private func handleInputAccessoryDone() {
        handleHeightInputEnd()
        inputField.resignFirstResponder()
    }

    @objc private func handleReset() {
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
        let defaultHeight = CGFloat(44)
        slider.setValue(Float(defaultHeight), animated: true)
        updateValueLabel()
        updateInputField()
        onReset()
    }

    @objc private func handleDone() {
        if inputField.isFirstResponder {
            if let parsedHeight = parsedInputHeight {
                applyInputHeight(parsedHeight, shouldCommit: false)
                updateInputField()
            } else {
                updateInputField()
            }
            inputField.resignFirstResponder()
        }
        onFinish(currentHeight)
        dismiss(animated: true)
    }

    private var currentHeight: CGFloat {
        let rawHeight = CGFloat(slider.value)
        let snappedHeight = (rawHeight / step).rounded() * step
        return min(max(snappedHeight, range.lowerBound), range.upperBound)
    }

    private func syncSliderToCurrentHeight(animated: Bool) {
        let snappedValue = Float(currentHeight)
        guard abs(slider.value - snappedValue) > 0.0001 else { return }
        slider.setValue(snappedValue, animated: animated)
    }

    private var parsedInputHeight: CGFloat? {
        let text = (inputField.text ?? "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: ",", with: ".")
            .replacingOccurrences(of: "pt", with: "", options: .caseInsensitive)
        guard !text.isEmpty, let value = Double(text) else { return nil }
        return CGFloat(value)
    }

    private func applyInputHeight(_ height: CGFloat, shouldCommit: Bool) {
        let snappedHeight = snappedClampedHeight(height)
        slider.setValue(Float(snappedHeight), animated: true)
        updateValueLabel()
        if shouldCommit {
            updateInputField()
            onFinish(currentHeight)
        } else {
            onChange(currentHeight)
        }
    }

    private func snappedClampedHeight(_ height: CGFloat) -> CGFloat {
        let snappedHeight = (height / step).rounded() * step
        return min(max(snappedHeight, range.lowerBound), range.upperBound)
    }

    private func formattedHeightValue(_ height: CGFloat) -> String {
        if height.truncatingRemainder(dividingBy: 1) == 0 {
            return "\(Int(height))"
        }
        return String(format: "%.1f", height)
    }

    private func updateInputField() {
        isUpdatingInputFieldProgrammatically = true
        let text = formattedHeightValue(currentHeight)
        inputField.text = text
        updateInputFieldWidth(for: text)
        isUpdatingInputFieldProgrammatically = false
    }

    private func adaptiveInputFieldWidth(for text: String) -> CGFloat {
        let displayText = text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "44" : text
        let font = inputField.font ?? .monospacedDigitSystemFont(ofSize: 18, weight: .black)
        let textWidth = (displayText as NSString).size(withAttributes: [.font: font]).width
        return min(max(ceil(textWidth) + 38, 62), 104)
    }

    private func updateInputFieldWidth(for text: String) {
        inputFieldWidthConstraint?.update(offset: adaptiveInputFieldWidth(for: text))
    }

    private func updateInputFieldAppearance(isEditing: Bool) {
        let borderColor = isEditing
            ? UIColor.systemBlue.withAlphaComponent(0.72)
            : UIColor.systemBlue.withAlphaComponent(0.28)
        inputField.layer.borderColor = borderColor.cgColor
        inputField.backgroundColor = UIColor.secondarySystemGroupedBackground.withAlphaComponent(isEditing ? 0.96 : 0.82)
    }

    private func updateValueLabel() {
        guard !inputField.isFirstResponder else { return }
        updateInputField()
    }
}

private enum PlaceholderVideoFactory {
    static func prepare(at url: URL, size: CGSize, text: String, longVideo: Bool,
                        cancelled: @escaping () -> Bool) throws {
        let fm = FileManager.default
        func isComplete(_ file: URL) -> Bool {
            guard fm.fileExists(atPath: file.path) else { return false }
            let asset = AVURLAsset(url: file)
            let duration = CMTimeGetSeconds(asset.duration)
            return duration.isFinite && duration > 0 && !asset.tracks(withMediaType: .video).isEmpty
        }
        guard !cancelled() else { throw CocoaError(.userCancelled) }
        if isComplete(url) { return }
        let staging = url.deletingLastPathComponent().appendingPathComponent(".\(UUID().uuidString).mov")
        defer { try? fm.removeItem(at: staging) }
        try makeVideo(at: staging, size: size, text: text, frameCount: longVideo ? 450 : 1,
                      frameRate: longVideo ? 30 : 10, cancelled: cancelled)
        guard !cancelled(), isComplete(staging) else { throw CocoaError(.fileWriteUnknown) }
        if fm.fileExists(atPath: url.path) {
            _ = try fm.replaceItemAt(url, withItemAt: staging)
        } else {
            try fm.moveItem(at: staging, to: url)
        }
    }

    private static func makeVideo(at url: URL, size: CGSize, text: String, frameCount: Int,
                                  frameRate: Int32, cancelled: @escaping () -> Bool) throws {
        let writer = try AVAssetWriter(outputURL: url, fileType: .mov)
        let input = AVAssetWriterInput(mediaType: .video, outputSettings: [
            AVVideoCodecKey: AVVideoCodecType.h264, AVVideoWidthKey: Int(size.width),
            AVVideoHeightKey: Int(size.height)
        ])
        let adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: input, sourcePixelBufferAttributes: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
            kCVPixelBufferWidthKey as String: Int(size.width), kCVPixelBufferHeightKey as String: Int(size.height)
        ])
        guard writer.canAdd(input), let buffer = makePixelBuffer(size: size, text: text) else {
            throw CocoaError(.fileWriteUnknown)
        }
        writer.add(input)
        guard writer.startWriting() else { throw writer.error ?? CocoaError(.fileWriteUnknown) }
        writer.startSession(atSourceTime: .zero)

        // Backpressure callbacks feed the encoder. Only the cache worker waits, with a deadline.
        let feeder = DispatchQueue(label: "com.yoroin.globalrefresh.video-encoder", qos: .userInitiated)
        let done = DispatchSemaphore(value: 0)
        let deadline = DispatchTime.now() + 8
        var frame = 0
        var finishing = false
        input.requestMediaDataWhenReady(on: feeder) {
            guard !finishing else { return }
            while input.isReadyForMoreMediaData {
                guard !cancelled(), DispatchTime.now() < deadline, writer.status == .writing,
                      adaptor.append(buffer, withPresentationTime: CMTime(value: Int64(frame), timescale: frameRate)) else {
                    finishing = true
                    if writer.status == .writing { writer.cancelWriting() }
                    done.signal()
                    return
                }
                frame += 1
                if frame == frameCount {
                    finishing = true
                    input.markAsFinished()
                    writer.endSession(atSourceTime: CMTime(value: Int64(frameCount), timescale: frameRate))
                    writer.finishWriting { done.signal() }
                    return
                }
            }
        }
        while done.wait(timeout: .now() + .milliseconds(100)) == .timedOut {
            if cancelled() || DispatchTime.now() >= deadline {
                feeder.async { if writer.status == .writing { writer.cancelWriting() } }
                throw cancelled() ? CocoaError(.userCancelled) : CocoaError(.fileWriteUnknown)
            }
        }
        guard writer.status == .completed else { throw writer.error ?? CocoaError(.fileWriteUnknown) }
    }

    private static func makePixelBuffer(size: CGSize, text: String) -> CVPixelBuffer? {
        var pixelBuffer: CVPixelBuffer?
        let attributes: [String: Any] = [
            kCVPixelBufferCGImageCompatibilityKey as String: true,
            kCVPixelBufferCGBitmapContextCompatibilityKey as String: true
        ]

        let status = CVPixelBufferCreate(
	            kCFAllocatorDefault,
	            Int(size.width),
	            Int(size.height),
	            kCVPixelFormatType_32BGRA,
	            attributes as CFDictionary,
	            &pixelBuffer
	        )
        guard status == kCVReturnSuccess, let pixelBuffer else { return nil }

        CVPixelBufferLockBaseAddress(pixelBuffer, [])
        defer { CVPixelBufferUnlockBaseAddress(pixelBuffer, []) }

        guard let context = CGContext(
            data: CVPixelBufferGetBaseAddress(pixelBuffer),
            width: Int(size.width),
            height: Int(size.height),
	            bitsPerComponent: 8,
	            bytesPerRow: CVPixelBufferGetBytesPerRow(pixelBuffer),
	            space: CGColorSpaceCreateDeviceRGB(),
	            bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue
	        ) else {
	            return nil
	        }

	        let pixelRect = CGRect(origin: .zero, size: size)
	        context.clear(pixelRect)
        context.setFillColor(UIColor.white.cgColor)
        context.fill(pixelRect)
		        if !text.isEmpty {
		            context.saveGState()
		            context.translateBy(x: 0, y: size.height)
	            context.scaleBy(x: 1, y: -1)
	            UIGraphicsPushContext(context)
	            let paragraphStyle = NSMutableParagraphStyle()
	            paragraphStyle.alignment = .center
	            paragraphStyle.lineBreakMode = .byTruncatingTail
	            let fontSize = min(max(size.height * 0.48, 18), 96)
	            let attributes: [NSAttributedString.Key: Any] = [
	                .font: UIFont.systemFont(ofSize: fontSize, weight: .bold),
	                .foregroundColor: UIColor.black,
	                .paragraphStyle: paragraphStyle
	            ]
	            let textHeight = ceil(fontSize * 1.24)
	            let horizontalInset = max(16, size.width * 0.05)
	            let rect = CGRect(
	                x: horizontalInset,
	                y: max(0, (size.height - textHeight) / 2),
	                width: max(1, size.width - horizontalInset * 2),
	                height: textHeight
	            )
	            (text as NSString).draw(in: rect, withAttributes: attributes)
	            UIGraphicsPopContext()
	            context.restoreGState()
		        }
		        return pixelBuffer
		    }

		}
