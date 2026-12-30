//
//  StrayScannerTests.swift
//  StrayScannerTests
//
//  3d_exporter Simulator test. The Simulator has no camera or LiDAR, so ARKit reports
//  "unsupported" there; the test checks the capture screen and the unsupported-device path,
//  then drives one capture through the real controller with synthetic depth frames and checks
//  the files it saves. Screenshots and the saved files go to $SIMSHOT_DIR (set by the build
//  workflow through TEST_RUNNER_SIMSHOT_DIR) and to the test result attachments.
//

import XCTest
import UIKit
@testable import StrayScanner

@MainActor
final class ExporterSimulatorTests: XCTestCase {
    private var outDir: URL {
        let path = ProcessInfo.processInfo.environment["SIMSHOT_DIR"] ?? NSTemporaryDirectory()
        return URL(fileURLWithPath: path, isDirectory: true)
    }

    private func wait(_ seconds: Double) {
        RunLoop.main.run(until: Date().addingTimeInterval(seconds))
    }

    private func snapshot(_ window: UIWindow, _ name: String) {
        let renderer = UIGraphicsImageRenderer(bounds: window.bounds)
        let image = renderer.image { _ in
            _ = window.drawHierarchy(in: window.bounds, afterScreenUpdates: true)
        }
        try? FileManager.default.createDirectory(at: outDir, withIntermediateDirectories: true)
        try? image.pngData()?.write(to: outDir.appendingPathComponent("\(name).png"))
        let attachment = XCTAttachment(image: image)
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }

    private func views<T: UIView>(_ type: T.Type, in view: UIView) -> [T] {
        var found: [T] = []
        if let v = view as? T { found.append(v) }
        for sub in view.subviews { found += views(type, in: sub) }
        return found
    }

    func testCaptureScreenAndSyntheticCapture() throws {
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        let controller = RecordSessionViewController(nibName: "RecordSessionView",
                                                     bundle: Bundle(for: RecordSessionViewController.self))
        var dismissed = false
        controller.setDismissFunction { dismissed = true }
        window.rootViewController = controller
        window.makeKeyAndVisible()
        wait(2)
        snapshot(window, "1_capture_screen")

        let labels = views(UILabel.self, in: controller.view).compactMap { $0.text }
        XCTAssertTrue(labels.contains("Point at the target"), "status label text: \(labels)")

        // ARKit is unsupported in the Simulator: pressing the button must show the app's alert.
        let button = try XCTUnwrap(views(RecordButton.self, in: controller.view).first)
        button.buttonPressed()
        wait(1.5)
        snapshot(window, "2_button_in_simulator")
        let alert = controller.presentedViewController as? UIAlertController
        XCTAssertEqual(alert?.title, "Unsupported device")
        controller.dismiss(animated: false)
        wait(0.5)

        // One capture through the controller with synthetic frames.
        let docs = try FileManager.default.url(for: .documentDirectory, in: .userDomainMask,
                                               appropriateFor: nil, create: true)
            .appendingPathComponent("captures", isDirectory: true)
        try? FileManager.default.removeItem(at: docs)
        let synthetic = SyntheticCapture()
        for i in 0..<10 { controller.process(depthFrame: synthetic.depthFrame(i), photo: { nil }) }
        XCTAssertTrue(controller.requestCapture())
        XCTAssertFalse(controller.requestCapture(), "a second press during a capture is ignored")
        for i in 10..<30 {
            controller.process(depthFrame: synthetic.depthFrame(i), photo: { synthetic.imagePlanes() })
        }

        var files: [URL] = []
        var status = ""
        for _ in 0..<150 {
            wait(0.1)
            files = (try? FileManager.default.contentsOfDirectory(at: docs, includingPropertiesForKeys: nil)) ?? []
            status = views(UILabel.self, in: controller.view).compactMap { $0.text }.joined(separator: " | ")
            if status.contains("Saved #1") { break }
        }
        snapshot(window, "3_after_synthetic_capture")
        XCTAssertTrue(status.contains("Saved #1"), "status label: \(status)")
        XCTAssertTrue(status.contains("15 frames"), "status label: \(status)")
        XCTAssertEqual(files.filter { $0.pathExtension == "jpg" }.count, 1, "\(files)")
        XCTAssertEqual(files.filter { $0.lastPathComponent.hasSuffix("_depth.zip") }.count, 1, "\(files)")
        XCTAssertTrue(controller.requestCapture(), "a new capture can start once the last one is saved")
        XCTAssertFalse(dismissed)

        for file in files {
            let target = outDir.appendingPathComponent("simulator_" + file.lastPathComponent)
            try? FileManager.default.removeItem(at: target)
            try? FileManager.default.copyItem(at: file, to: target)
        }
    }
}
