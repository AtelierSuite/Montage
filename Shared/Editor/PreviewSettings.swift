import Foundation
import Observation

/// How preview plays, the same in every open project and kept for next
/// time: whether large video plays from proxies, and whether safe-area
/// guides are drawn over the picture.
@MainActor
@Observable
final class PreviewSettings {
    static let shared = PreviewSettings()
    /// Posted when a setting changes, for every open project's editor.
    static let didChange = Notification.Name("PreviewSettings.DidChange")

    private static let usesProxiesKey = "Preview.UsesProxies"
    private static let showsSafeAreaGuidesKey = "Preview.ShowsSafeAreaGuides"

    var usesProxies: Bool {
        didSet {
            guard usesProxies != oldValue else { return }
            UserDefaults.standard.set(usesProxies, forKey: Self.usesProxiesKey)
            NotificationCenter.default.post(name: Self.didChange, object: self)
        }
    }

    var showsSafeAreaGuides: Bool {
        didSet {
            guard showsSafeAreaGuides != oldValue else { return }
            UserDefaults.standard.set(showsSafeAreaGuides, forKey: Self.showsSafeAreaGuidesKey)
        }
    }

    private init() {
        usesProxies = UserDefaults.standard.bool(forKey: Self.usesProxiesKey)
        showsSafeAreaGuides = UserDefaults.standard.bool(forKey: Self.showsSafeAreaGuidesKey)
    }
}
