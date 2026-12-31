//
//  StrayScannerTests.swift
//  StrayScannerTests
//
//  3d_exporter Simulator test. The Simulator has no camera or LiDAR, so ARKit reports
//  "unsupported" there; the test checks the capture screen and the unsupported-device path,
//  then drives captures through the real controller with synthetic depth frames: one with the
//  close-up step (mark the wound, move toward it), others skipping it, and checks the files it
//  saves. A second test does the same in AVF mode (Settings > Depth source > AVFoundation) with
//  synthetic photo depth and stream frames, and a third runs the Vision circle tracker on synthetic
//  camera images. Screenshots and the saved files go to $SIMSHOT_DIR (set by the build workflow through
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
        XCTAssertEqual(meta["depth_mode"] as? String, "arkit")
        XCTAssertEqual(meta["capture_api"] as? String, "ARKit")
        let closeup = try XCTUnwrap(meta["closeup"] as? [String: Any])
        XCTAssertEqual(closeup["stop_reason"] as? String, "coverage")
        XCTAssertEqual(closeup["tracking"] as? String, "arkit_pose")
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

    /// AVF mode (Settings > Depth source > AVFoundation) through the real controller: the Simulator
    /// has no LiDAR camera, so synthetic photo depth and stream frames stand in for it, and the
    /// close-up gets the wound's true image position where the Vision tracker would report it.
    func testAVFModeSyntheticCapture() throws {
        CaptureStorage.useAppFolder()
        CloseupSetting.enabled = true
        ReferencePassSetting.enabled = true
        DepthSourceSetting.current = .avf
        defer {
            DepthSourceSetting.current = .arkit
            CloseupSetting.enabled = true
            ReferencePassSetting.enabled = true
            CaptureStorage.useAppFolder()
        }
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        let controller = RecordSessionViewController(nibName: "RecordSessionView",
                                                     bundle: Bundle(for: RecordSessionViewController.self))
        var dismissed = false
        controller.setDismissFunction { dismissed = true }
        controller.simulatedReferencePass = true
        window.rootViewController = controller
        window.makeKeyAndVisible()
        wait(2)
        snapshot(window, "7_avf_capture_screen")
        var status = self.status(controller)
        XCTAssertTrue(status.contains("Point at the target") && status.contains("AVF mode"), "status label: \(status)")
        XCTAssertEqual(views(MetalView.self, in: controller.view).filter { !$0.isHidden }.map { $0.tag }, [1])

        // No LiDAR camera in the Simulator: pressing the button shows the app's alert.
        let button = try XCTUnwrap(views(RecordButton.self, in: controller.view).first)
        button.buttonPressed()
        wait(1.5)
        let alert = controller.presentedViewController as? UIAlertController
        XCTAssertEqual(alert?.title, "Unsupported device")
        XCTAssertTrue(alert?.message?.contains("AVF mode") ?? false, "\(String(describing: alert?.message))")
        controller.dismiss(animated: false)
        wait(0.5)

        let docs = try FileManager.default.url(for: .documentDirectory, in: .userDomainMask,
                                               appropriateFor: nil, create: true)
            .appendingPathComponent("captures", isDirectory: true)
        try? FileManager.default.removeItem(at: docs)
        let stream = SyntheticCapture.avfStream, photos = SyntheticCapture.avfPhoto
        for i in 0..<10 { controller.processStream(frame: stream.depthFrame(i), circle: nil) }
        XCTAssertTrue(controller.requestCapture())
        XCTAssertFalse(controller.requestCapture(), "a second press during a capture is ignored")
        for i in 0..<5 {
            XCTAssertTrue(i == 0 || self.status(controller).contains("Hold still... \(i)/5"), "status label: \(self.status(controller))")
            controller.process(photoDepth: photos.depthFrame(100 + i), photo: { photos.imagePlanes() },
                               info: ["depth_filtered": false, "depth_data_accuracy": "absolute"])
        }
        status = waitForStatus(controller, "Tap wound", seconds: 5)
        XCTAssertTrue(status.contains("Tap wound"), "status label: \(status)")
        snapshot(window, "8_avf_mark_wound")

        let d0 = stream.distance
        let centre = stream.woundCentre(at: d0)
        let edge = (x: centre.x + stream.radius / d0 * stream.fx, y: centre.y)
        XCTAssertTrue(controller.markTarget(centre: centre, edge: edge))
        XCTAssertTrue(self.status(controller).contains("Move slowly"), "status label: \(self.status(controller))")
        let done = views(UIButton.self, in: controller.view).first { !$0.isHidden && $0.title(for: .normal) == "Done" }
        XCTAssertNotNil(done, "Done button shown while recording the close-up")

        // 25 cm to 12 cm at 30 fps, with a short tracking dropout, then hold until the step stops itself.
        for k in 0..<300 {
            let d = max(0.12, 0.25 - 0.13 * Double(k) / 60)
            let lost = k >= 20 && k < 24
            controller.processStream(frame: stream.approachFrame(10 + 2 * k, at: d),
                                     circle: lost ? nil : stream.woundCentre(at: d))
            if k == 50 {
                wait(0.3)
                snapshot(window, "9_avf_closeup")
            }
            if self.status(controller).contains("Sav") || self.status(controller).contains("ARKit") { break }
        }

        // ARKit reference pass: synthetic posed ARKit frames at 60 fps, moving 25 cm to 15 cm, until
        // the 12 s limit (every 6th frame kept: 121 frames).
        status = waitForStatus(controller, "ARKit reference", seconds: 10)
        XCTAssertTrue(status.contains("ARKit reference"), "status label: \(status)")
        XCTAssertNotNil(views(UIButton.self, in: controller.view).first { !$0.isHidden && $0.title(for: .normal) == "Done" },
                        "Done button shown during the reference pass")
        let ar = SyntheticCapture()
        for k in 0..<900 {
            let d = 0.25 - 0.10 * Double(k) / 720
            controller.processReference(ar.approachFrame(3000 + k, at: d))
            if k == 30 {
                XCTAssertTrue(self.status(controller).contains("ARKit  ") && self.status(controller).contains("cm"),
                              "status label: \(self.status(controller))")
                wait(0.3)
                snapshot(window, "9b_avf_arkit_reference")
            }
            if self.status(controller).contains("Sav") { break }
        }
        status = waitForStatus(controller, "Saved #1")
        snapshot(window, "10_avf_saved")
        XCTAssertTrue(status.contains("Saved #1") && status.contains("(5 + ") && status.contains("close-up")
                      && status.contains("+ 121 ARKit"), "status label: \(status)")
        let files = (try? FileManager.default.contentsOfDirectory(at: docs, includingPropertiesForKeys: nil)) ?? []
        let zipURL = try XCTUnwrap(files.first { $0.lastPathComponent.hasSuffix("_depth.zip") }, "\(files)")
        let meta = try XCTUnwrap(bundleMeta(try Data(contentsOf: zipURL)), "meta.json")
        XCTAssertEqual(meta["capture_api"] as? String, "AVFoundation")
        XCTAssertEqual(meta["depth_source"] as? String, "builtInLiDARDepthCamera.photo.unfiltered")
        XCTAssertEqual(meta["depth_mode"] as? String, "avf")
        XCTAssertEqual(meta["depth_size"] as? [Int], [576, 768])
        XCTAssertEqual((meta["photo"] as? [String: Any])?["source"] as? String, "AVCapturePhoto.pixelBuffer")
        XCTAssertEqual((meta["photo"] as? [String: Any])?["frame_index"] as? Int, 0)
        XCTAssertEqual(meta["burst_photos"] as? Int, 5)
        let frames = try XCTUnwrap(meta["frames"] as? [[String: Any]])
        XCTAssertEqual(frames.count, 5)
        XCTAssertTrue(frames.allSatisfy { $0["camera_to_world"] is NSNull && $0["tracking_state"] is NSNull && $0["confidence"] is NSNull },
                      "AVF frames have no pose, tracking state or confidence")
        XCTAssertTrue((meta["guidance"] as? [String: Any])?["all_tracking_normal"] is NSNull)
        XCTAssertEqual(meta["closeup_step"] as? String, "recorded")
        let closeup = try XCTUnwrap(meta["closeup"] as? [String: Any])
        XCTAssertEqual(closeup["tracking"] as? String, "vision")
        XCTAssertEqual(closeup["stop_reason"] as? String, "coverage")
        XCTAssertEqual(closeup["depth_size"] as? [Int], [240, 320])
        XCTAssertEqual(closeup["image_size"] as? [Int], [1440, 1920])
        XCTAssertLessThan((closeup["min_distance_m"] as? Double) ?? 1, 0.15)
        let closeupFrames = try XCTUnwrap(closeup["frames"] as? [[String: Any]])
        XCTAssertGreaterThan(closeupFrames.count, 10)
        XCTAssertEqual((closeupFrames.first?["circle_image"] as? [Double])?.count, 3)
        XCTAssertTrue(closeupFrames.contains { $0["circle_image"] is NSNull }, "the dropout is recorded as null")
        XCTAssertEqual(meta["arkit_reference_step"] as? String, "recorded")
        let reference = try XCTUnwrap(meta["arkit_reference"] as? [String: Any])
        XCTAssertEqual(reference["capture_api"] as? String, "ARKit")
        XCTAssertEqual(reference["stop_reason"] as? String, "time_limit")
        XCTAssertEqual(reference["depth_size"] as? [Int], [192, 256])
        XCTAssertEqual(reference["image_size"] as? [Int], [1440, 1920])
        XCTAssertEqual(reference["all_tracking_normal"] as? Bool, true)
        XCTAssertEqual((reference["settings"] as? [String: Any])?["depth_step"] as? Int, 6)
        let referenceFrames = try XCTUnwrap(reference["frames"] as? [[String: Any]])
        XCTAssertEqual(referenceFrames.count, 121)
        XCTAssertTrue(referenceFrames.allSatisfy { ($0["camera_to_world"] as? [[Double]])?.count == 4 },
                      "reference frames carry ARKit poses")
        XCTAssertEqual(referenceFrames.first?["depth"] as? String, "arkit_reference/depth/000.npy")
        for file in files {
            let target = outDir.appendingPathComponent("simulator_avf_" + file.lastPathComponent)
            try? FileManager.default.removeItem(at: target)
            try? FileManager.default.copyItem(at: file, to: target)
        }

        // Second capture, close-up skipped.
        XCTAssertTrue(controller.requestCapture())
        for i in 0..<5 {
            controller.process(photoDepth: photos.depthFrame(200 + i), photo: { photos.imagePlanes() })
        }
        status = waitForStatus(controller, "Tap wound", seconds: 5)
        XCTAssertTrue(status.contains("Tap wound"), "status label: \(status)")
        controller.fpsButtonTapped()
        status = waitForStatus(controller, "Saved #2")
        XCTAssertTrue(status.contains("Saved #2") && status.contains("(5 photos)"), "status label: \(status)")

        // Third capture: Done during the close-up, then Done during the reference pass after 13
        // ARKit frames (3 kept).
        XCTAssertTrue(controller.requestCapture())
        for i in 0..<5 {
            controller.process(photoDepth: photos.depthFrame(300 + i), photo: { photos.imagePlanes() })
        }
        status = waitForStatus(controller, "Tap wound", seconds: 5)
        controller.processStream(frame: stream.depthFrame(3999), circle: nil)
        XCTAssertTrue(controller.markTarget(centre: centre, edge: edge))
        for k in 0..<6 {
            controller.processStream(frame: stream.approachFrame(4000 + 2 * k, at: 0.25), circle: stream.woundCentre(at: 0.25))
        }
        controller.fpsButtonTapped()
        status = waitForStatus(controller, "ARKit reference", seconds: 10)
        XCTAssertTrue(status.contains("ARKit reference"), "status label: \(status)")
        for k in 0..<13 { controller.processReference(ar.approachFrame(6000 + k, at: 0.25)) }
        controller.fpsButtonTapped()
        status = waitForStatus(controller, "Saved #3")
        XCTAssertTrue(status.contains("Saved #3") && status.contains("+ 3 ARKit"), "status label: \(status)")

        // A photo without depth fails that capture and says why.
        XCTAssertTrue(controller.requestCapture())
        controller.process(photoDepth: nil, photo: { photos.imagePlanes() })
        status = waitForStatus(controller, "Save failed")
        XCTAssertTrue(status.contains("came without depth"), "status label: \(status)")
        XCTAssertFalse(dismissed)

        window.rootViewController = UIHostingController(rootView: SettingsView())
        wait(1.5)
        snapshot(window, "11_settings_avf")
    }

    /// Vision's tracker on synthetic camera images: a dark disc on a textured surface that moves and
    /// grows, as when the phone approaches. Skipped where Vision cannot run (some Simulators).
    func testVisionCircleTracker() throws {
        let cols = 960, rows = 720
        func texture(_ u: Double, _ v: Double) -> UInt8 {
            if u * u + v * v < 50 * 50 { return 40 }
            let a = Int((u / 14).rounded(.down)), b = Int((v / 14).rounded(.down))
            var h = UInt32(truncatingIfNeeded: (a &* 73856093) ^ (b &* 19349663))
            h = (h ^ (h >> 13)) &* 0x5bd1e995
            let value = 90 + Double(h % 120) + 25 * sin(u / 5) * cos(v / 7)
            return UInt8(min(max(value, 0), 255))
        }
        func image(cx: Double, cy: Double, scale: Double) -> CVPixelBuffer? {
            var pb: CVPixelBuffer?
            let attrs = [kCVPixelBufferIOSurfacePropertiesKey as String: [String: Any]()] as CFDictionary
            guard CVPixelBufferCreate(kCFAllocatorDefault, cols, rows, kCVPixelFormatType_420YpCbCr8BiPlanarFullRange,
                                      attrs, &pb) == kCVReturnSuccess, let pb else { return nil }
            CVPixelBufferLockBaseAddress(pb, [])
            defer { CVPixelBufferUnlockBaseAddress(pb, []) }
            let r0 = CVPixelBufferGetBytesPerRowOfPlane(pb, 0), r1 = CVPixelBufferGetBytesPerRowOfPlane(pb, 1)
            let y0 = CVPixelBufferGetBaseAddressOfPlane(pb, 0)!.assumingMemoryBound(to: UInt8.self)
            let c0 = CVPixelBufferGetBaseAddressOfPlane(pb, 1)!.assumingMemoryBound(to: UInt8.self)
            for y in 0..<rows {
                for x in 0..<cols { y0[y * r0 + x] = texture((Double(x) - cx) / scale, (Double(y) - cy) / scale) }
            }
            for y in 0..<(rows / 2) { for x in 0..<cols { c0[y * r1 + x] = 128 } }
            return pb
        }
        let tracker = CircleTracker()
        var errors: [Double] = []
        for t in 0..<16 {
            let s = 1 + 0.04 * Double(t), cx = 400 + 6 * Double(t), cy = 380 - 3 * Double(t)
            let pb = try XCTUnwrap(image(cx: cx, cy: cy, scale: s))
            if t == 0 { tracker.start(centre: (x: cx, y: cy), radius: 50, imageRows: rows, imageCols: cols) }
            let found = tracker.track(pb)
            if let e = tracker.lastError { throw XCTSkip("Vision tracking does not run here: \(e)") }
            if let found { errors.append(((found.x - cx) * (found.x - cx) + (found.y - cy) * (found.y - cy)).squareRoot()) }
        }
        print("Vision circle tracker: \(errors.count) of 16 frames, errors \(errors.map { Int($0.rounded()) }) px")
        XCTAssertGreaterThanOrEqual(errors.count, 8, "frames tracked")
        XCTAssertLessThan(errors.max() ?? 1e9, 25, "centre error in pixels")
    }
}
