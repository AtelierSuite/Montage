#if DEBUG
import UIKit

/// Opens `-ScreenshotOpen <file name>` from the app's documents for the App
/// Store screenshots, as if picked in the browser: the iOS 27 simulators'
/// browser lists none of the app's own files.
enum ScreenshotDocument {
    @MainActor static func openIfRequested() {
        guard let name = UserDefaults.standard.string(forKey: "ScreenshotOpen") else { return }
        let url = URL.documentsDirectory.appendingPathComponent(name)
        let controllers = UIApplication.shared.connectedScenes
            .compactMap { $0 as? UIWindowScene }
            .flatMap(\.windows)
            .compactMap(\.rootViewController)
            .flatMap(descendants)
        guard let browser = controllers.lazy.compactMap({ $0 as? UIDocumentBrowserViewController }).first else { return }
        DispatchQueue.main.asyncAfter(deadline: .now() + 1) {
            browser.delegate?.documentBrowser?(browser, didPickDocumentsAt: [url])
        }
    }

    @MainActor private static func descendants(of controller: UIViewController) -> [UIViewController] {
        var found = [controller]
        found += controller.children.flatMap(descendants)
        if let presented = controller.presentedViewController { found += descendants(of: presented) }
        return found
    }
}
#endif
