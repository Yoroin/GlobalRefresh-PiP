//
//  AppDelegate.swift
//  pip_swift
//
//  Created by 无夜之星辰 on 2021/5/26.
//

import UIKit

@main
class AppDelegate: UIResponder, UIApplicationDelegate {
    
    func application(_ application: UIApplication, didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]?) -> Bool {
        // Override point for customization after application launch.
        DiagnosticsResetManager.applyDiagnosticsDefaultsIfBuildChanged()
        DiagnosticsResetManager.stopDiagnosticsIfDebugModeDisabled()
        AppDebugLogger.trimOnLaunch()
        AppDebugLogger.registerBackgroundFlush()
        PiPWidgetPublisher.recoverPreviousWindow()
        CacheCleanupManager.cleanOnLaunch()
        GeneratedPiPVideoCache.prepareForLaunch()
        KeepAliveModeText.migrateDefaultToLowPowerPiPIfNeeded()
        LightweightRuntimeDiagnostics.start()
        FrameStutterMonitor.startIfNeeded()
        KeepAliveNotificationTester.sanitizeOnLaunch()
        PiPShortcutRuntimeRegistration.warmUpProviderIfAvailable()
        if AppDebugLogger.isDebugModeEnabled {
            DiagnosticsRuntimeState.startAppStateTracking()
            DiagnosticsRuntimeState.refreshAppState()
            MetricKitLogger.shared.start()
            DebugDiagnosticsMonitor.setEnabled(true)
            ProcessTerminationDiagnostics.prepareForLaunch()
        }
        return true
    }

    func applicationProtectedDataDidBecomeAvailable(_ application: UIApplication) {
        PiPWidgetPublisher.recoverPreviousWindow()
    }

    func application(_ app: UIApplication, open url: URL, options: [UIApplication.OpenURLOptionsKey: Any] = [:]) -> Bool {
        PiPShortcutActionCenter.request(from: url)
    }
    
    // MARK: UISceneSession Lifecycle
    
    func application(_ application: UIApplication, configurationForConnecting connectingSceneSession: UISceneSession, options: UIScene.ConnectionOptions) -> UISceneConfiguration {
        // Called when a new scene session is being created.
        // Use this method to select a configuration to create the new scene with.
        return UISceneConfiguration(name: "Default Configuration", sessionRole: connectingSceneSession.role)
    }
    
    func application(_ application: UIApplication, didDiscardSceneSessions sceneSessions: Set<UISceneSession>) {
        // Called when the user discards a scene session.
        // If any sessions were discarded while the application was not running, this will be called shortly after application:didFinishLaunchingWithOptions.
        // Use this method to release any resources that were specific to the discarded scenes, as they will not return.
    }
    
    
}
