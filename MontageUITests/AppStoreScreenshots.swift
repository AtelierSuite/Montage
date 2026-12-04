import XCTest

/// Stages and captures the App Store screenshots.
///
/// Driven by `Assets/App Store/capture.sh`, which seeds the projects these
/// open and says where to write through `SCREENSHOT_DIR` and which language to
/// use through `SCREENSHOT_LANGUAGE`. Without them the tests skip, so they stay
/// out of the way of an ordinary test run.
@MainActor
final class AppStoreScreenshots: XCTestCase {
    private enum Stage {
        /// The editor as it opens.
        case editor
        /// The library, over the editor where it isn't beside it.
        case library
        /// The preview floating over the editor, picture in picture.
        case floatingPreview
        /// The export options.
        case export
        /// The inspector, for the clip the app selected.
        case inspector
        /// The selected clip's mosaic, in the inspector and outlined in the preview.
        case mosaic
    }

    private struct Shot {
        let name: String
        var stage = Stage.editor
        var isLandscape = false
        /// Where the playhead is put, in seconds.
        var time = 0.0
        /// The clip the app selects at the playhead: text, image, mosaic or narration.
        var select: String?
    }

    private static let project = ["en": "Horizons", "ja": "ホライズン"]

    private static let iPhoneShots = [
        Shot(name: "01-timeline", time: 12),
        Shot(name: "02-library", stage: .library, time: 24),
        Shot(name: "03-landscape", isLandscape: true, time: 127),
        Shot(name: "04-float", stage: .floatingPreview, time: 168),
        Shot(name: "05-export", stage: .export, time: 250),
        Shot(name: "06-mosaic", stage: .mosaic, time: 220, select: "mosaic"),
    ]

    private static let iPadShots = [
        Shot(name: "01-timeline", time: 24),
        Shot(name: "02-layers", time: 127, select: "image"),
        Shot(name: "03-float", stage: .floatingPreview, time: 168),
        Shot(name: "04-export", stage: .export, time: 250),
        Shot(name: "05-titles", stage: .inspector, time: 12, select: "text"),
        Shot(name: "06-mosaic", stage: .mosaic, time: 220, select: "mosaic"),
    ]

    private var directory: URL!
    private var language = "en"
    private var app: XCUIApplication!

    override func setUp() async throws {
        continueAfterFailure = false
        let environment = ProcessInfo.processInfo.environment
        guard let path = environment["SCREENSHOT_DIR"], !path.isEmpty else {
            throw XCTSkip("run through Assets/App Store/capture.sh")
        }
        directory = URL(fileURLWithPath: path)
        language = environment["SCREENSHOT_LANGUAGE"] ?? "en"
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    }

    func testScreens() throws {
        defer { XCUIDevice.shared.orientation = .portrait }
        let shots = UIDevice.current.userInterfaceIdiom == .pad ? Self.iPadShots : Self.iPhoneShots
        for shot in shots {
            XCUIDevice.shared.orientation = shot.isLandscape ? .landscapeLeft : .portrait
            let name = try XCTUnwrap(Self.project[language])
            launch(name, at: shot.time, selecting: shot.select)
            // The still is where the app stages the shot's playhead and selection.
            _ = app.otherElements["screenshotStill"].waitForExistence(timeout: 20)
            stage(shot.stage)
            // The still standing in for the preview, where it isn't covered.
            _ = app.otherElements["screenshotStill"].waitForExistence(timeout: 20)
            // Let sheets, thumbnails and the floating preview settle.
            Thread.sleep(forTimeInterval: 3)
            let file = directory.appendingPathComponent("\(shot.name).png")
            try XCUIScreen.main.screenshot().pngRepresentation.write(to: file)
            if ProcessInfo.processInfo.environment["SCREENSHOT_HIERARCHY"] != nil {
                try app.debugDescription.write(
                    to: directory.appendingPathComponent("\(shot.name).txt"), atomically: true, encoding: .utf8
                )
            }
        }
    }

    // MARK: - Steps

    /// Opened by the app itself (see `ScreenshotDocument`), with a still in
    /// place of the preview (see `ScreenshotStill`), as the simulator can't
    /// list the app's files or play a project.
    private func launch(_ name: String, at time: Double, selecting select: String?) {
        app = XCUIApplication()
        let locale = language == "ja" ? "ja_JP" : "en_US"
        app.launchArguments += ["-AppleLanguages", "(\(language))", "-AppleLocale", locale]
        app.launchArguments += ["-ScreenshotOpen", "\(name).montage"]
        app.launchArguments += ["-ScreenshotStill", "YES", "-ScreenshotTime", "\(time)"]
        if let select { app.launchArguments += ["-ScreenshotSelect", select] }
        app.launch()
        XCTAssertTrue(app.buttons["more"].waitForExistence(timeout: 20), "\(name) never opened")
        // The library's thumbnails and the timeline come in after the editor.
        Thread.sleep(forTimeInterval: 2)
    }

    private func stage(_ stage: Stage) {
        switch stage {
        case .editor:
            break
        case .library:
            tap(app.buttons[localized("Library", "ライブラリ")])
        case .floatingPreview:
            tap(app.buttons[localized("Float Preview", "プレビューをフローティング表示")])
        case .export:
            tap(app.buttons["more"])
            tap(app.buttons[localized("Export", "書き出す")])
            // With the formats open: MP4 and AVI.
            let format = localized("Format", "フォーマット")
            tap(app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", format)))
        case .inspector:
            hideSidebar()
            tap(app.buttons["slider.horizontal.3"])
        case .mosaic:
            hideSidebar()
            tap(app.buttons["slider.horizontal.3"])
            // Down the inspector, whose rows come into being as they scroll
            // into view, to the mosaic's mask, already being edited in the preview.
            let inspector = app.collectionViews.containing(
                NSPredicate(format: "label == %@", localized("Keyframes", "キーフレーム"))
            ).firstMatch
            XCTAssertTrue(inspector.waitForExistence(timeout: 5), "no inspector")
            let editInPreview = app.switches[localized("Edit in Preview", "プレビューで編集")].firstMatch
            // By its right edge, clear of the sliders, which take a swipe as their own.
            let bottom = inspector.coordinate(withNormalizedOffset: CGVector(dx: 0.97, dy: 0.85))
            let top = inspector.coordinate(withNormalizedOffset: CGVector(dx: 0.97, dy: 0.2))
            for _ in 0..<20 where !(editInPreview.exists && editInPreview.isHittable) {
                bottom.press(forDuration: 0.05, thenDragTo: top)
            }
            XCTAssertTrue(editInPreview.exists, "no mask to edit")
            // On the iPhone, where the inspector is a sheet the swipes pulled
            // up over the preview, back down to half the screen, by its top
            // edge, just below the status bar.
            if UIDevice.current.userInterfaceIdiom == .phone {
                // First the mosaic's heading up to the sheet's top, so it's
                // what shows once the sheet is down: dragged slowly and held,
                // not swiped, so it scrolls that far and no further.
                let heading = app.staticTexts[localized("Mosaic", "モザイク")].firstMatch
                let distance = (heading.frame.minY - app.frame.height * 0.09) / app.frame.height
                let start = app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.85))
                start.press(
                    forDuration: 0.1, thenDragTo: app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.85 - distance)),
                    withVelocity: .slow, thenHoldForDuration: 0.5
                )
                let top = app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.075))
                top.press(
                    forDuration: 0.1, thenDragTo: app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.55)),
                    withVelocity: .slow, thenHoldForDuration: 0.3
                )
            }
        }
    }

    /// On the iPad, the library out of the way, leaving the preview room
    /// beside the inspector.
    private func hideSidebar() {
        let hideSidebar = app.buttons.matching(
            NSPredicate(format: "label IN %@", ["Hide Sidebar", "サイドバーを非表示", "サイドバーを隠す"])
        ).firstMatch
        if hideSidebar.exists {
            hideSidebar.tap()
        }
    }

    /// A label as the app shows it in the language being captured.
    private func localized(_ english: String, _ japanese: String) -> String {
        language == "ja" ? japanese : english
    }

    private func tap(_ query: XCUIElementQuery) {
        tap(query.firstMatch)
    }

    private func tap(_ element: XCUIElement) {
        XCTAssertTrue(element.waitForExistence(timeout: 5), "missing \(element)")
        element.tap()
    }
}
