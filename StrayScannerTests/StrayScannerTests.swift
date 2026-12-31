//
//  StrayScannerTests.swift
//  StrayScannerTests
//
//  3d_exporter Simulator test. The Simulator has no camera or LiDAR, so ARKit reports
//  "unsupported" there; the test checks the capture screen and the unsupported-device path,
//  then drives captures through the real controller with synthetic depth frames: one with the
//  close-up step (mark the wound, move toward it), others skipping it, and checks the files it
//  saves. Screenshots and the saved files go to $SIMSHOT_DIR (set by the build workflow through
//  TEST_RUNNER_SIMSHOT_DIR) and to the test result attachments.
//

import XCTest
import UIKit
import SwiftUI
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

    private func listing(_ dir: URL) -> [String] {
        ((try? FileManager.default.contentsOfDirectory(atPath: dir.path)) ?? []).sorted()
    }

    private func status(_ controller: RecordSessionViewController) -> String {
        views(UILabel.self, in: controller.view).compactMap { $0.text }.joined(separator: " | ")
    }

    /// The status labels once they contain `text`, or after `seconds`.
    private func waitForStatus(_ controller: RecordSessionViewController, _ text: String, seconds: Double = 15) -> String {
        var s = status(controller)
        var waited = 0.0
        while !s.contains(text) && waited < seconds {
            wait(0.1)
            waited += 0.1
            s = status(controller)
        }
        return s
    }

    /// meta.json of a depth zip (the first entry, stored uncompressed).
    private func bundleMeta(_ zip: Data) -> [String: Any]? {
        let b = [UInt8](zip)
        guard b.count > 30, Array(b.prefix(4)) == [0x50, 0x4b, 0x03, 0x04] else { return nil }
        func le16(_ o: Int) -> Int { Int(b[o]) | Int(b[o + 1]) << 8 }
        let size = le16(18) | le16(20) << 16, n = le16(26), e = le16(28)
        let start = 30 + n + e
        guard String(decoding: b[30..<(30 + n)], as: UTF8.self) == "meta.json", start + size <= b.count else { return nil }
        return (try? JSONSerialization.jsonObject(with: Data(b[start..<(start + size)]))) as? [String: Any]
    }

    /// One more synthetic capture through the controller, skipping the close-up step when it is on;
    /// returns the status label once it reads `saved`.
    private func syntheticCapture(_ controller: RecordSessionViewController, firstFrame: Int,
                                  alreadyRequested: Bool = false, until saved: String) -> String {
        let synthetic = SyntheticCapture()
        if !alreadyRequested {
            for i in firstFrame..<(firstFrame + 10) { controller.process(depthFrame: synthetic.depthFrame(i), photo: { nil }) }
            XCTAssertTrue(controller.requestCapture())
        }
        for i in (firstFrame + 10)..<(firstFrame + 30) {
            controller.process(depthFrame: synthetic.depthFrame(i), photo: { synthetic.imagePlanes() })
        }
        if CloseupSetting.enabled {
            let s = waitForStatus(controller, "Tap wound", seconds: 5)
            XCTAssertTrue(s.contains("Tap wound"), "status label: \(s)")
            controller.fpsButtonTapped()
        }
        return waitForStatus(controller, saved)
    }

    func testCaptureScreenAndSyntheticCapture() throws {
        CaptureStorage.useAppFolder()
        CloseupSetting.enabled = true
        defer {
            CaptureStorage.useAppFolder()
            CloseupSetting.enabled = true
        }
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
        // The camera image (RGBView, tag 1 in the xib) is shown first, not the depth view.
        XCTAssertEqual(views(MetalView.self, in: controller.view).filter { !$0.isHidden }.map { $0.tag }, [1])

        // ARKit is unsupported in the Simulator: pressing the button must show the app's alert.
        let button = try XCTUnwrap(views(RecordButton.self, in: controller.view).first)
        button.buttonPressed()
        wait(1.5)
        snapshot(window, "2_button_in_simulator")
        let alert = controller.presentedViewController as? UIAlertController
        XCTAssertEqual(alert?.title, "Unsupported device")
        controller.dismiss(animated: false)
        wait(0.5)

        // One capture through the controller with synthetic frames, then the close-up step.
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

        var status = waitForStatus(controller, "Tap wound", seconds: 5)
        XCTAssertTrue(status.contains("Tap wound"), "status label: \(status)")
        XCTAssertFalse(controller.requestCapture(), "no new capture while marking")
        let skip = views(UIButton.self, in: controller.view).first { !$0.isHidden && $0.title(for: .normal) == "Skip" }
        XCTAssertNotNil(skip, "Skip button shown while marking")
        snapshot(window, "3a_mark_wound")
        XCTAssertFalse(controller.markTarget(centre: (x: -500, y: -500), edge: (x: -400, y: -500)),
                       "a mark with no depth under it is refused")
        XCTAssertTrue(self.status(controller).contains("No depth there"), "status label: \(self.status(controller))")

        // Mark the synthetic wound: centre and edge in captured-image pixels, as the overlay reports them.
        let fx = synthetic.fx, d0 = synthetic.distance
        let centre = (x: synthetic.cx + synthetic.offsetX / d0 * fx, y: synthetic.cy + synthetic.offsetY / d0 * fx)
        let edge = (x: centre.x + synthetic.radius / d0 * fx, y: centre.y)
        XCTAssertTrue(controller.markTarget(centre: centre, edge: edge))
        XCTAssertTrue(self.status(controller).contains("Move slowly"), "status label: \(self.status(controller))")
        let done = views(UIButton.self, in: controller.view).first { !$0.isHidden && $0.title(for: .normal) == "Done" }
        XCTAssertNotNil(done, "Done button shown while recording the close-up")

        // Move from 25 cm to 12 cm along the optical axis, then hold until the step stops itself.
        for k in 0..<180 {
            let d = max(0.12, 0.25 - 0.13 * Double(k) / 60)
            controller.process(depthFrame: synthetic.approachFrame(30 + k, at: d), photo: { nil })
            if k == 40 {
                wait(0.3)
                snapshot(window, "3b_closeup")
            }
            if self.status(controller).contains("Sav") { break }
        }
        var files: [URL] = []
        status = waitForStatus(controller, "Saved #1")
        files = (try? FileManager.default.contentsOfDirectory(at: docs, includingPropertiesForKeys: nil)) ?? []
        snapshot(window, "3_after_synthetic_capture")
        XCTAssertTrue(status.contains("Saved #1"), "status label: \(status)")
        XCTAssertTrue(status.contains("(15 + "), "status label: \(status)")
        XCTAssertTrue(status.contains("close-up"), "status label: \(status)")
        XCTAssertEqual(files.filter { $0.pathExtension == "jpg" }.count, 1, "\(files)")
        XCTAssertEqual(files.filter { $0.lastPathComponent.hasSuffix("_depth.zip") }.count, 1, "\(files)")
        // The zip carries a copy of the photo (stored, so its bytes appear as they are).
        let firstZip = try XCTUnwrap(files.first { $0.lastPathComponent.hasSuffix("_depth.zip") })
        let firstJpg = try XCTUnwrap(files.first { $0.pathExtension == "jpg" })
        let zipBytes = try Data(contentsOf: firstZip), jpgBytes = try Data(contentsOf: firstJpg)
        XCTAssertNotNil(zipBytes.range(of: jpgBytes), "the depth zip contains the photo")
        XCTAssertNotNil(zipBytes.range(of: Data(firstJpg.lastPathComponent.utf8)), "under the photo's name")
        XCTAssertNotNil(zipBytes.range(of: Data("closeup/depth/000.npy".utf8)), "close-up depth in the zip")
        let meta = try XCTUnwrap(bundleMeta(zipBytes), "meta.json")
        XCTAssertEqual(meta["closeup_step"] as? String, "recorded")
        let closeup = try XCTUnwrap(meta["closeup"] as? [String: Any])
        XCTAssertEqual(closeup["stop_reason"] as? String, "coverage")
        XCTAssertTrue(closeup["video"] is NSNull, "no camera images in the Simulator, so no video")
        let closeupFrames = (closeup["frames"] as? [Any])?.count ?? 0
        XCTAssertGreaterThan(closeupFrames, 10)
        XCTAssertLessThan((closeup["min_distance_m"] as? Double) ?? 1, 0.15)
        XCTAssertTrue(controller.requestCapture(), "a new capture can start once the last one is saved")
        XCTAssertFalse(dismissed)

        for file in files {
            let target = outDir.appendingPathComponent("simulator_" + file.lastPathComponent)
            try? FileManager.default.removeItem(at: target)
            try? FileManager.default.copyItem(at: file, to: target)
        }

        // A folder chosen in Settings (OneDrive on the phone, a plain folder here): later captures
        // go only there.
        let chosen = FileManager.default.temporaryDirectory.appendingPathComponent("OneDrive_test", isDirectory: true)
        try? FileManager.default.removeItem(at: chosen)
        try FileManager.default.createDirectory(at: chosen, withIntermediateDirectories: true)
        try CaptureStorage.choose(chosen)
        XCTAssertEqual(CaptureStorage.chosenFolderName, "OneDrive_test")
        XCTAssertNil(CaptureStorage.checkChosenFolder())
        XCTAssertEqual(listing(chosen), [], "the write check leaves nothing behind")

        // The shutter was already pressed above ("a new capture can start"); this one skips the close-up.
        status = syntheticCapture(controller, firstFrame: 300, alreadyRequested: true, until: "Saved #2")
        XCTAssertTrue(status.contains("Saved #2 to OneDrive_test"), "status label: \(status)")
        XCTAssertFalse(status.contains("close-up"), "status label: \(status)")
        XCTAssertTrue(status.contains("(15 frames)"), "status label: \(status)")
        let inChosen = listing(chosen)
        XCTAssertEqual(inChosen.filter { $0.hasSuffix(".jpg") }.count, 1, "\(inChosen)")
        XCTAssertEqual(inChosen.filter { $0.hasSuffix("_depth.zip") }.count, 1, "\(inChosen)")
        XCTAssertEqual(inChosen.count, 2, "\(inChosen)")
        XCTAssertEqual(listing(docs).count, 2, "nothing new in the app folder: \(listing(docs))")
        let zipName = try XCTUnwrap(inChosen.first { $0.hasSuffix("_depth.zip") })
        let zipData = try Data(contentsOf: chosen.appendingPathComponent(zipName))
        XCTAssertGreaterThan(zipData.count, 100_000)
        XCTAssertEqual(Array(zipData.prefix(4)), [0x50, 0x4b, 0x03, 0x04], "zip header")
        let skippedMeta = bundleMeta(zipData)
        XCTAssertEqual(skippedMeta?["closeup_step"] as? String, "skipped")
        XCTAssertNil(skippedMeta?["closeup"], "no close-up section when skipped")

        // The chosen folder has gone: the capture is kept on the iPhone and the screen says so.
        try FileManager.default.removeItem(at: chosen)
        status = syntheticCapture(controller, firstFrame: 400, until: "Saved #3")
        snapshot(window, "4_saved_on_iphone_instead")
        XCTAssertTrue(status.contains("Saved #3 on iPhone, not in OneDrive_test"), "status label: \(status)")
        XCTAssertEqual(listing(docs).count, 4, "\(listing(docs))")
        XCTAssertFalse(dismissed)

        // Close-up step turned off in Settings: saved straight after the burst.
        CaptureStorage.useAppFolder()
        CloseupSetting.enabled = false
        status = syntheticCapture(controller, firstFrame: 500, until: "Saved #4")
        XCTAssertTrue(status.contains("Saved #4"), "status label: \(status)")
        XCTAssertEqual(listing(docs).count, 6, "\(listing(docs))")
        let newest = try XCTUnwrap(listing(docs).filter { $0.hasSuffix("_depth.zip") }.last)
        XCTAssertEqual(bundleMeta(try Data(contentsOf: docs.appendingPathComponent(newest)))?["closeup_step"] as? String, "off")
        CloseupSetting.enabled = true

        // Settings screen with a folder chosen.
        try FileManager.default.createDirectory(at: chosen, withIntermediateDirectories: true)
        try CaptureStorage.choose(chosen)
        window.rootViewController = UIHostingController(rootView: SettingsView())
        wait(1.5)
        snapshot(window, "5_settings")
        CaptureStorage.useAppFolder()
        window.rootViewController = UIHostingController(rootView: SettingsView())
        wait(1.5)
        snapshot(window, "6_settings_default")
        try? FileManager.default.removeItem(at: chosen)
    }
}
