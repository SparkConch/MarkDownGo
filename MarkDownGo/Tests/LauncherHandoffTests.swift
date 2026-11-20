import XCTest
@testable import MarkDownGoCore

/// The launcher hands off to a document window. Closing "whichever window is key" closed the
/// document that had just become key, so "new file" appeared to do nothing. Source contract, in the
/// same style as PublishContractTests (the test target has no app host).
final class LauncherHandoffTests: XCTestCase {
    private var repoRoot: URL {
        var url = URL(fileURLWithPath: #filePath)
        for _ in 0...6 {
            url.deleteLastPathComponent()
            if (try? url.appendingPathComponent("project.yml").checkResourceIsReachable()) == true { return url }
        }
        fatalError("repo root not found from \(#filePath)")
    }

    private func read(_ relative: String) throws -> String {
        try String(contentsOf: repoRoot.appendingPathComponent(relative), encoding: .utf8)
    }

    func testLauncherClosesItselfNotTheKeyWindow() throws {
        let home = try read("MarkDownGo/App/HomeView.swift")
        XCTAssertFalse(home.contains("NSApp.keyWindow?.performClose"),
                       "closing the key window closes the document that was just created")
        XCTAssertTrue(home.contains("closeHome()"), "the launcher must close its own window")
    }

    func testCloseHomeTargetsTheLauncherWindow() throws {
        let delegate = try read("MarkDownGo/App/AppDelegate.swift")
        XCTAssertTrue(delegate.contains("func closeHome()"))
        XCTAssertTrue(delegate.contains("homeWindow?.orderOut(nil)"),
                      "orderOut avoids the close bookkeeping that bounces back to the launcher")
    }

    func testSplitThicknessStaysWithinConstraintLimits() throws {
        let controller = try read("MarkDownGo/App/EditorViewController.swift")
        XCTAssertFalse(controller.contains("maximumThickness = showPreview ? .greatestFiniteMagnitude"),
                       "an unbounded constant exceeds AppKit's limit and logs a substitution warning")
    }
}
