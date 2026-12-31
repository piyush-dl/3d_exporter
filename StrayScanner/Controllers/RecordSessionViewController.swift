//
//  RecordSessionViewController.swift
//  Stray Scanner, modified as "3d_exporter"
//
//  Created by Kenneth Blomqvist on 11/28/20.
//  Copyright © 2020 Stray Robots. All rights reserved.
//
//  3d_exporter: every press of the record button saves one capture instead of a video:
//    Documents/captures/<id>.jpg        720x720 photo cut from ARFrame.capturedImage
//    Documents/captures/<id>_depth.zip  depth bundle, format "dshp-depth-bundle" v1, which also
//                                       holds a copy of <id>.jpg so one file is the whole capture:
//                                       raw Float32 sceneDepth in metres, confidence,
//                                       intrinsics and poses for up to 7 frames before
//                                       the photo frame, the photo frame and 7 after.
//  After the photo, the close-up step (Settings can turn it off): the user taps the wound centre and
//  drags to its edge, then moves the phone slowly toward it; depth, confidence, poses (every 3rd ARKit
//  frame) and an HEVC video go into the same zip under closeup/ until the marked disc is covered by
//  enough close, high-confidence depth, depth fails up close, 8 s pass, or the user taps Done.
//  By default the files are visible in the Files app under On My iPhone > 3d_exporter > captures.
//  Settings (gear on the home screen) can point captures to another folder once (On My iPhone or
//  iCloud Drive; iOS greys out OneDrive and other third-party providers for folder picking);
//  every capture after that is saved only there (see CaptureStorage).
//  Settings > Depth source can switch to AVFoundation ("AVF mode"): each capture is then 5 photos with
//  unfiltered LiDAR photo depth (no confidence or camera poses), and the close-up step follows the
//  marked circle in the camera image (Vision) and records the synchronised 30 fps depth stream.
//  After an AVF-mode close-up comes the ARKit reference pass (Settings can turn it off): the AVF
//  session stops, ARKit records posed sceneDepth (every 6th frame) and an HEVC video of the same wound
//  for up to 12 s under arkit_reference/, then AVF restarts. A PC script matches the two videos to
//  place the AVF close-up frames in ARKit's world.
//

import Foundation
import UIKit
import Metal
import ARKit
import AVFoundation
import Vision
import CoreVideo
import ImageIO
import CoreGraphics
import simd

let FpsDividers: [Int] = [1, 2, 4, 12, 60]
let AvailableFpsSettings: [Int] = FpsDividers.map { Int(60 / $0) }
let FpsUserDefaultsKey: String = "FPS"

class MetalView : UIView {
    override class var layerClass: AnyClass {
        get {
            return CAMetalLayer.self
        }
    }
    override var layer: CAMetalLayer {
        return super.layer as! CAMetalLayer
    }
}

// BEGIN depth-bundle-core
// Uses only Foundation, simd, CoreVideo, ImageIO and CoreGraphics: the build workflow compiles and
// tests this block on its own on macOS before building the app.

struct DepthBundleError: LocalizedError {
    let message: String
    init(_ message: String) { self.message = message }
    var errorDescription: String? { message }
}

struct DepthBundleFrame {
    var depth: Data            // Float32 metres, rows * cols, row-major, row padding removed
    var confidence: Data?      // UInt8 0/1/2, rows * cols, or nil
    var rows: Int
    var cols: Int
    var timestamp: Double
    var intrinsics: [[Double]]     // rows of the 3x3 matrix, pixels of the captured image
    var cameraToWorld: [[Double]]  // rows of ARCamera.transform, ARKit axes, unchanged; noPose if untracked
    var trackingState: String?     // nil when the capture API does not track the camera

    /// Pose of a frame from a capture API without camera tracking; written to meta.json as null.
    static let noPose: [[Double]] = Array(repeating: Array(repeating: Double.nan, count: 4), count: 4)
    static let identityPose: [[Double]] = [[1, 0, 0, 0], [0, 1, 0, 0], [0, 0, 1, 0], [0, 0, 0, 1]]
}

/// Which API produced the frames and the photo; written to meta.json.
struct CaptureSource {
    var captureAPI = "ARKit"
    var depthSource = "sceneDepth"
    var photoSource = "capturedImage"
}

/// Photo = captured image rotated 90 degrees clockwise to portrait, centre-cropped to a square,
/// resized to outSize. photoFromSource maps a source pixel centre to a photo pixel centre
/// (pixel (0, 0) is the centre of the top-left pixel), as in the spec, section 5.3.
struct PhotoGeometry {
    let sourceRows: Int
    let sourceCols: Int
    let outSize: Int
    let s: Double
    let a: Double
    let b: Double

    init(sourceRows: Int, sourceCols: Int, outSize: Int) {
        self.sourceRows = sourceRows
        self.sourceCols = sourceCols
        self.outSize = outSize
        let h = Double(sourceRows), w = Double(sourceCols)
        let crop = (w - h) / 2
        s = Double(outSize) / h
        a = s * (h - 1) + (s - 1) / 2
        b = -s * crop + (s - 1) / 2
    }

    // x_photo = a - s * y_src, y_photo = s * x_src + b
    var photoFromSource: [[Double]] { [[0, -s, a], [s, 0, b], [0, 0, 1]] }

    @inline(__always) func sourcePoint(_ u: Double, _ v: Double) -> (x: Double, y: Double) {
        ((v - b) / s, (a - u) / s)
    }
}

/// Minimal zip writer, entries stored without compression (any zip reader accepts it).
struct StoredZip {
    private var body = Data()
    private var central = Data()
    private var entries: UInt16 = 0
    private let dosTime: UInt16
    private let dosDate: UInt16

    init(date: Date = Date()) {
        let c = Calendar(identifier: .gregorian).dateComponents(in: TimeZone.current, from: date)
        // Split into typed steps: the one-line form times out the type checker on slower Macs.
        let year: Int = min(max((c.year ?? 1980) - 1980, 0), 127)
        let month: Int = c.month ?? 1, day: Int = c.day ?? 1
        let hour: Int = c.hour ?? 0, minute: Int = c.minute ?? 0, second: Int = c.second ?? 0
        let datePart: Int = (year << 9) | (month << 5) | day
        let timePart: Int = (hour << 11) | (minute << 5) | (second / 2)
        dosDate = UInt16(datePart)
        dosTime = UInt16(timePart)
    }

    private static let crcTable: [UInt32] = (0..<256).map { i -> UInt32 in
        var c = UInt32(i)
        for _ in 0..<8 { c = (c & 1) != 0 ? (0xEDB88320 ^ (c >> 1)) : (c >> 1) }
        return c
    }

    static func crc32(_ data: Data) -> UInt32 {
        var c: UInt32 = 0xFFFFFFFF
        data.withUnsafeBytes { (buf: UnsafeRawBufferPointer) in
            for byte in buf { c = crcTable[Int((c ^ UInt32(byte)) & 0xFF)] ^ (c >> 8) }
        }
        return c ^ 0xFFFFFFFF
    }

    private static func le16(_ d: inout Data, _ v: UInt16) {
        d.append(UInt8(v & 0xFF)); d.append(UInt8(v >> 8))
    }

    private static func le32(_ d: inout Data, _ v: UInt32) {
        for shift in [0, 8, 16, 24] as [UInt32] { d.append(UInt8((v >> shift) & 0xFF)) }
    }

    mutating func add(_ name: String, _ data: Data) {
        let nameBytes = Data(name.utf8)
        let crc = StoredZip.crc32(data)
        let size = UInt32(data.count)
        let offset = UInt32(body.count)

        var local = Data()
        StoredZip.le32(&local, 0x04034b50)
        StoredZip.le16(&local, 20)          // version needed
        StoredZip.le16(&local, 0)           // flags
        StoredZip.le16(&local, 0)           // method: stored
        StoredZip.le16(&local, dosTime)
        StoredZip.le16(&local, dosDate)
        StoredZip.le32(&local, crc)
        StoredZip.le32(&local, size)
        StoredZip.le32(&local, size)
        StoredZip.le16(&local, UInt16(nameBytes.count))
        StoredZip.le16(&local, 0)           // extra length
        local.append(nameBytes)
        body.append(local)
        body.append(data)

        var entry = Data()
        StoredZip.le32(&entry, 0x02014b50)
        StoredZip.le16(&entry, 20)          // version made by
        StoredZip.le16(&entry, 20)          // version needed
        StoredZip.le16(&entry, 0)
        StoredZip.le16(&entry, 0)
        StoredZip.le16(&entry, dosTime)
        StoredZip.le16(&entry, dosDate)
        StoredZip.le32(&entry, crc)
        StoredZip.le32(&entry, size)
        StoredZip.le32(&entry, size)
        StoredZip.le16(&entry, UInt16(nameBytes.count))
        StoredZip.le16(&entry, 0)           // extra length
        StoredZip.le16(&entry, 0)           // comment length
        StoredZip.le16(&entry, 0)           // disk number
        StoredZip.le16(&entry, 0)           // internal attributes
        StoredZip.le32(&entry, 0)           // external attributes
        StoredZip.le32(&entry, offset)
        entry.append(nameBytes)
        central.append(entry)
        entries += 1
    }

    func finished() -> Data {
        var out = body
        out.append(central)
        StoredZip.le32(&out, 0x06054b50)
        StoredZip.le16(&out, 0)
        StoredZip.le16(&out, 0)
        StoredZip.le16(&out, entries)
        StoredZip.le16(&out, entries)
        StoredZip.le32(&out, UInt32(central.count))
        StoredZip.le32(&out, UInt32(body.count))
        StoredZip.le16(&out, 0)
        return out
    }
}

enum DepthBundleWriter {
    /// Wraps packed row-major bytes in a NumPy .npy v1.0 container.
    /// descr: "<f4" for Float32 depth, "|u1" for UInt8 confidence.
    static func npy(_ body: Data, descr: String, rows: Int, cols: Int) -> Data {
        var header = "{'descr': '\(descr)', 'fortran_order': False, 'shape': (\(rows), \(cols)), }"
        let unpadded = 10 + header.utf8.count + 1
        header += String(repeating: " ", count: (64 - unpadded % 64) % 64) + "\n"
        var out = Data([0x93, 0x4E, 0x55, 0x4D, 0x50, 0x59, 0x01, 0x00])
        let len = UInt16(header.utf8.count)
        out.append(contentsOf: [UInt8(len & 0xFF), UInt8(len >> 8)])
        out.append(Data(header.utf8))
        out.append(body)
        return out
    }

    // simd matrices are column-major: m[column][row].
    static func matrixRows(_ m: simd_float3x3) -> [[Double]] {
        (0..<3).map { r in (0..<3).map { c in Double(m[c][r]) } }
    }

    static func matrixRows(_ m: simd_float4x4) -> [[Double]] {
        (0..<4).map { r in (0..<4).map { c in Double(m[c][r]) } }
    }

    private static func allFinite(_ m: [[Double]]) -> Bool {
        m.allSatisfy { $0.allSatisfy { $0.isFinite } }
    }

    // JSONSerialization raises an Objective-C exception on NaN, so non-finite values become null.
    private static func number(_ v: Double) -> Any { v.isFinite ? v : NSNull() }

    private static func matrixOrNull(_ m: [[Double]]) -> Any { allFinite(m) ? m : NSNull() }

    private static func stringOrNull(_ s: String?) -> Any { s.map { $0 as Any } ?? NSNull() }

    /// Intrinsics given for an image of size `reference`, for the same view at `size` (pixel-centre
    /// rule, as the pipeline's depth_intrinsics: c' = (c + 0.5) * s - 0.5).
    static func scaleIntrinsics(_ k: [[Double]], reference: (cols: Int, rows: Int),
                                to size: (cols: Int, rows: Int)) throws -> [[Double]] {
        guard k.count == 3, k.allSatisfy({ $0.count == 3 }), reference.cols > 0, reference.rows > 0,
              size.cols > 0, size.rows > 0 else {
            throw DepthBundleError("intrinsics are not a 3x3 matrix for a known image size")
        }
        let sx = Double(size.cols) / Double(reference.cols), sy = Double(size.rows) / Double(reference.rows)
        return [[k[0][0] * sx, k[0][1] * sx, (k[0][2] + 0.5) * sx - 0.5],
                [k[1][0] * sy, k[1][1] * sy, (k[1][2] + 0.5) * sy - 0.5],
                [0, 0, 1]]
    }

    /// Median depth, share of high-confidence pixels (nil without confidence) and share of pixels with
    /// valid depth in the centre 50% of a frame.
    static func centreStats(_ f: DepthBundleFrame) -> (distanceM: Double?, highConfidence: Double?, validShare: Double?) {
        var depths: [Float] = []
        var high = 0, total = 0, sampled = 0
        f.depth.withUnsafeBytes { (raw: UnsafeRawBufferPointer) in
            let d = raw.bindMemory(to: Float.self)
            for y in stride(from: f.rows / 4, to: 3 * f.rows / 4, by: 2) {
                for x in stride(from: f.cols / 4, to: 3 * f.cols / 4, by: 2) {
                    sampled += 1
                    let v = d[y * f.cols + x]
                    if v.isFinite && v > 0 { depths.append(v) }
                }
            }
        }
        if let conf = f.confidence {
            conf.withUnsafeBytes { (raw: UnsafeRawBufferPointer) in
                for y in stride(from: f.rows / 4, to: 3 * f.rows / 4, by: 2) {
                    for x in stride(from: f.cols / 4, to: 3 * f.cols / 4, by: 2) {
                        total += 1
                        if raw[y * f.cols + x] == 2 { high += 1 }
                    }
                }
            }
        }
        depths.sort()
        let median: Double? = depths.isEmpty ? nil : Double(depths[depths.count / 2])
        let share: Double? = total == 0 ? nil : Double(high) / Double(total)
        let valid: Double? = sampled == 0 ? nil : Double(depths.count) / Double(sampled)
        return (median, share, valid)
    }

    /// Largest camera movement and rotation of any frame relative to the photo frame.
    static func burstMotion(_ frames: [DepthBundleFrame], reference: Int) -> (translationMM: Double, rotationDeg: Double)? {
        let ref = frames[reference].cameraToWorld
        guard allFinite(ref) else { return nil }
        var maxT = 0.0, maxR = 0.0
        for f in frames {
            let m = f.cameraToWorld
            guard allFinite(m) else { return nil }
            let dx = m[0][3] - ref[0][3], dy = m[1][3] - ref[1][3], dz = m[2][3] - ref[2][3]
            maxT = max(maxT, (dx * dx + dy * dy + dz * dz).squareRoot() * 1000)
            var trace = 0.0
            for i in 0..<3 { for j in 0..<3 { trace += ref[i][j] * m[i][j] } }
            let cosAngle = min(max((trace - 1) / 2, -1), 1)
            maxR = max(maxR, acos(cosAngle) * 180 / Double.pi)
        }
        return (maxT, maxR)
    }

    static func makeMeta(frames: [DepthBundleFrame], photoIndex: Int, geometry g: PhotoGeometry,
                         device: [String: Any], extra: [String: Any], created: Date,
                         source: CaptureSource = CaptureSource(),
                         closeup: CloseupRecording? = nil,
                         reference: ReferenceRecording? = nil) -> [String: Any] {
        var framesMeta: [[String: Any]] = []
        for (i, f) in frames.enumerated() {
            let name = String(format: "%03d", i)
            framesMeta.append([
                "index": i,
                "depth": "depth/\(name).npy",
                "confidence": f.confidence == nil ? NSNull() as Any : "confidence/\(name).npy" as Any,
                "timestamp": number(f.timestamp),
                "intrinsics": f.intrinsics,
                "camera_to_world": matrixOrNull(f.cameraToWorld),
                "tracking_state": stringOrNull(f.trackingState),
            ])
        }
        let pf = frames[photoIndex]
        let photo: [String: Any] = [
            "size": [g.outSize, g.outSize],
            "source": source.photoSource,
            "source_image_size": [g.sourceRows, g.sourceCols],
            "frame_index": photoIndex,
            "timestamp": number(pf.timestamp),
            "intrinsics": pf.intrinsics,
            "camera_to_world": matrixOrNull(pf.cameraToWorld),
            "photo_from_source": g.photoFromSource,
            "exif_orientation": 1,
        ]
        var guidance: [String: Any] = [:]
        let stats = centreStats(pf)
        if let d = stats.distanceM { guidance["distance_m"] = d }
        if let c = stats.highConfidence { guidance["high_confidence_share"] = c }
        if let v = stats.validShare { guidance["valid_share"] = v }
        if let motion = burstMotion(frames, reference: photoIndex) {
            guidance["burst_max_translation_mm"] = motion.translationMM
            guidance["burst_max_rotation_deg"] = motion.rotationDeg
        }
        // null when the capture API does not track the camera
        guidance["all_tracking_normal"] = frames.contains { $0.trackingState == nil }
            ? NSNull() as Any : frames.allSatisfy { $0.trackingState == "normal" } as Any

        let iso = ISO8601DateFormatter()
        iso.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        var meta: [String: Any] = [
            "format": "dshp-depth-bundle",
            "version": 1,
            "created_utc": iso.string(from: created),
            "device": device,
            "capture_api": source.captureAPI,
            "depth_source": source.depthSource,
            "depth_units": "m",
            "depth_quantization_m": 0,
            "depth_size": [pf.rows, pf.cols],
            "capture_image_size": [g.sourceRows, g.sourceCols],
            "photo": photo,
            "frames": framesMeta,
            "guidance": guidance,
        ]
        if let closeup { meta["closeup"] = closeupMeta(closeup) }
        if let reference { meta["arkit_reference"] = referenceMeta(reference) }
        for (k, v) in extra where meta[k] == nil { meta[k] = v }
        return meta
    }

    static func closeupMeta(_ c: CloseupRecording) -> [String: Any] {
        var framesMeta: [[String: Any]] = []
        for (i, f) in c.frames.enumerated() {
            let name = String(format: "%03d", i)
            var entry: [String: Any] = [
                "index": i,
                "depth": "closeup/depth/\(name).npy",
                "confidence": f.confidence == nil ? NSNull() as Any : "closeup/confidence/\(name).npy" as Any,
                "timestamp": number(f.timestamp),
                "intrinsics": f.intrinsics,
                "camera_to_world": matrixOrNull(f.cameraToWorld),
                "tracking_state": stringOrNull(f.trackingState),
            ]
            if let circles = c.circles {
                var value: Any = NSNull()
                if i < circles.count, let circle = circles[i] { value = circle.map { number($0) } }
                entry["circle_image"] = value
            }
            framesMeta.append(entry)
        }
        let t = c.target
        func vector(_ v: SIMD3<Double>) -> [Any] { [number(v.x), number(v.y), number(v.z)] }
        let video = videoMeta(c.video)
        return [
            "frames": framesMeta,
            "depth_size": c.frames.first.map { [$0.rows, $0.cols] as Any } ?? NSNull(),
            "world": c.world ?? "same ARKit session as frames[].camera_to_world",
            "tracking": c.tracking,
            "image_size": c.imageSize ?? NSNull(),
            "target": [
                "centre_world": vector(t.centre),
                "normal_world": vector(t.normal),
                "radius_m": number(t.radius),
                "marked_timestamp": number(t.markedTimestamp),
                "centre_image": [number(t.centreImage.x), number(t.centreImage.y)],
                "radius_image_px": number(t.radiusImage),
            ] as [String: Any],
            "stop_reason": c.stopReason,
            "coverage": number(c.coverage),
            "min_distance_m": c.minDistance.map { number($0) } ?? NSNull(),
            "settings": c.settings,
            "video": video,
        ]
    }
    static func videoMeta(_ v: CloseupVideo?) -> Any {
        guard let v else { return NSNull() }
        return ["file": v.name, "size": [v.rows, v.cols], "codec": "hevc", "rotation_deg": 90,
                "frame_timestamps": v.timestamps.map { number($0) }] as [String: Any]
    }

    static func referenceMeta(_ r: ReferenceRecording) -> [String: Any] {
        var framesMeta: [[String: Any]] = []
        for (i, f) in r.frames.enumerated() {
            let name = String(format: "%03d", i)
            framesMeta.append([
                "index": i,
                "depth": "arkit_reference/depth/\(name).npy",
                "confidence": f.confidence == nil ? NSNull() as Any : "arkit_reference/confidence/\(name).npy" as Any,
                "timestamp": number(f.timestamp),
                "intrinsics": f.intrinsics,
                "camera_to_world": matrixOrNull(f.cameraToWorld),
                "tracking_state": stringOrNull(f.trackingState),
            ])
        }
        let normal = r.frames.filter { $0.trackingState == "normal" }.count
        return [
            "purpose": "pose reference for the AVF close-up: match its video frames to these frames, then solve the AVF camera poses in this world",
            "capture_api": "ARKit",
            "depth_source": "sceneDepth",
            "world": "ARKit session started after the AVF close-up (gravity-aligned, y up; origin where it started); camera axes x right, y up, z toward the viewer",
            "frames": framesMeta,
            "depth_size": r.frames.first.map { [$0.rows, $0.cols] as Any } ?? NSNull(),
            "image_size": r.imageSize,
            "stop_reason": r.stopReason,
            "seconds": number(r.seconds),
            "normal_frames": normal,
            "all_tracking_normal": normal == r.frames.count,
            "settings": r.settings,
            "video": videoMeta(r.video),
        ]
    }

    /// The depth bundle zip: meta.json, depth/NNN.npy, confidence/NNN.npy, and the photo when given
    /// (stored at the root under its own name, so one file carries the whole capture).
    static func makeBundle(frames: [DepthBundleFrame], photoIndex: Int, geometry g: PhotoGeometry,
                           device: [String: Any], extra: [String: Any] = [:], created: Date = Date(),
                           source: CaptureSource = CaptureSource(),
                           photo: (name: String, jpeg: Data)? = nil,
                           closeup: CloseupRecording? = nil,
                           reference: ReferenceRecording? = nil) throws -> Data {
        guard !frames.isEmpty, frames.indices.contains(photoIndex) else {
            throw DepthBundleError("no frames to write")
        }
        let rows = frames[0].rows, cols = frames[0].cols
        for f in frames {
            guard f.rows == rows, f.cols == cols, f.depth.count == rows * cols * 4 else {
                throw DepthBundleError("depth frames differ in size")
            }
            if let c = f.confidence, c.count != rows * cols {
                throw DepthBundleError("confidence map size does not match depth")
            }
        }
        if let c = closeup {
            guard let first = c.frames.first else { throw DepthBundleError("the close-up has no frames") }
            for f in c.frames {
                guard f.rows == first.rows, f.cols == first.cols, f.depth.count == f.rows * f.cols * 4 else {
                    throw DepthBundleError("close-up depth frames differ in size")
                }
                if let conf = f.confidence, conf.count != f.rows * f.cols {
                    throw DepthBundleError("close-up confidence map size does not match depth")
                }
            }
        }
        if let r = reference {
            guard let first = r.frames.first else { throw DepthBundleError("the ARKit reference pass has no frames") }
            for f in r.frames {
                guard f.rows == first.rows, f.cols == first.cols, f.depth.count == f.rows * f.cols * 4 else {
                    throw DepthBundleError("ARKit reference depth frames differ in size")
                }
                if let conf = f.confidence, conf.count != f.rows * f.cols {
                    throw DepthBundleError("ARKit reference confidence map size does not match depth")
                }
            }
        }
        var extra = extra
        if let photo {
            extra["photo_file"] = photo.name
            extra["photo_in_bundle"] = true
        }
        let meta = makeMeta(frames: frames, photoIndex: photoIndex, geometry: g,
                            device: device, extra: extra, created: created, source: source, closeup: closeup,
                            reference: reference)
        guard JSONSerialization.isValidJSONObject(meta) else { throw DepthBundleError("meta.json is not valid JSON") }
        let json = try JSONSerialization.data(withJSONObject: meta, options: [.prettyPrinted, .sortedKeys])

        var zip = StoredZip(date: created)
        zip.add("meta.json", json)
        if let photo { zip.add(photo.name, photo.jpeg) }
        for (i, f) in frames.enumerated() {
            let name = String(format: "%03d", i)
            zip.add("depth/\(name).npy", npy(f.depth, descr: "<f4", rows: rows, cols: cols))
            if let c = f.confidence {
                zip.add("confidence/\(name).npy", npy(c, descr: "|u1", rows: rows, cols: cols))
            }
        }
        if let c = closeup {
            for (i, f) in c.frames.enumerated() {
                let name = String(format: "%03d", i)
                zip.add("closeup/depth/\(name).npy", npy(f.depth, descr: "<f4", rows: f.rows, cols: f.cols))
                if let conf = f.confidence {
                    zip.add("closeup/confidence/\(name).npy", npy(conf, descr: "|u1", rows: f.rows, cols: f.cols))
                }
            }
            if let v = c.video { zip.add(v.name, v.data) }
        }
        if let r = reference {
            for (i, f) in r.frames.enumerated() {
                let name = String(format: "%03d", i)
                zip.add("arkit_reference/depth/\(name).npy", npy(f.depth, descr: "<f4", rows: f.rows, cols: f.cols))
                if let conf = f.confidence {
                    zip.add("arkit_reference/confidence/\(name).npy", npy(conf, descr: "|u1", rows: f.rows, cols: f.cols))
                }
            }
            if let v = r.video { zip.add(v.name, v.data) }
        }
        return zip.finished()
    }

    /// RGBA8 photo (outSize x outSize) from the bi-planar YCbCr captured image, sampled with the
    /// inverse of photoFromSource so the pixels match the matrix written to meta.json.
    static func renderPhoto(luma: Data, chroma: Data, chromaCols: Int, geometry g: PhotoGeometry,
                            videoRange: Bool) -> Data {
        let n = g.outSize, w = g.sourceCols, h = g.sourceRows
        let chromaStride = chromaCols * 2
        let chromaRows = max(chroma.count / max(chromaStride, 1), 1)
        var out = Data(count: n * n * 4)
        luma.withUnsafeBytes { (lp: UnsafeRawBufferPointer) in
            chroma.withUnsafeBytes { (cp: UnsafeRawBufferPointer) in
                out.withUnsafeMutableBytes { (op: UnsafeMutableRawBufferPointer) in
                    // BT.601 full range, as in Apple's ARKit sample shader.
                    func rgb(_ x: Int, _ y: Int) -> SIMD3<Float> {
                        let xi = min(max(x, 0), w - 1), yi = min(max(y, 0), h - 1)
                        var yy = Float(lp[yi * w + xi])
                        let ci = min(yi / 2, chromaRows - 1) * chromaStride + min(xi / 2, chromaCols - 1) * 2
                        var cb = Float(cp[ci]) - 128
                        var cr = Float(cp[ci + 1]) - 128
                        if videoRange {
                            yy = (yy - 16) * (255.0 / 219.0)
                            cb *= 255.0 / 224.0
                            cr *= 255.0 / 224.0
                        }
                        return SIMD3<Float>(yy + 1.402 * cr,
                                            yy - 0.344136 * cb - 0.714136 * cr,
                                            yy + 1.772 * cb)
                    }
                    for v in 0..<n {
                        for u in 0..<n {
                            let p = g.sourcePoint(Double(u), Double(v))
                            let x0 = Int(p.x.rounded(.down)), y0 = Int(p.y.rounded(.down))
                            let fx = Float(p.x - Double(x0)), fy = Float(p.y - Double(y0))
                            let top = rgb(x0, y0) * (1 - fx) + rgb(x0 + 1, y0) * fx
                            let bottom = rgb(x0, y0 + 1) * (1 - fx) + rgb(x0 + 1, y0 + 1) * fx
                            let c = top * (1 - fy) + bottom * fy
                            let o = (v * n + u) * 4
                            op[o] = UInt8(min(max(c.x.rounded(), 0), 255))
                            op[o + 1] = UInt8(min(max(c.y.rounded(), 0), 255))
                            op[o + 2] = UInt8(min(max(c.z.rounded(), 0), 255))
                            op[o + 3] = 255
                        }
                    }
                }
            }
        }
        return out
    }

    /// JPEG with upright pixels and EXIF orientation 1.
    static func jpeg(rgba: Data, size n: Int, quality: Double = 0.95) -> Data? {
        guard let provider = CGDataProvider(data: rgba as CFData),
              let space = CGColorSpace(name: CGColorSpace.sRGB),
              let image = CGImage(width: n, height: n, bitsPerComponent: 8, bitsPerPixel: 32,
                                  bytesPerRow: n * 4, space: space,
                                  bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipLast.rawValue),
                                  provider: provider, decode: nil, shouldInterpolate: false,
                                  intent: .defaultIntent) else { return nil }
        let out = NSMutableData()
        guard let dest = CGImageDestinationCreateWithData(out as CFMutableData, "public.jpeg" as CFString, 1, nil) else {
            return nil
        }
        let props: [String: Any] = [
            kCGImageDestinationLossyCompressionQuality as String: quality,
            kCGImagePropertyOrientation as String: 1,
        ]
        CGImageDestinationAddImage(dest, image, props as CFDictionary)
        guard CGImageDestinationFinalize(dest) else { return nil }
        return out as Data
    }
}

/// The captured image's two YCbCr planes, copied out of the ARFrame (row padding removed).
struct CapturedImagePlanes {
    let luma: Data          // cols x rows, 1 byte per pixel
    let chroma: Data        // chromaCols x chromaRows, 2 bytes (Cb, Cr) per pixel
    let chromaCols: Int
    let rows: Int
    let cols: Int
    let videoRange: Bool
}

/// Tightly packed bytes of a CVPixelBuffer plane (or of a single-plane buffer), row padding removed.
func packPixelBuffer(_ pb: CVPixelBuffer, plane: Int?, bytesPerPixel: Int) -> (data: Data, rows: Int, cols: Int)? {
    CVPixelBufferLockBaseAddress(pb, .readOnly)
    defer { CVPixelBufferUnlockBaseAddress(pb, .readOnly) }
    let cols: Int, rows: Int, rowBytes: Int
    let baseAddress: UnsafeMutableRawPointer?
    if let p = plane {
        cols = CVPixelBufferGetWidthOfPlane(pb, p)
        rows = CVPixelBufferGetHeightOfPlane(pb, p)
        rowBytes = CVPixelBufferGetBytesPerRowOfPlane(pb, p)
        baseAddress = CVPixelBufferGetBaseAddressOfPlane(pb, p)
    } else {
        cols = CVPixelBufferGetWidth(pb)
        rows = CVPixelBufferGetHeight(pb)
        rowBytes = CVPixelBufferGetBytesPerRow(pb)
        baseAddress = CVPixelBufferGetBaseAddress(pb)
    }
    guard let base = baseAddress?.assumingMemoryBound(to: UInt8.self),
          rows > 0, cols > 0, rowBytes >= cols * bytesPerPixel else { return nil }
    var data = Data(capacity: rows * cols * bytesPerPixel)
    for y in 0..<rows { data.append(base + y * rowBytes, count: cols * bytesPerPixel) }
    return (data, rows, cols)
}

/// Keeps the last `framesBefore` depth frames; after a shutter request, the next frame becomes
/// the photo frame and `framesAfter` more frames are collected.
struct CaptureSequencer<Photo> {
    enum Event {
        case none
        case finished(frames: [DepthBundleFrame], photoIndex: Int, photo: Photo)
        case photoUnavailable
    }

    let framesBefore: Int
    let framesAfter: Int
    private(set) var ring: [DepthBundleFrame] = []
    private var shutterRequested = false
    private var pending: (frames: [DepthBundleFrame], photoIndex: Int, photo: Photo, remaining: Int)?

    init(framesBefore: Int, framesAfter: Int) {
        self.framesBefore = framesBefore
        self.framesAfter = framesAfter
    }

    var isCapturing: Bool { shutterRequested || pending != nil }

    /// False while a capture is already under way.
    mutating func requestShutter() -> Bool {
        guard !isCapturing else { return false }
        shutterRequested = true
        return true
    }

    mutating func reset() {
        shutterRequested = false
        pending = nil
        ring.removeAll()
    }

    /// `photo` is only called for the photo frame.
    mutating func add(_ frame: DepthBundleFrame, photo: () -> Photo?) -> Event {
        var event = Event.none
        if var p = pending {
            p.frames.append(frame)
            p.remaining -= 1
            if p.remaining <= 0 {
                pending = nil
                event = .finished(frames: p.frames, photoIndex: p.photoIndex, photo: p.photo)
            } else {
                pending = p
            }
        } else if shutterRequested {
            shutterRequested = false
            if let image = photo() {
                let frames = ring + [frame]
                if framesAfter <= 0 {
                    event = .finished(frames: frames, photoIndex: ring.count, photo: image)
                } else {
                    pending = (frames, ring.count, image, framesAfter)
                }
            } else {
                event = .photoUnavailable
            }
        }
        ring.append(frame)
        if ring.count > framesBefore { ring.removeFirst(ring.count - framesBefore) }
        return event
    }
}

/// The camera image's two planes (bi-planar 420 YCbCr, landscape), row padding removed.
func capturedPlanes(_ pb: CVPixelBuffer) -> CapturedImagePlanes? {
    let format = CVPixelBufferGetPixelFormatType(pb)
    let videoRange = format == kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange
    guard videoRange || format == kCVPixelFormatType_420YpCbCr8BiPlanarFullRange,
          CVPixelBufferGetPlaneCount(pb) == 2,
          let y = packPixelBuffer(pb, plane: 0, bytesPerPixel: 1),
          let c = packPixelBuffer(pb, plane: 1, bytesPerPixel: 2),
          y.cols >= y.rows else { return nil }
    return CapturedImagePlanes(luma: y.data, chroma: c.data, chromaCols: c.cols,
                               rows: y.rows, cols: y.cols, videoRange: videoRange)
}

/// AVF mode: one capture is `count` photos taken one after another, each delivering its own depth
/// map. The first photo's image becomes the capture's photo, so the photo frame is index 0.
struct PhotoBurst<Photo> {
    enum Event {
        case ignored                          // no burst under way
        case next(taken: Int, of: Int)        // take the next photo
        case finished(frames: [DepthBundleFrame], photoIndex: Int, photo: Photo)
        case photoUnavailable
        case failed(String)
    }

    private(set) var count = 0
    private(set) var frames: [DepthBundleFrame] = []
    private(set) var isCapturing = false
    private var photo: Photo?

    var taken: Int { frames.count }

    /// False while a burst is already under way.
    mutating func start(count: Int) -> Bool {
        guard !isCapturing, count > 0 else { return false }
        self.count = count
        frames = []
        photo = nil
        isCapturing = true
        return true
    }

    mutating func reset() {
        isCapturing = false
        frames = []
        photo = nil
    }

    /// The depth of one delivered photo (nil when it came without depth); `makePhoto` is called for
    /// the first photo only.
    mutating func add(_ frame: DepthBundleFrame?, photo makePhoto: () -> Photo?) -> Event {
        guard isCapturing else { return .ignored }
        guard let frame else {
            let number = frames.count + 1
            reset()
            return .failed("photo \(number) of \(count) came without depth")
        }
        if let first = frames.first, first.rows != frame.rows || first.cols != frame.cols {
            reset()
            return .failed("depth size changed during the capture (\(first.cols)x\(first.rows), then \(frame.cols)x\(frame.rows))")
        }
        if frames.isEmpty {
            guard let image = makePhoto() else {
                reset()
                return .photoUnavailable
            }
            photo = image
        }
        frames.append(frame)
        guard frames.count >= count, let image = photo else { return .next(taken: frames.count, of: count) }
        let done = frames
        reset()
        return .finished(frames: done, photoIndex: 0, photo: image)
    }
}

/// A made-up capture for the build workflow's tests (CI Macs and the Simulator have no LiDAR);
/// the app never uses it. A flat surface faces the camera at `distance`, with a flat-bottomed
/// circular recess (the "wound") `recessDepth` deeper, centred (offsetX, offsetY) metres from the
/// optical axis (image x right, y down). The recess is dark in the camera image.
struct SyntheticCapture {
    var imageCols = 1920, imageRows = 1440, depthCols = 256, depthRows = 192
    var fx = 1400.0, cx = 959.5, cy = 719.5
    var distance = 0.25, recessDepth = 0.003, radius = 0.012
    var offsetX = 0.03, offsetY = -0.015
    var noise: Float = 0.0005
    var cameraWorldZ = 0.0          // camera position along the world z axis (ARKit: toward the viewer)
    var withConfidence = true       // false: no confidence map, as from AVFoundation
    var posed = true                // false: no camera pose or tracking state, as from AVFoundation

    /// AVFoundation-like stream depth (320x240) and photo depth (768x576): no confidence, no pose.
    static var avfStream: SyntheticCapture {
        var s = SyntheticCapture()
        s.depthCols = 320
        s.depthRows = 240
        s.withConfidence = false
        s.posed = false
        return s
    }

    static var avfPhoto: SyntheticCapture {
        var s = avfStream
        s.depthCols = 768
        s.depthRows = 576
        return s
    }

    /// Captured-image pixel of the wound centre when the surface is `d` away.
    func woundCentre(at d: Double) -> (x: Double, y: Double) {
        (cx + offsetX / d * fx, cy + offsetY / d * fx)
    }

    var intrinsics: [[Double]] { [[fx, 0, cx], [0, fx, cy], [0, 0, 1]] }

    func inWound(_ x: Double, _ y: Double) -> Bool {
        let X = (x - cx) / fx * distance - offsetX
        let Y = (y - cy) / fx * distance - offsetY
        return X * X + Y * Y <= radius * radius
    }

    func depthFrame(_ index: Int) -> DepthBundleFrame {
        var state = UInt64(0x9E3779B97F4A7C15) &* UInt64(index + 1)
        func uniform() -> Float {
            state = state &* 6364136223846793005 &+ 1442695040888963407
            return Float(state >> 40) / Float(1 << 24)
        }
        let sx = Double(imageCols) / Double(depthCols), sy = Double(imageRows) / Double(depthRows)
        var depth = [Float](repeating: 0, count: depthRows * depthCols)
        for v in 0..<depthRows {
            for u in 0..<depthCols {
                // Depth pixel centre in captured-image pixels (pixel-centre convention).
                let x = (Double(u) + 0.5) * sx - 0.5, y = (Double(v) + 0.5) * sy - 0.5
                let z = distance + (inWound(x, y) ? recessDepth : 0)
                let gauss = (uniform() + uniform() + uniform() + uniform() - 2) * 1.7320508
                depth[v * depthCols + u] = Float(z) + gauss * noise
            }
        }
        let pose: [[Double]] = [[1, 0, 0, 0], [0, 1, 0, 0], [0, 0, 1, cameraWorldZ], [0, 0, 0, 1]]
        return DepthBundleFrame(depth: depth.withUnsafeBufferPointer { Data(buffer: $0) },
                                confidence: withConfidence ? Data(repeating: 2, count: depthRows * depthCols) : nil,
                                rows: depthRows, cols: depthCols,
                                timestamp: 1000 + Double(index) / 60,
                                intrinsics: intrinsics, cameraToWorld: posed ? pose : DepthBundleFrame.noPose,
                                trackingState: posed ? "normal" : nil)
    }

    /// A frame after the camera has moved straight along its optical axis until the surface is `d` away.
    func approachFrame(_ index: Int, at d: Double) -> DepthBundleFrame {
        var moved = self
        moved.distance = d
        moved.cameraWorldZ = cameraWorldZ - (distance - d)
        return moved.depthFrame(index)
    }

    func imagePlanes() -> CapturedImagePlanes {
        var luma = Data(count: imageCols * imageRows)
        luma.withUnsafeMutableBytes { (p: UnsafeMutableRawBufferPointer) in
            for y in 0..<imageRows {
                for x in 0..<imageCols {
                    p[y * imageCols + x] = inWound(Double(x), Double(y)) ? 50 : 200
                }
            }
        }
        let chromaCols = imageCols / 2
        return CapturedImagePlanes(luma: luma, chroma: Data(repeating: 128, count: chromaCols * 2 * (imageRows / 2)),
                                   chromaCols: chromaCols, rows: imageRows, cols: imageCols, videoRange: false)
    }
}

// MARK: Close-up step (after the photo: mark the wound, then move the phone toward it)

/// Pinhole geometry of one depth frame on its own grid. Intrinsics given for the captured image are
/// scaled with the pixel-centre rule, as the pipeline's depth_intrinsics does. Camera axes are
/// ARKit's (x right, y up, z toward the viewer); image and grid pixels are x right, y down.
struct FrameGeometry {
    let fx: Double, fy: Double, cx: Double, cy: Double
    let scaleX: Double, scaleY: Double            // grid pixels per captured-image pixel
    let cameraToWorld: simd_double4x4
    let worldToCamera: simd_double4x4

    init?(_ f: DepthBundleFrame, imageRows: Int, imageCols: Int) {
        let K = f.intrinsics, m = f.cameraToWorld
        guard imageRows > 0, imageCols > 0, K.count == 3, K.allSatisfy({ $0.count == 3 }),
              m.count == 4, m.allSatisfy({ $0.count == 4 && $0.allSatisfy { $0.isFinite } }) else { return nil }
        let sx = Double(f.cols) / Double(imageCols), sy = Double(f.rows) / Double(imageRows)
        scaleX = sx
        scaleY = sy
        fx = K[0][0] * sx
        fy = K[1][1] * sy
        cx = (K[0][2] + 0.5) * sx - 0.5
        cy = (K[1][2] + 0.5) * sy - 0.5
        let c0 = SIMD4<Double>(m[0][0], m[1][0], m[2][0], m[3][0])
        let c1 = SIMD4<Double>(m[0][1], m[1][1], m[2][1], m[3][1])
        let c2 = SIMD4<Double>(m[0][2], m[1][2], m[2][2], m[3][2])
        let c3 = SIMD4<Double>(m[0][3], m[1][3], m[2][3], m[3][3])
        cameraToWorld = simd_double4x4(columns: (c0, c1, c2, c3))
        worldToCamera = cameraToWorld.inverse
    }

    var cameraPosition: SIMD3<Double> {
        SIMD3<Double>(cameraToWorld.columns.3.x, cameraToWorld.columns.3.y, cameraToWorld.columns.3.z)
    }

    /// World point of grid pixel (u, v) at depth z (metres along the optical axis).
    func worldPoint(u: Double, v: Double, depth z: Double) -> SIMD3<Double> {
        let w = cameraToWorld * SIMD4<Double>((u - cx) / fx * z, -(v - cy) / fy * z, -z, 1)
        return SIMD3<Double>(w.x, w.y, w.z)
    }

    /// Grid pixel and depth of a world point; nil behind the camera.
    func project(_ p: SIMD3<Double>) -> (u: Double, v: Double, z: Double)? {
        let c = worldToCamera * SIMD4<Double>(p.x, p.y, p.z, 1)
        let z = -c.z
        guard z > 1e-4 else { return nil }
        return (fx * c.x / z + cx, -fy * c.y / z + cy, z)
    }

    func gridPoint(imageX x: Double, imageY y: Double) -> (u: Double, v: Double) {
        ((x + 0.5) * scaleX - 0.5, (y + 0.5) * scaleY - 0.5)
    }

    func imagePoint(gridU u: Double, gridV v: Double) -> (x: Double, y: Double) {
        ((u + 0.5) / scaleX - 0.5, (v + 0.5) / scaleY - 0.5)
    }
}

extension DepthBundleFrame {
    /// Median of the valid depths in the (2 * radius + 1)^2 window around a grid point.
    func medianDepth(u: Double, v: Double, radius: Int, minConfidence: UInt8) -> Double? {
        let x0 = Int(u.rounded()), y0 = Int(v.rounded())
        var values: [Double] = []
        depth.withUnsafeBytes { (raw: UnsafeRawBufferPointer) in
            for y in (y0 - radius)...(y0 + radius) where y >= 0 && y < rows {
                for x in (x0 - radius)...(x0 + radius) where x >= 0 && x < cols {
                    let i = y * cols + x
                    if let c = confidence, c[c.startIndex + i] < minConfidence { continue }
                    let d = raw.loadUnaligned(fromByteOffset: i * 4, as: Float.self)
                    if d.isFinite && d > 0 { values.append(Double(d)) }
                }
            }
        }
        values.sort()
        return values.isEmpty ? nil : values[values.count / 2]
    }
}

/// The wound marked on the screen after the photo: a disc in the ARKit session's world coordinates.
struct CloseupTarget {
    var centre: SIMD3<Double>
    var normal: SIMD3<Double>        // unit, toward the camera when marked
    var radius: Double               // metres
    var markedTimestamp: Double
    var centreImage: (x: Double, y: Double)
    var radiusImage: Double          // captured-image pixels when marked

    static let minRadius = 0.005
    static let maxRadius = 0.06

    /// `centre` and `edge` are captured-image pixels (where the touch started and where it ended).
    /// The radius is measured on the plane through the centre facing the camera, so a drag that ends
    /// on the wound bed or on the rim gives the same answer.
    static func mark(frame f: DepthBundleFrame, imageRows: Int, imageCols: Int,
                     centre c: (x: Double, y: Double), edge e: (x: Double, y: Double)) -> CloseupTarget? {
        guard let g = FrameGeometry(f, imageRows: imageRows, imageCols: imageCols) else { return nil }
        let gc = g.gridPoint(imageX: c.x, imageY: c.y)
        guard let z = f.medianDepth(u: gc.u, v: gc.v, radius: 1, minConfidence: 1) else { return nil }
        let p = g.worldPoint(u: gc.u, v: gc.v, depth: z)
        let n = simd_normalize(g.cameraPosition - p)
        let ge = g.gridPoint(imageX: e.x, imageY: e.y)
        var d = g.worldPoint(u: ge.u, v: ge.v, depth: z) - p
        d -= simd_dot(d, n) * n
        let r = min(max(simd_length(d), minRadius), maxRadius)
        return CloseupTarget(centre: p, normal: n, radius: r, markedTimestamp: f.timestamp,
                             centreImage: c, radiusImage: r * (g.fx / g.scaleX) / z)
    }
}

/// Follows the marked disc while the phone moves toward it. Coverage counts, for points on a 2 mm
/// grid over the disc, the close frames whose depth there is good (high confidence, within 1 cm of
/// where the disc should be); the step is complete when nearly every point has enough of them.
struct CloseupTracker {
    struct Settings {
        var closeDistance = 0.15         // metres from the camera to the marked centre
        var cellSize = 0.002
        var observationsNeeded = 10
        var maxSeconds = 8.0
        var depthLostFrames = 10
        var depthLostShare = 0.5
        var minConfidence: UInt8 = 2
        var coverageDone = 0.98
        var trackingLostFrames = 10      // image tracking only (AVF mode)

        var asDictionary: [String: Any] {
            ["close_distance_m": closeDistance, "cell_size_m": cellSize, "observations_needed": observationsNeeded,
             "max_seconds": maxSeconds, "depth_lost_frames": depthLostFrames, "depth_lost_share": depthLostShare,
             "min_confidence": Int(minConfidence), "coverage_done": coverageDone,
             "tracking_lost_frames": trackingLostFrames]
        }
    }

    enum Stop: String {
        case coverage
        case depthLost = "depth_lost"
        case timeLimit = "time_limit"
        case trackingLost = "tracking_lost"
    }

    struct Update {
        var distance: Double? = nil
        var centreImage: (x: Double, y: Double)? = nil
        var radiusImage: Double? = nil
        var inView = false
        var goodDepthShare: Double? = nil
        var close = false
        var coverage = 0.0
        var stop: Stop? = nil
    }

    let target: CloseupTarget
    let imageRows: Int
    let imageCols: Int
    let settings: Settings
    private(set) var cells: [SIMD3<Double>] = []
    private(set) var counts: [Int] = []
    private(set) var frames: [DepthBundleFrame] = []
    private(set) var minDistance = Double.infinity
    private(set) var coverage = 0.0
    private(set) var stop: Stop?
    private var startTimestamp: Double?
    private var lostRun = 0

    init(target: CloseupTarget, imageRows: Int, imageCols: Int, settings: Settings = Settings()) {
        self.target = target
        self.imageRows = imageRows
        self.imageCols = imageCols
        self.settings = settings
        let n = target.normal
        let helper = abs(n.x) < 0.9 ? SIMD3<Double>(1, 0, 0) : SIMD3<Double>(0, 1, 0)
        let a = simd_normalize(simd_cross(n, helper)), b = simd_cross(n, a)
        let steps = Int(target.radius / settings.cellSize)
        for i in -steps...steps {
            for j in -steps...steps {
                let x = Double(i) * settings.cellSize, y = Double(j) * settings.cellSize
                if x * x + y * y <= target.radius * target.radius { cells.append(target.centre + x * a + y * b) }
            }
        }
        counts = Array(repeating: 0, count: cells.count)
    }

    /// One recorded depth frame; it is kept for the bundle until the step stops.
    mutating func add(_ f: DepthBundleFrame) -> Update {
        var u = Update()
        guard stop == nil else {
            u.coverage = coverage
            u.stop = stop
            return u
        }
        frames.append(f)
        if startTimestamp == nil { startTimestamp = f.timestamp }
        if let g = FrameGeometry(f, imageRows: imageRows, imageCols: imageCols), let pc = g.project(target.centre) {
            let distance = simd_length(g.cameraPosition - target.centre)
            minDistance = min(minDistance, distance)
            let ci = g.imagePoint(gridU: pc.u, gridV: pc.v)
            let r = (g.fx / g.scaleX) * target.radius / pc.z
            u.distance = distance
            u.centreImage = ci
            u.radiusImage = r
            u.inView = ci.x - r >= 0 && ci.y - r >= 0 && ci.x + r <= Double(imageCols - 1) && ci.y + r <= Double(imageRows - 1)
            u.close = distance <= settings.closeDistance
            let counting = u.close && f.trackingState == "normal"
            var seen = 0, good = 0
            var hits: [Int] = []
            let points = cells, minConfidence = settings.minConfidence
            f.depth.withUnsafeBytes { (raw: UnsafeRawBufferPointer) in
                for (k, p) in points.enumerated() {
                    guard let q = g.project(p) else { continue }
                    let x = Int(q.u.rounded()), y = Int(q.v.rounded())
                    guard x >= 0, y >= 0, x < f.cols, y < f.rows else { continue }
                    seen += 1
                    let i = y * f.cols + x
                    if let c = f.confidence, c[c.startIndex + i] < minConfidence { continue }
                    let d = Double(raw.loadUnaligned(fromByteOffset: i * 4, as: Float.self))
                    guard d.isFinite, d > 0, abs(d - q.z) < 0.01 else { continue }
                    good += 1
                    hits.append(k)
                }
            }
            if counting { for k in hits { counts[k] += 1 } }
            if seen > 0 { u.goodDepthShare = Double(good) / Double(seen) }
            let done = counts.reduce(0) { $0 + ($1 >= settings.observationsNeeded ? 1 : 0) }
            coverage = counts.isEmpty ? 0 : Double(done) / Double(counts.count)
            if coverage >= settings.coverageDone {
                stop = .coverage
            } else if u.inView, distance < settings.closeDistance + 0.05,
                      let share = u.goodDepthShare, share < settings.depthLostShare {
                lostRun += 1
                if lostRun >= settings.depthLostFrames { stop = .depthLost }
            } else {
                lostRun = 0
            }
        }
        if stop == nil, let t0 = startTimestamp, f.timestamp.isFinite, f.timestamp - t0 >= settings.maxSeconds {
            stop = .timeLimit
        }
        u.coverage = coverage
        u.stop = stop
        return u
    }
}

struct CloseupVideo {
    var name: String
    var data: Data
    var timestamps: [Double]     // ARKit timestamps of the video frames, in order
    var rows: Int
    var cols: Int
}

/// What the close-up step adds to the depth bundle (same world coordinates as the photo burst).
struct CloseupRecording {
    var frames: [DepthBundleFrame]
    var target: CloseupTarget
    var stopReason: String
    var coverage: Double
    var minDistance: Double?
    var settings: [String: Any]
    var video: CloseupVideo? = nil
    var tracking = "arkit_pose"           // how the target was followed: "arkit_pose" or "vision"
    var circles: [[Double]?]? = nil       // per frame: tracked circle (image x, y, radius px) or nil
    var world: String? = nil              // what target.centre_world is relative to, when not ARKit's world
    var imageSize: [Int]? = nil           // [rows, cols] of the camera image that intrinsics and circles refer to
}

/// ARKit pass recorded right after an AVF-mode close-up, of the same wound (AVFoundation's LiDAR
/// camera and ARKit cannot run at the same time). Its posed sceneDepth frames and video let a PC
/// script place the AVF close-up frames in this ARKit world by matching camera images.
struct ReferenceRecording {
    var frames: [DepthBundleFrame]
    var stopReason: String
    var seconds: Double
    var imageSize: [Int]                  // [rows, cols] of the camera image the intrinsics refer to
    var settings: [String: Any]
    var video: CloseupVideo? = nil
}

/// The ARKit reference pass: keeps every `depthStep`-th ARKit frame (and every `videoStep`-th camera
/// image for the video) until `maxSeconds` after the first frame or `maxFrames` kept frames, unless
/// stopped by hand first.
struct ReferencePass {
    struct Settings {
        var depthStep = 6                 // ARKit runs at 60 fps: 10 depth frames a second
        var videoStep = 2                 // 30 video frames a second
        var maxSeconds = 12.0
        var maxFrames = 150

        var asDictionary: [String: Any] {
            ["depth_step": depthStep, "video_step": videoStep, "max_seconds": maxSeconds, "max_frames": maxFrames]
        }
    }

    enum Stop: String {
        case timeLimit = "time_limit"
        case frameLimit = "frame_limit"
    }

    let settings: Settings
    private(set) var frames: [DepthBundleFrame] = []
    private(set) var seen = 0
    private(set) var firstTimestamp: Double?
    private(set) var lastTimestamp: Double?
    private(set) var lastTakesVideo = false

    init(settings: Settings = Settings()) {
        self.settings = settings
    }

    var seconds: Double {
        guard let a = firstTimestamp, let b = lastTimestamp else { return 0 }
        return b - a
    }

    var normalFrames: Int { frames.filter { $0.trackingState == "normal" }.count }

    /// Adds the next ARKit frame; returns why the pass should stop, if it should.
    mutating func add(_ f: DepthBundleFrame) -> Stop? {
        seen += 1
        if firstTimestamp == nil { firstTimestamp = f.timestamp }
        lastTimestamp = f.timestamp
        lastTakesVideo = (seen - 1) % max(settings.videoStep, 1) == 0
        if (seen - 1) % max(settings.depthStep, 1) == 0 { frames.append(f) }
        if seconds >= settings.maxSeconds { return .timeLimit }
        if frames.count >= settings.maxFrames { return .frameLimit }
        return nil
    }
}

/// Close-up without camera tracking (AVF mode). An image tracker reports where the marked circle's
/// centre is in each frame (nil when it lost it); the circle's size follows from the depth inside
/// it, since the wound keeps its size in metres. Coverage counts, for points on a 2 mm grid over the
/// disc (placed in the image around the tracked centre at that scale, facing the camera), the close
/// frames whose depth there is valid and within 2 cm of the circle's depth. Same settings, stop
/// rules and updates as CloseupTracker, plus tracking_lost.
struct CircleCloseupTracker {
    typealias Settings = CloseupTracker.Settings
    typealias Stop = CloseupTracker.Stop
    typealias Update = CloseupTracker.Update

    static let depthTolerance = 0.02

    let target: CloseupTarget              // camera axes of the marking frame
    let imageRows: Int
    let imageCols: Int
    let settings: Settings
    private(set) var offsets: [SIMD2<Double>] = []     // metres from the centre, image x right, y down
    private(set) var counts: [Int] = []
    private(set) var frames: [DepthBundleFrame] = []
    private(set) var circles: [[Double]?] = []
    private(set) var minDistance = Double.infinity
    private(set) var coverage = 0.0
    private(set) var stop: Stop?
    private var startTimestamp: Double?
    private var lostRun = 0
    private var missingRun = 0
    private var radiusImage: Double
    private var lastDistance: Double?

    init(target: CloseupTarget, imageRows: Int, imageCols: Int, settings: Settings = Settings()) {
        self.target = target
        self.imageRows = imageRows
        self.imageCols = imageCols
        self.settings = settings
        radiusImage = target.radiusImage
        let steps = Int(target.radius / settings.cellSize)
        for i in -steps...steps {
            for j in -steps...steps {
                let x = Double(i) * settings.cellSize, y = Double(j) * settings.cellSize
                if x * x + y * y <= target.radius * target.radius { offsets.append(SIMD2<Double>(x, y)) }
            }
        }
        counts = Array(repeating: 0, count: offsets.count)
    }

    /// Median valid depth inside a circle given in captured-image pixels, on the frame's grid.
    static func depthInside(_ f: DepthBundleFrame, centre c: (x: Double, y: Double), radius r: Double,
                            imageRows: Int, imageCols: Int) -> Double? {
        let sx = Double(f.cols) / Double(imageCols), sy = Double(f.rows) / Double(imageRows)
        let gu = (c.x + 0.5) * sx - 0.5, gv = (c.y + 0.5) * sy - 0.5
        let rx = max(r * sx, 1), ry = max(r * sy, 1)
        guard gu + rx >= 0, gv + ry >= 0, gu - rx <= Double(f.cols - 1), gv - ry <= Double(f.rows - 1) else { return nil }
        let x0 = max(Int((gu - rx).rounded(.down)), 0), x1 = min(Int((gu + rx).rounded(.up)), f.cols - 1)
        let y0 = max(Int((gv - ry).rounded(.down)), 0), y1 = min(Int((gv + ry).rounded(.up)), f.rows - 1)
        guard x0 <= x1, y0 <= y1 else { return nil }
        var values: [Double] = []
        f.depth.withUnsafeBytes { (raw: UnsafeRawBufferPointer) in
            for y in y0...y1 {
                for x in x0...x1 {
                    let dx = (Double(x) - gu) / rx, dy = (Double(y) - gv) / ry
                    guard dx * dx + dy * dy <= 1 else { continue }
                    let i = y * f.cols + x
                    if let conf = f.confidence, conf[conf.startIndex + i] < 1 { continue }
                    let d = raw.loadUnaligned(fromByteOffset: i * 4, as: Float.self)
                    if d.isFinite && d > 0 { values.append(Double(d)) }
                }
            }
        }
        values.sort()
        return values.isEmpty ? nil : values[values.count / 2]
    }

    /// One recorded depth frame and the tracked circle centre in captured-image pixels (nil when the
    /// image tracker lost the circle); the frame is kept for the bundle until the step stops.
    mutating func add(_ f: DepthBundleFrame, circle: (x: Double, y: Double)?) -> Update {
        var u = Update()
        guard stop == nil else {
            u.coverage = coverage
            u.stop = stop
            return u
        }
        frames.append(f)
        if startTimestamp == nil { startTimestamp = f.timestamp }
        var record: [Double]? = nil
        let K = f.intrinsics
        if let c = circle, K.count == 3, K.allSatisfy({ $0.count == 3 }), K[0][0] > 0, K[1][1] > 0 {
            missingRun = 0
            let fx = K[0][0], fy = K[1][1]
            let sx = Double(f.cols) / Double(imageCols), sy = Double(f.rows) / Double(imageRows)
            let depth = CircleCloseupTracker.depthInside(f, centre: c, radius: radiusImage,
                                                         imageRows: imageRows, imageCols: imageCols)
            if let z = depth {
                radiusImage = fx * target.radius / z
                let ax = (c.x - K[0][2]) / fx, ay = (c.y - K[1][2]) / fy
                let distance = z * (1 + ax * ax + ay * ay).squareRoot()
                lastDistance = distance
                minDistance = min(minDistance, distance)
                u.distance = distance
                u.close = distance <= settings.closeDistance
            }
            let r = radiusImage
            u.centreImage = c
            u.radiusImage = r
            u.inView = c.x - r >= 0 && c.y - r >= 0 && c.x + r <= Double(imageCols - 1) && c.y + r <= Double(imageRows - 1)
            record = [c.x, c.y, r]
            var hits: [Int] = []
            if let z = depth {
                var seen = 0, good = 0
                let points = offsets, minConfidence = settings.minConfidence, tolerance = CircleCloseupTracker.depthTolerance
                f.depth.withUnsafeBytes { (raw: UnsafeRawBufferPointer) in
                    for (k, o) in points.enumerated() {
                        let x = c.x + o.x * fx / z, y = c.y + o.y * fy / z
                        let gx = Int(((x + 0.5) * sx - 0.5).rounded()), gy = Int(((y + 0.5) * sy - 0.5).rounded())
                        guard gx >= 0, gy >= 0, gx < f.cols, gy < f.rows else { continue }
                        seen += 1
                        let i = gy * f.cols + gx
                        if let conf = f.confidence, conf[conf.startIndex + i] < minConfidence { continue }
                        let d = Double(raw.loadUnaligned(fromByteOffset: i * 4, as: Float.self))
                        guard d.isFinite, d > 0, abs(d - z) < tolerance else { continue }
                        good += 1
                        hits.append(k)
                    }
                }
                if seen > 0 { u.goodDepthShare = Double(good) / Double(seen) }
            } else {
                u.goodDepthShare = 0
            }
            if u.close && (f.trackingState == nil || f.trackingState == "normal") {
                for k in hits { counts[k] += 1 }
            }
            let done = counts.reduce(0) { $0 + ($1 >= settings.observationsNeeded ? 1 : 0) }
            coverage = counts.isEmpty ? 0 : Double(done) / Double(counts.count)
            if coverage >= settings.coverageDone {
                stop = .coverage
            } else if u.inView, let last = lastDistance, last < settings.closeDistance + 0.05,
                      let share = u.goodDepthShare, share < settings.depthLostShare {
                lostRun += 1
                if lostRun >= settings.depthLostFrames { stop = .depthLost }
            } else {
                lostRun = 0
            }
        } else {
            missingRun += 1
            if missingRun >= settings.trackingLostFrames { stop = .trackingLost }
        }
        circles.append(record)
        if stop == nil, let t0 = startTimestamp, f.timestamp.isFinite, f.timestamp - t0 >= settings.maxSeconds {
            stop = .timeLimit
        }
        u.coverage = coverage
        u.stop = stop
        return u
    }
}// END depth-bundle-core

private func trackingString(_ state: ARCamera.TrackingState) -> String {
    switch state {
    case .normal:
        return "normal"
    case .notAvailable:
        return "not_available"
    case .limited(let reason):
        switch reason {
        case .initializing: return "limited:initializing"
        case .excessiveMotion: return "limited:excessive_motion"
        case .insufficientFeatures: return "limited:insufficient_features"
        case .relocalizing: return "limited:relocalizing"
        @unknown default: return "limited:other"
        }
    }
}

private struct FinishedCapture {
    let frames: [DepthBundleFrame]
    let photoIndex: Int
    let photo: CapturedImagePlanes
    let created: Date
    var extra: [String: Any] = [:]
    var source = CaptureSource()
}

private enum CaptureStage {
    case idle, overview, marking, closeup, reference, saving
}

/// Settings switch for the ARKit reference pass after an AVF-mode close-up (on unless turned off).
enum ReferencePassSetting {
    private static let key = "ARKitReferencePass"
    static var enabled: Bool {
        get { UserDefaults.standard.object(forKey: key) as? Bool ?? true }
        set { UserDefaults.standard.set(newValue, forKey: key) }
    }
}

/// Settings switch for the close-up step after each photo (on unless turned off).
enum CloseupSetting {
    private static let key = "CloseupStepEnabled"
    static var enabled: Bool {
        get { UserDefaults.standard.object(forKey: key) as? Bool ?? true }
        set { UserDefaults.standard.set(newValue, forKey: key) }
    }
}

/// Settings choice of the depth source for new captures (ARKit unless changed). The capture screen
/// reads it when it opens.
enum DepthSourceSetting: String {
    case arkit
    case avf

    private static let key = "DepthSource"
    static var current: DepthSourceSetting {
        get { UserDefaults.standard.string(forKey: key).flatMap { DepthSourceSetting(rawValue: $0) } ?? .arkit }
        set { UserDefaults.standard.set(newValue.rawValue, forKey: key) }
    }
}

class RecordSessionViewController : UIViewController, ARSessionDelegate {
    private let photoSize = 720
    // ARKit runs at 60 fps: the close-up keeps every 3rd depth frame and every 2nd video frame.
    private let closeupDepthStep = 3
    private let closeupVideoStep = 2
    // AVF mode: photos per capture; the 30 fps stream gives every 2nd depth frame to the close-up
    // and every camera image to its video.
    private let avfPhotos = 5
    private let avfCloseupDepthStep = 2

    private var unsupported: Bool = false
    private var arConfiguration: ARWorldTrackingConfiguration?
    private let session = ARSession()
    private var renderer: CameraRenderer?

    private var avfMode = false             // Settings > Depth source, read when the screen loads
    private var avfCamera: AVFDepthCamera?
    private var cameraReady = false
    private var cameraProblem: String?
    private var avfInfo: [String: Any] = [:]
    private var burst = PhotoBurst<CapturedImagePlanes>()
    private var burstNumber = 0
    private var burstInfo: [String: Any] = [:]   // from the first photo of the burst
    private var burstStarted = Date()

    private var sequencer = CaptureSequencer<CapturedImagePlanes>(framesBefore: 7, framesAfter: 7)
    private var busy = false            // from the shutter press until the capture is written
    private var buttonOn = false        // RecordButton's own pressed/idle state
    private var frameCounter = 0
    private var statusUntil = Date.distantPast
    private var savedCount = 0
    private let writeQueue = DispatchQueue(label: "3d_exporter.write", qos: .userInitiated)

    private var stage = CaptureStage.idle
    private var pendingCapture: FinishedCapture?
    private var tracker: CloseupTracker?
    private var circleTracker: CircleCloseupTracker?
    private var closeupFrames = 0
    private var closeupARFrames = 0
    private var lastDepthFrame: DepthBundleFrame?
    private var imageRows = 1440
    private var imageCols = 1920
    private var videoWriter: CloseupVideoWriter?
    private var videoUnavailable = false
    private let overlay = CloseupOverlay()

    private var pendingCloseup: CloseupRecording?
    private var referencePass: ReferencePass?
    private var referenceWriter: CloseupVideoWriter?
    private var referenceVideoUnavailable = false
    private var referenceImageSize = [1440, 1920]
    /// Simulator test: the reference pass takes synthetic frames instead of running ARKit.
    var simulatedReferencePass = false

    @IBOutlet private var rgbView: MetalView!
    @IBOutlet private var depthView: MetalView!
    @IBOutlet private var recordButton: RecordButton!
    @IBOutlet private var timeLabel: UILabel!
    @IBOutlet weak var fpsButton: UIButton!
    var dismissFunction: Optional<() -> Void> = Optional.none

    func setDismissFunction(_ fn: Optional<() -> Void>) {
        self.dismissFunction = fn
    }

    override func viewDidLoad() {
        avfMode = DepthSourceSetting.current == .avf
        self.renderer = CameraRenderer(rgbLayer: rgbView.layer, depthLayer: depthView.layer)
        // Camera image first (the xib and renderer default to depth); tapping the picture switches.
        renderer!.renderMode = .rgb
        rgbView.isHidden = false
        depthView.isHidden = true

        depthView.addGestureRecognizer(UITapGestureRecognizer(target: self, action: #selector(viewTapped)))
        rgbView.addGestureRecognizer(UITapGestureRecognizer(target: self, action: #selector(viewTapped)))

        setViewProperties()
        if avfMode {
            let camera = AVFDepthCamera()
            camera.onFrame = { [weak self] frame in self?.avfFrame(frame) }
            camera.onPhoto = { [weak self] shot in self?.avfPhoto(shot) }
            avfCamera = camera
        } else {
            session.delegate = self
        }

        recordButton.setCallback { (pressed: Bool) in
            self.shutterButtonChanged(pressed)
        }
        fpsButton.layer.masksToBounds = true
        fpsButton.layer.cornerRadius = 12.0
        fpsButton.isHidden = true   // shown as Skip / Done during the close-up step

        overlay.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(overlay)
        NSLayoutConstraint.activate([
            overlay.leadingAnchor.constraint(equalTo: depthView.leadingAnchor),
            overlay.trailingAnchor.constraint(equalTo: depthView.trailingAnchor),
            overlay.topAnchor.constraint(equalTo: depthView.topAnchor),
            overlay.bottomAnchor.constraint(equalTo: depthView.bottomAnchor),
        ])
        overlay.onMarked = { [weak self] centre, edge in
            self?.overlayMarked(centre: centre, edge: edge)
        }

        timeLabel.font = UIFont.monospacedDigitSystemFont(ofSize: 16, weight: .medium)
        timeLabel.numberOfLines = 2
        timeLabel.adjustsFontSizeToFitWidth = true
        timeLabel.minimumScaleFactor = 0.5
        timeLabel.text = avfMode ? "Point at the target\nAVF mode" : "Point at the target"
    }

    override func viewDidDisappear(_ animated: Bool) {
        cameraReady = false
        if avfMode { avfCamera?.stop() }
        session.pause()
    }

    override func viewWillDisappear(_ animated: Bool) {
        if stage == .marking || stage == .closeup {
            finishCloseup(reason: "left_screen", keepVideo: false)
        } else if stage == .reference {
            finishReference(reason: "left_screen", keepVideo: false)
        }
        sequencer.reset()
        burst.reset()
    }

    override func viewDidAppear(_ animated: Bool) {
        if avfMode {
            startAVF()
        } else {
            startSession()
        }
    }

    private func startSession() {
        let config = ARWorldTrackingConfiguration()
        arConfiguration = config
        if !ARWorldTrackingConfiguration.isSupported || !ARWorldTrackingConfiguration.supportsFrameSemantics(.sceneDepth) {
            print("AR is not supported.")
            unsupported = true
        } else {
            // Raw per-frame depth. Not smoothedSceneDepth, which is filtered over time.
            config.frameSemantics.insert(.sceneDepth)
            session.run(config)
        }
    }

    private func startAVF() {
        avfCamera?.start { [weak self] setup in
            guard let self else { return }
            switch setup {
            case .ready(let info):
                self.avfInfo = info
                self.cameraReady = true
                self.cameraProblem = nil
            case .unsupported:
                print("The LiDAR camera is not available.")
                self.unsupported = true
            case .denied:
                self.cameraProblem = "Camera access is off:\nSettings > 3d_exporter > Camera"
                self.showStatus(self.cameraProblem!, seconds: 3600)
            case .failed(let message):
                self.cameraProblem = "Camera setup failed:\n\(message)"
                self.showStatus(self.cameraProblem!, seconds: 3600)
            }
        }
    }

    // MARK: - Capture

    private func shutterButtonChanged(_ pressed: Bool) {
        buttonOn = pressed
        guard pressed else {
            // Pressing the button again during the close-up step ends it.
            if stage == .marking {
                finishCloseup(reason: "skipped")
            } else if stage == .closeup {
                finishCloseup(reason: "user_done")
            } else if stage == .reference {
                finishReference(reason: "user_done")
            }
            return
        }
        if unsupported {
            showUnsupportedAlert()
            return
        }
        if avfMode && !cameraReady {
            showStatus(cameraProblem ?? "The camera is starting...", seconds: cameraProblem == nil ? 2 : 3600)
            DispatchQueue.main.async { [weak self] in self?.releaseButton() }
            return
        }
        requestCapture()
    }

    private func releaseButton() {
        if buttonOn {
            recordButton.buttonPressed()   // back to idle; its callback reports false
        }
    }

    /// Starts a capture (ARKit: with the next depth frame; AVF mode: a burst of photos); false while
    /// one is already under way. Internal rather than private so the Simulator test can drive a
    /// capture with synthetic frames.
    @discardableResult
    func requestCapture() -> Bool {
        if avfMode { return requestBurst() }
        guard !busy, sequencer.requestShutter() else { return false }
        busy = true
        stage = .overview
        showStatus("Hold still...", seconds: 10)
        return true
    }

    private func copyDepthFrame(_ frame: ARFrame) -> DepthBundleFrame? {
        guard let sd = frame.sceneDepth,
              CVPixelBufferGetPixelFormatType(sd.depthMap) == kCVPixelFormatType_DepthFloat32,
              let depth = packPixelBuffer(sd.depthMap, plane: nil, bytesPerPixel: 4) else { return nil }
        var confidence: Data? = nil
        if let cm = sd.confidenceMap,
           CVPixelBufferGetPixelFormatType(cm) == kCVPixelFormatType_OneComponent8,
           let c = packPixelBuffer(cm, plane: nil, bytesPerPixel: 1),
           c.rows == depth.rows, c.cols == depth.cols {
            confidence = c.data
        }
        return DepthBundleFrame(depth: depth.data, confidence: confidence,
                                rows: depth.rows, cols: depth.cols,
                                timestamp: frame.timestamp,
                                intrinsics: DepthBundleWriter.matrixRows(frame.camera.intrinsics),
                                cameraToWorld: DepthBundleWriter.matrixRows(frame.camera.transform),
                                trackingState: trackingString(frame.camera.trackingState))
    }

    func session(_ session: ARSession, didUpdate frame: ARFrame) {
        if avfMode {
            referenceFrame(frame)
            return
        }
        self.renderer!.render(frame: frame)
        imageRows = CVPixelBufferGetHeight(frame.capturedImage)
        imageCols = CVPixelBufferGetWidth(frame.capturedImage)
        if stage == .closeup {
            closeupARFrames += 1
            if (closeupARFrames - 1) % closeupVideoStep == 0 { appendVideo(frame.capturedImage, timestamp: frame.timestamp) }
        }
        // Copy now: holding on to ARFrames stalls the session.
        guard let depthFrame = copyDepthFrame(frame) else { return }
        process(depthFrame: depthFrame, photo: { capturedPlanes(frame.capturedImage) })
    }

    /// One depth frame from the ARKit session (or a synthetic one in the Simulator test).
    func process(depthFrame: DepthBundleFrame, photo: () -> CapturedImagePlanes?) {
        frameCounter += 1
        lastDepthFrame = depthFrame
        if stage == .closeup {
            closeupStep(depthFrame)
            return
        }
        switch sequencer.add(depthFrame, photo: photo) {
        case .finished(let frames, let photoIndex, let image):
            let capture = FinishedCapture(frames: frames, photoIndex: photoIndex, photo: image, created: Date(),
                                          extra: ["depth_mode": "arkit"])
            imageRows = image.rows
            imageCols = image.cols
            captureReady(capture)
        case .photoUnavailable:
            captureWritten(.failure(DepthBundleError("unsupported camera image format")))
        case .none:
            break
        }
        if frameCounter % 15 == 0 && !busy && Date() >= statusUntil {
            updateGuidance(depthFrame)
        }
    }

    private func captureReady(_ capture: FinishedCapture) {
        if CloseupSetting.enabled {
            startMarking(capture)
        } else {
            finishCapture(capture, closeup: nil, note: "off")
        }
    }

    // MARK: - AVF mode

    private func requestBurst() -> Bool {
        guard !busy, burst.start(count: avfPhotos) else { return false }
        busy = true
        stage = .overview
        burstNumber += 1
        burstInfo = [:]
        burstStarted = Date()
        showStatus("Hold still... 0/\(avfPhotos)", seconds: 30)
        if cameraReady { avfCamera?.takePhoto() }
        let number = burstNumber
        DispatchQueue.main.asyncAfter(deadline: .now() + 30) { [weak self] in
            guard let self, self.busy, self.burstNumber == number, self.burst.isCapturing else { return }
            self.burst.reset()
            self.captureWritten(.failure(DepthBundleError("the camera did not deliver the photos")))
        }
        return true
    }

    private func avfPhoto(_ shot: AVFPhotoShot) {
        process(photoDepth: shot.depth, photo: { shot.planes }, info: shot.info, problem: shot.problem)
    }

    /// One photo of an AVF-mode burst from the camera (or a synthetic one in the Simulator test).
    /// `photo` is only called for the first photo of a burst.
    func process(photoDepth: DepthBundleFrame?, photo: () -> CapturedImagePlanes?,
                 info: [String: Any] = [:], problem: String? = nil) {
        guard burst.isCapturing else { return }
        if let problem {
            burst.reset()
            captureWritten(.failure(DepthBundleError(problem)))
            return
        }
        if burst.taken == 0 { burstInfo = info }
        switch burst.add(photoDepth, photo: photo) {
        case .next(let taken, let of):
            showStatus("Hold still... \(taken)/\(of)", seconds: 30)
            if cameraReady { avfCamera?.takePhoto() }
        case .finished(let frames, let photoIndex, let image):
            var extra = avfInfo
            for (key, value) in burstInfo { extra[key] = value }
            extra["burst_photos"] = frames.count
            extra["burst_seconds"] = Date().timeIntervalSince(burstStarted)
            extra["photo_pixel_size"] = [image.rows, image.cols]
            extra["depth_mode"] = "avf"
            let filtered = burstInfo["depth_filtered"] as? Bool ?? false
            let source = CaptureSource(captureAPI: "AVFoundation",
                                       depthSource: "builtInLiDARDepthCamera.photo." + (filtered ? "filtered" : "unfiltered"),
                                       photoSource: "AVCapturePhoto.pixelBuffer")
            captureReady(FinishedCapture(frames: frames, photoIndex: photoIndex, photo: image, created: Date(),
                                         extra: extra, source: source))
        case .photoUnavailable:
            captureWritten(.failure(DepthBundleError("unsupported camera image format")))
        case .failed(let message):
            captureWritten(.failure(DepthBundleError(message)))
        case .ignored:
            break
        }
    }

    private func avfFrame(_ frame: AVFStreamFrame) {
        renderer?.render(image: frame.image, depth: frame.depthView)
        imageRows = CVPixelBufferGetHeight(frame.image)
        imageCols = CVPixelBufferGetWidth(frame.image)
        if stage == .closeup { appendVideo(frame.image, timestamp: frame.imageTimestamp) }
        guard let depth = frame.depth else { return }
        processStream(frame: depth, circle: frame.circle, tracked: frame.tracked)
    }

    /// One frame of the AVF depth stream (or a synthetic one in the Simulator test). During the
    /// close-up, `circle` is where the image tracker sees the marked circle's centre (captured-image
    /// pixels, nil when lost); `tracked` is false for frames from before the tracker started.
    func processStream(frame: DepthBundleFrame, circle: (x: Double, y: Double)?, tracked: Bool = true) {
        frameCounter += 1
        lastDepthFrame = frame
        if stage == .closeup {
            if tracked { closeupStreamStep(frame, circle: circle) }
            return
        }
        if frameCounter % 8 == 0 && !busy && Date() >= statusUntil {
            updateGuidance(frame)
        }
    }

    // MARK: - Close-up step

    private func startMarking(_ capture: FinishedCapture) {
        pendingCapture = capture
        stage = .marking
        if rgbView.isHidden { viewTapped() }     // mark on the camera image, not the depth view
        overlay.showMarking()
        setButtonTitle("Skip")
        fpsButton.isHidden = false
        showStatus("Tap wound centre,\ndrag to its edge", seconds: 600)
    }

    /// Captured-image pixel under a point of the camera view. CameraRenderer draws the landscape
    /// image rotated 90 degrees clockwise over the whole view (texture u = view y, v = 1 - view x).
    private func imagePoint(_ p: CGPoint) -> (x: Double, y: Double) {
        let w = Double(max(overlay.bounds.width, 1)), h = Double(max(overlay.bounds.height, 1))
        return (Double(p.y) / h * Double(imageCols) - 0.5, (1 - Double(p.x) / w) * Double(imageRows) - 0.5)
    }

    private func viewPoint(_ q: (x: Double, y: Double)) -> CGPoint {
        let w = Double(overlay.bounds.width), h = Double(overlay.bounds.height)
        return CGPoint(x: (1 - (q.y + 0.5) / Double(imageRows)) * w, y: (q.x + 0.5) / Double(imageCols) * h)
    }

    private var viewPointsPerImagePixel: CGFloat { overlay.bounds.width / CGFloat(imageRows) }

    /// Without the system button's title fade, which left it blank right after being shown.
    private func setButtonTitle(_ title: String) {
        UIView.performWithoutAnimation {
            fpsButton.setTitle(title, for: .normal)
            fpsButton.layoutIfNeeded()
        }
    }

    private func overlayMarked(centre: CGPoint, edge: CGPoint) {
        markTarget(centre: imagePoint(centre), edge: imagePoint(edge))
    }

    /// The wound marked in captured-image pixels; starts the close-up recording. Internal for the
    /// Simulator test.
    @discardableResult
    func markTarget(centre: (x: Double, y: Double), edge: (x: Double, y: Double)) -> Bool {
        guard stage == .marking else { return false }
        guard var frame = lastDepthFrame else {
            showStatus("No depth there.\nTap the wound again", seconds: 600)
            overlay.showMarking()
            return false
        }
        // Without camera tracking the target lives in the marking frame's camera axes.
        if avfMode { frame.cameraToWorld = DepthBundleFrame.identityPose }
        guard let target = CloseupTarget.mark(frame: frame, imageRows: imageRows, imageCols: imageCols,
                                              centre: centre, edge: edge) else {
            showStatus("No depth there.\nTap the wound again", seconds: 600)
            overlay.showMarking()
            return false
        }
        if avfMode {
            circleTracker = CircleCloseupTracker(target: target, imageRows: imageRows, imageCols: imageCols)
            avfCamera?.startTracking(centre: target.centreImage, radius: target.radiusImage)
        } else {
            tracker = CloseupTracker(target: target, imageRows: imageRows, imageCols: imageCols)
        }
        closeupFrames = 0
        closeupARFrames = 0
        videoUnavailable = false
        stage = .closeup
        setButtonTitle("Done")
        overlay.showTracking(centre: viewPoint(target.centreImage),
                             radius: CGFloat(target.radiusImage) * viewPointsPerImagePixel, progress: 0)
        showStatus("Move slowly toward\nthe circle", seconds: 600)
        return true
    }

    private func closeupStep(_ frame: DepthBundleFrame) {
        closeupFrames += 1
        guard tracker != nil, (closeupFrames - 1) % closeupDepthStep == 0 else { return }
        showCloseup(tracker!.add(frame))
    }

    private func closeupStreamStep(_ frame: DepthBundleFrame, circle: (x: Double, y: Double)?) {
        closeupFrames += 1
        guard circleTracker != nil, (closeupFrames - 1) % avfCloseupDepthStep == 0 else { return }
        showCloseup(circleTracker!.add(frame, circle: circle))
    }

    private func showCloseup(_ update: CloseupTracker.Update) {
        if let c = update.centreImage, let r = update.radiusImage {
            overlay.showTracking(centre: viewPoint(c), radius: CGFloat(r) * viewPointsPerImagePixel,
                                 progress: update.coverage)
        }
        showStatus(closeupHint(update), seconds: 600)
        if let stop = update.stop {
            finishCloseup(reason: stop.rawValue)
        }
    }

    private func closeupHint(_ u: CloseupTracker.Update) -> String {
        let distance = u.distance.map { String(format: "%.1f cm", $0 * 100) } ?? "--"
        let line = "\(distance)  covered \(Int((u.coverage * 100).rounded()))%"
        let hint: String
        if !u.inView {
            hint = "keep the circle in view"
        } else if let share = u.goodDepthShare, share < 0.5, (u.distance ?? 1) < 0.2 {
            hint = "too close, move back a bit"
        } else if !u.close {
            hint = "move slowly closer"
        } else {
            hint = "hold here, move gently"
        }
        return line + "\n" + hint
    }

    private func appendVideo(_ image: CVPixelBuffer, timestamp: Double) {
        if videoWriter == nil && !videoUnavailable {
            videoWriter = CloseupVideoWriter(width: CVPixelBufferGetWidth(image), height: CVPixelBufferGetHeight(image))
            videoUnavailable = videoWriter == nil
        }
        videoWriter?.append(image, timestamp: timestamp)
    }

    /// Ends the marking or close-up stage and writes the capture (with whatever the close-up recorded).
    private func finishCloseup(reason: String, keepVideo: Bool = true) {
        guard stage == .marking || stage == .closeup, let capture = pendingCapture else { return }
        pendingCapture = nil
        stage = .saving
        overlay.hide()
        fpsButton.isHidden = true
        avfCamera?.stopTracking()
        var recording: CloseupRecording?
        if let t = tracker, !t.frames.isEmpty {
            recording = CloseupRecording(frames: t.frames, target: t.target, stopReason: reason, coverage: t.coverage,
                                         minDistance: t.minDistance.isFinite ? t.minDistance : nil,
                                         settings: t.settings.asDictionary, imageSize: [t.imageRows, t.imageCols])
        } else if let t = circleTracker, !t.frames.isEmpty {
            recording = CloseupRecording(frames: t.frames, target: t.target, stopReason: reason, coverage: t.coverage,
                                         minDistance: t.minDistance.isFinite ? t.minDistance : nil,
                                         settings: t.settings.asDictionary, tracking: "vision", circles: t.circles,
                                         world: "camera axes of the marking frame (x right, y up, z toward the viewer); no camera tracking",
                                         imageSize: [t.imageRows, t.imageCols])
        }
        tracker = nil
        circleTracker = nil
        let writer = videoWriter
        videoWriter = nil
        guard let recording else {
            writer?.cancel()
            var c = capture
            if avfMode { c.extra["arkit_reference_step"] = "no_closeup" }
            finishCapture(c, closeup: nil, note: reason)
            return
        }
        guard keepVideo, let writer else {
            writer?.cancel()
            closeupRecorded(capture, recording, leaving: !keepVideo)
            return
        }
        showStatus("Saving video...", seconds: 30)
        writer.finish { data in
            DispatchQueue.main.async { [weak self] in
                var withVideo = recording
                if let data {
                    withVideo.video = CloseupVideo(name: "closeup/video.mp4", data: data, timestamps: writer.timestamps,
                                                   rows: writer.rows, cols: writer.cols)
                }
                self?.closeupRecorded(capture, withVideo, leaving: false)
            }
        }
    }

    // MARK: - ARKit reference pass (AVF mode, after the close-up)

    /// AVF mode follows a recorded close-up with the ARKit reference pass (Settings); otherwise, or
    /// when leaving the screen, the capture is saved straight away.
    private func closeupRecorded(_ capture: FinishedCapture, _ recording: CloseupRecording, leaving: Bool) {
        guard avfMode else {
            finishCapture(capture, closeup: recording, note: "recorded")
            return
        }
        var c = capture
        if leaving {
            c.extra["arkit_reference_step"] = "left_screen"
        } else if !ReferencePassSetting.enabled {
            c.extra["arkit_reference_step"] = "off"
        } else if !simulatedReferencePass && !(ARWorldTrackingConfiguration.isSupported
                                               && ARWorldTrackingConfiguration.supportsFrameSemantics(.sceneDepth)) {
            c.extra["arkit_reference_step"] = "unsupported"
        } else {
            startReference(c, closeup: recording)
            return
        }
        finishCapture(c, closeup: recording, note: "recorded")
    }

    private func startReference(_ capture: FinishedCapture, closeup: CloseupRecording) {
        pendingCapture = capture
        pendingCloseup = closeup
        referencePass = ReferencePass()
        referenceWriter = nil
        referenceVideoUnavailable = false
        referenceImageSize = [imageRows, imageCols]
        stage = .reference
        setButtonTitle("Done")
        fpsButton.isHidden = false
        showStatus("ARKit reference:\nstarting...", seconds: 600)
        guard !simulatedReferencePass else { return }
        // ARKit cannot open the camera until the AVF session has stopped.
        cameraReady = false
        avfCamera?.stop { [weak self] in
            guard let self, self.stage == .reference else { return }
            self.session.delegate = self
            let config = ARWorldTrackingConfiguration()
            config.frameSemantics.insert(.sceneDepth)
            self.session.run(config, options: [.resetTracking, .removeExistingAnchors])
        }
        let number = burstNumber
        DispatchQueue.main.asyncAfter(deadline: .now() + 6) { [weak self] in
            guard let self, self.stage == .reference, self.burstNumber == number,
                  (self.referencePass?.seen ?? 0) == 0 else { return }
            self.finishReference(reason: "no_arkit_frames")
        }
    }

    private func referenceFrame(_ frame: ARFrame) {
        guard stage == .reference else { return }
        renderer?.render(frame: frame)
        referenceImageSize = [CVPixelBufferGetHeight(frame.capturedImage), CVPixelBufferGetWidth(frame.capturedImage)]
        // Copy now: holding on to ARFrames stalls the session.
        guard let depthFrame = copyDepthFrame(frame) else { return }
        if processReference(depthFrame) {
            appendReferenceVideo(frame.capturedImage, timestamp: frame.timestamp)
        }
    }

    /// One ARKit frame of the reference pass (or a synthetic one in the Simulator test). Returns
    /// whether its camera image belongs in the reference video.
    @discardableResult
    func processReference(_ frame: DepthBundleFrame) -> Bool {
        guard stage == .reference, var pass = referencePass else { return false }
        let stop = pass.add(frame)
        referencePass = pass
        if pass.seen % 6 == 1 { showStatus(referenceHint(frame, pass), seconds: 600) }
        if let stop {
            finishReference(reason: stop.rawValue)
            return false
        }
        return pass.lastTakesVideo
    }

    private func referenceHint(_ f: DepthBundleFrame, _ pass: ReferencePass) -> String {
        let secs = Int(pass.seconds.rounded(.down))
        guard f.trackingState == "normal" else {
            return "ARKit reference  \(secs) s\nstarting, move slowly"
        }
        let d = DepthBundleWriter.centreStats(f).distanceM.map { String(format: "%.1f cm", $0 * 100) } ?? "--"
        let hint = pass.seconds < 4 ? "move back to about 25 cm" : "now slowly toward the wound"
        return "ARKit  \(d)  \(secs) s\n\(hint)"
    }

    private func appendReferenceVideo(_ image: CVPixelBuffer, timestamp: Double) {
        guard stage == .reference else { return }
        if referenceWriter == nil && !referenceVideoUnavailable {
            referenceWriter = CloseupVideoWriter(width: CVPixelBufferGetWidth(image), height: CVPixelBufferGetHeight(image))
            referenceVideoUnavailable = referenceWriter == nil
        }
        referenceWriter?.append(image, timestamp: timestamp)
    }

    /// Ends the reference pass, saves the capture with the close-up and whatever ARKit recorded, and
    /// gives the camera back to AVFoundation.
    private func finishReference(reason: String, keepVideo: Bool = true) {
        guard stage == .reference, var capture = pendingCapture else { return }
        let closeup = pendingCloseup
        pendingCapture = nil
        pendingCloseup = nil
        stage = .saving
        fpsButton.isHidden = true
        let pass = referencePass
        referencePass = nil
        let writer = referenceWriter
        referenceWriter = nil
        if !simulatedReferencePass {
            session.pause()
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { [weak self] in
                guard let self, self.viewIfLoaded?.window != nil else { return }
                self.startAVF()
            }
        }
        guard let pass, !pass.frames.isEmpty else {
            writer?.cancel()
            capture.extra["arkit_reference_step"] = reason == "user_done" ? "skipped" : reason
            finishCapture(capture, closeup: closeup, note: "recorded")
            return
        }
        capture.extra["arkit_reference_step"] = "recorded"
        let finished = capture
        let recording = ReferenceRecording(frames: pass.frames, stopReason: reason, seconds: pass.seconds,
                                           imageSize: referenceImageSize, settings: pass.settings.asDictionary)
        guard keepVideo, let writer else {
            writer?.cancel()
            finishCapture(finished, closeup: closeup, note: "recorded", reference: recording)
            return
        }
        showStatus("Saving video...", seconds: 30)
        writer.finish { data in
            DispatchQueue.main.async { [weak self] in
                var withVideo = recording
                if let data {
                    withVideo.video = CloseupVideo(name: "arkit_reference/video.mp4", data: data,
                                                   timestamps: writer.timestamps, rows: writer.rows, cols: writer.cols)
                }
                self?.finishCapture(finished, closeup: closeup, note: "recorded", reference: withVideo)
            }
        }
    }

    func session(_ session: ARSession, didFailWithError error: Error) {
        print("ARKit session failed: \(error.localizedDescription)")
        if avfMode && stage == .reference {
            finishReference(reason: "arkit_failed")
        }
    }

    // MARK: - Writing

    private func finishCapture(_ capture: FinishedCapture, closeup: CloseupRecording?, note: String,
                               reference: ReferenceRecording? = nil) {
        stage = .saving
        let geometry = PhotoGeometry(sourceRows: capture.photo.rows, sourceCols: capture.photo.cols,
                                     outSize: photoSize)
        let device = deviceInfo()
        showStatus("Saving...", seconds: 30)
        writeQueue.async {
            let result: Result<SavedCapture, Error>
            do {
                result = .success(try RecordSessionViewController.writeCapture(capture, closeup: closeup, note: note,
                                                                               reference: reference,
                                                                               geometry: geometry, device: device))
            } catch {
                result = .failure(error)
            }
            DispatchQueue.main.async { [weak self] in
                self?.captureWritten(result)
            }
        }
    }

    private static func writeCapture(_ capture: FinishedCapture, closeup: CloseupRecording?, note: String,
                                     reference: ReferenceRecording? = nil,
                                     geometry g: PhotoGeometry, device: [String: Any]) throws -> SavedCapture {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyyMMdd_HHmmss_SSS"
        let id = "cap_" + formatter.string(from: capture.created)

        let rgba = DepthBundleWriter.renderPhoto(luma: capture.photo.luma, chroma: capture.photo.chroma,
                                                 chromaCols: capture.photo.chromaCols, geometry: g,
                                                 videoRange: capture.photo.videoRange)
        guard let jpeg = DepthBundleWriter.jpeg(rgba: rgba, size: g.outSize) else {
            throw DepthBundleError("could not encode the photo")
        }
        var extra = capture.extra
        extra["closeup_step"] = note
        let zip = try DepthBundleWriter.makeBundle(frames: capture.frames, photoIndex: capture.photoIndex,
                                                   geometry: g, device: device, extra: extra,
                                                   created: capture.created, source: capture.source,
                                                   photo: (name: "\(id).jpg", jpeg: jpeg),
                                                   closeup: closeup, reference: reference)
        // Depth bundle first, so a reader that sees the photo can expect its bundle to be complete.
        let place = try CaptureStorage.save([(name: "\(id)_depth.zip", data: zip), (name: "\(id).jpg", data: jpeg)])
        // Short enough for the two-line status label on a phone.
        let unit = capture.source.captureAPI == "ARKit" ? "frames" : "photos"
        var counts = closeup.map { "\(capture.frames.count) + \($0.frames.count) close-up" } ?? "\(capture.frames.count) \(unit)"
        if let reference { counts += " + \(reference.frames.count) ARKit" }
        return SavedCapture(name: "\(id) (\(counts))", place: place)
    }

    private func captureWritten(_ result: Result<SavedCapture, Error>) {
        busy = false
        stage = .idle
        overlay.hide()
        fpsButton.isHidden = true
        switch result {
        case .success(let saved):
            savedCount += 1
            switch saved.place {
            case .app:
                showStatus("Saved #\(savedCount)\n\(saved.name)", seconds: 3)
            case .folder(let folder):
                showStatus("Saved #\(savedCount) to \(folder)\n\(saved.name)", seconds: 3)
            case .appInstead(let folder, let reason):
                print("Could not save to \(folder): \(reason)")
                showStatus("Saved #\(savedCount) on iPhone, not in \(folder)\n\(saved.name)", seconds: 8)
            }
        case .failure(let error):
            showStatus("Save failed:\n\(error.localizedDescription)", seconds: 8)
        }
        releaseButton()
    }

    private func deviceInfo() -> [String: Any] {
        var u = utsname()
        uname(&u)
        let machine = withUnsafeBytes(of: u.machine) { raw in
            String(decoding: raw.prefix(while: { $0 != 0 }), as: UTF8.self)
        }
        let info = Bundle.main.infoDictionary
        let short = info?["CFBundleShortVersionString"] as? String ?? "?"
        let build = info?["CFBundleVersion"] as? String ?? "?"
        return [
            "model_identifier": machine,
            "ios_version": UIDevice.current.systemVersion,
            "app_version": "\(short) (\(build))",
            "app_name": "3d_exporter",
        ]
    }

    // MARK: - On-screen status

    private func showStatus(_ text: String, seconds: Double) {
        statusUntil = Date().addingTimeInterval(seconds)
        timeLabel.text = text
    }

    private func updateGuidance(_ frame: DepthBundleFrame) {
        let stats = DepthBundleWriter.centreStats(frame)
        guard let distance = stats.distanceM else {
            timeLabel.text = "No depth"
            return
        }
        var line = String(format: "%.1f cm", distance * 100)
        if let high = stats.highConfidence {
            line += String(format: "  conf %.0f%%", high * 100)
        } else if let valid = stats.validShare {
            line += String(format: "  valid %.0f%%", valid * 100)
        }
        let hint: String
        if distance < 0.18 { hint = "move back" }
        else if distance > 0.35 { hint = "move closer" }
        else { hint = "ready" }
        timeLabel.text = line + "\n" + hint
    }

    @objc func viewTapped() {
        switch renderer!.renderMode {
            case .depth:
                renderer!.renderMode = RenderMode.rgb
                rgbView.isHidden = false
                depthView.isHidden = true
            case .rgb:
                renderer!.renderMode = RenderMode.depth
                depthView.isHidden = false
                rgbView.isHidden = true
        }
    }

    /// The xib's FPS button, reused as Skip (while marking) and Done (while recording the close-up).
    @IBAction func fpsButtonTapped() {
        switch stage {
        case .marking:
            finishCloseup(reason: "skipped")
        case .closeup:
            finishCloseup(reason: "user_done")
        case .reference:
            finishReference(reason: "user_done")
        default:
            break
        }
    }

    private func setViewProperties() {
        self.view.backgroundColor = UIColor(named: "BackgroundColor")
    }

    private func showUnsupportedAlert() {
        let message = avfMode
            ? "AVF mode needs the LiDAR camera (iPhone 12 Pro or later, iOS 16 or later)."
            : "This device doesn't seem to have the required level of ARKit support."
        let alert = UIAlertController(title: "Unsupported device", message: message, preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: "OK", style: .default, handler: { _ in
            self.dismissFunction?()
        }))
        self.present(alert, animated: true)
    }
}
private struct SavedCapture {
    let name: String
    let place: CaptureStorage.Place
}

// MARK: - Where captures are saved

/// Captures go to the app's own Documents/captures folder, or, once a folder has been chosen in
/// Settings (On My iPhone or iCloud Drive; iOS does not let apps pick folders in OneDrive and other
/// third-party providers), only to that folder.
/// iOS grants access to an outside folder only through the document picker, so the choice is
/// kept as a bookmark of the picked URL. If the chosen folder cannot be written, the capture is
/// saved in the app folder instead so it is never lost.
enum CaptureStorage {
    enum Place: Equatable {
        case app
        case folder(String)
        case appInstead(folder: String, reason: String)
    }

    private static let bookmarkKey = "CaptureFolderBookmark"
    private static let nameKey = "CaptureFolderName"

    /// Display name of the chosen folder; nil when captures stay in the app folder.
    static var chosenFolderName: String? {
        guard UserDefaults.standard.data(forKey: bookmarkKey) != nil else { return nil }
        return UserDefaults.standard.string(forKey: nameKey) ?? "chosen folder"
    }

    static func appFolder() throws -> URL {
        let fm = FileManager.default
        let docs = try fm.url(for: .documentDirectory, in: .userDomainMask, appropriateFor: nil, create: true)
        let dir = docs.appendingPathComponent("captures", isDirectory: true)
        try fm.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    /// Remembers a folder returned by the document picker for all later captures.
    static func choose(_ url: URL) throws {
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        let bookmark = try url.bookmarkData(options: .minimalBookmark, includingResourceValuesForKeys: nil,
                                            relativeTo: nil)
        let name = (try? url.resourceValues(forKeys: [.localizedNameKey]).localizedName) ?? url.lastPathComponent
        UserDefaults.standard.set(bookmark, forKey: bookmarkKey)
        UserDefaults.standard.set(name, forKey: nameKey)
    }

    static func useAppFolder() {
        UserDefaults.standard.removeObject(forKey: bookmarkKey)
        UserDefaults.standard.removeObject(forKey: nameKey)
    }

    private static func chosenFolder() throws -> URL? {
        guard let data = UserDefaults.standard.data(forKey: bookmarkKey) else { return nil }
        var stale = false
        let url: URL
        do {
            url = try URL(resolvingBookmarkData: data, bookmarkDataIsStale: &stale)
        } catch {
            throw DepthBundleError("the folder is no longer available; choose it again in Settings")
        }
        if stale {
            let scoped = url.startAccessingSecurityScopedResource()
            if let fresh = try? url.bookmarkData(options: .minimalBookmark, includingResourceValuesForKeys: nil,
                                                 relativeTo: nil) {
                UserDefaults.standard.set(fresh, forKey: bookmarkKey)
            }
            if scoped { url.stopAccessingSecurityScopedResource() }
        }
        return url
    }

    static func save(_ files: [(name: String, data: Data)]) throws -> Place {
        let folder: URL?
        do {
            folder = try chosenFolder()
        } catch {
            try writeToApp(files)
            return .appInstead(folder: chosenFolderName ?? "chosen folder", reason: error.localizedDescription)
        }
        guard let folder else {
            try writeToApp(files)
            return .app
        }
        let name = chosenFolderName ?? folder.lastPathComponent
        do {
            try write(files, into: folder)
            return .folder(name)
        } catch {
            try writeToApp(files)
            return .appInstead(folder: name, reason: error.localizedDescription)
        }
    }

    /// Writes and removes a small file in the chosen folder: nil when that works, else the problem.
    static func checkChosenFolder() -> String? {
        do {
            guard let folder = try chosenFolder() else { return nil }
            let name = "3d_exporter_write_check.txt"
            try write([(name: name, data: Data("3d_exporter can save here\n".utf8))], into: folder)
            let scoped = folder.startAccessingSecurityScopedResource()
            defer { if scoped { folder.stopAccessingSecurityScopedResource() } }
            var error: NSError?
            NSFileCoordinator().coordinate(writingItemAt: folder.appendingPathComponent(name),
                                           options: .forDeleting, error: &error) { url in
                try? FileManager.default.removeItem(at: url)
            }
            return nil
        } catch {
            return error.localizedDescription
        }
    }

    private static func writeToApp(_ files: [(name: String, data: Data)]) throws {
        let dir = try appFolder()
        for file in files {
            try file.data.write(to: dir.appendingPathComponent(file.name), options: .atomic)
        }
    }

    /// Coordinated writes, so a file provider such as OneDrive sees whole files and uploads them.
    private static func write(_ files: [(name: String, data: Data)], into folder: URL) throws {
        let scoped = folder.startAccessingSecurityScopedResource()
        defer { if scoped { folder.stopAccessingSecurityScopedResource() } }
        var written: [URL] = []
        do {
            for file in files {
                let target = folder.appendingPathComponent(file.name)
                var coordinationError: NSError?
                var writeError: Error?
                NSFileCoordinator().coordinate(writingItemAt: target, options: .forReplacing,
                                               error: &coordinationError) { url in
                    do { try file.data.write(to: url) } catch { writeError = error }
                }
                if let error = coordinationError { throw error }
                if let error = writeError { throw error }
                written.append(target)
            }
        } catch {
            // The whole capture goes to the app folder instead; do not leave half of it here.
            for url in written { try? FileManager.default.removeItem(at: url) }
            throw error
        }
    }
}

// MARK: - Close-up step views and video

/// Drawn over the camera view. While marking, a touch sets the wound centre and the drag sets its
/// edge; while recording, it shows the marked circle where it is now and a ring for coverage.
final class CloseupOverlay: UIView {
    var onMarked: ((CGPoint, CGPoint) -> Void)?
    private let circle = CAShapeLayer()
    private let ring = CAShapeLayer()
    private let dot = CAShapeLayer()
    private var marking = false
    private var touchStart: CGPoint?

    override init(frame: CGRect) {
        super.init(frame: frame)
        setup()
    }

    required init?(coder: NSCoder) {
        super.init(coder: coder)
        setup()
    }

    private func setup() {
        backgroundColor = .clear
        isMultipleTouchEnabled = false
        circle.fillColor = UIColor.clear.cgColor
        circle.strokeColor = UIColor.white.cgColor
        circle.lineWidth = 2
        circle.lineDashPattern = [6, 4]
        ring.fillColor = UIColor.clear.cgColor
        ring.strokeColor = UIColor.systemGreen.cgColor
        ring.lineWidth = 6
        ring.lineCap = .round
        dot.fillColor = UIColor.systemRed.cgColor
        for l in [circle, ring, dot] { layer.addSublayer(l) }
        hide()
    }

    func hide() {
        isHidden = true
        marking = false
        touchStart = nil
        clear()
    }

    func showMarking() {
        isHidden = false
        marking = true
        isUserInteractionEnabled = true
    }

    func showTracking(centre: CGPoint, radius: CGFloat, progress: Double) {
        isHidden = false
        marking = false
        isUserInteractionEnabled = false
        draw(centre: centre, radius: radius, progress: progress)
    }

    private func clear() {
        circle.path = nil
        ring.path = nil
        dot.path = nil
    }

    private func draw(centre: CGPoint, radius: CGFloat, progress: Double?) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        let r = max(radius, 4)
        circle.path = UIBezierPath(arcCenter: centre, radius: r, startAngle: 0, endAngle: 2 * .pi, clockwise: true).cgPath
        dot.path = UIBezierPath(ovalIn: CGRect(x: centre.x - 5, y: centre.y - 5, width: 10, height: 10)).cgPath
        if let progress {
            ring.path = UIBezierPath(arcCenter: centre, radius: r + 8, startAngle: -.pi / 2, endAngle: 1.5 * .pi,
                                     clockwise: true).cgPath
            ring.strokeEnd = CGFloat(min(max(progress, 0), 1))
        } else {
            ring.path = nil
        }
        CATransaction.commit()
    }

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent?) {
        guard marking, let t = touches.first else { return }
        let p = t.location(in: self)
        touchStart = p
        draw(centre: p, radius: 4, progress: nil)
    }

    override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent?) {
        guard marking, let s = touchStart, let t = touches.first else { return }
        let p = t.location(in: self)
        draw(centre: s, radius: hypot(p.x - s.x, p.y - s.y), progress: nil)
    }

    override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent?) {
        guard marking, let s = touchStart, let t = touches.first else { return }
        touchStart = nil
        onMarked?(s, t.location(in: self))
    }

    override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent?) {
        touchStart = nil
    }
}

/// HEVC video of the camera image during the close-up step. Pixels stay landscape, as captured;
/// the track is tagged to play upright.
final class CloseupVideoWriter {
    let url: URL
    let rows: Int
    let cols: Int
    private(set) var timestamps: [Double] = []
    private let writer: AVAssetWriter
    private let input: AVAssetWriterInput
    private let adaptor: AVAssetWriterInputPixelBufferAdaptor
    private var firstTimestamp: Double?

    init?(width: Int, height: Int) {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("closeup_\(UUID().uuidString).mp4")
        guard let writer = try? AVAssetWriter(outputURL: url, fileType: .mp4) else { return nil }
        let settings: [String: Any] = [
            AVVideoCodecKey: AVVideoCodecType.hevc,
            AVVideoWidthKey: width,
            AVVideoHeightKey: height,
            AVVideoCompressionPropertiesKey: [AVVideoAverageBitRateKey: 8_000_000],
        ]
        let input = AVAssetWriterInput(mediaType: .video, outputSettings: settings)
        input.expectsMediaDataInRealTime = true
        input.transform = CGAffineTransform(rotationAngle: .pi / 2)
        guard writer.canAdd(input) else { return nil }
        writer.add(input)
        let adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: input, sourcePixelBufferAttributes: nil)
        guard writer.startWriting() else { return nil }
        self.url = url
        self.rows = height
        self.cols = width
        self.writer = writer
        self.input = input
        self.adaptor = adaptor
    }

    func append(_ buffer: CVPixelBuffer, timestamp: Double) {
        guard writer.status == .writing else { return }
        if firstTimestamp == nil {
            firstTimestamp = timestamp
            writer.startSession(atSourceTime: .zero)
        }
        guard input.isReadyForMoreMediaData, let t0 = firstTimestamp else { return }
        let time = CMTime(seconds: timestamp - t0, preferredTimescale: 6000)
        if adaptor.append(buffer, withPresentationTime: time) {
            timestamps.append(timestamp)
        }
    }

    /// The finished file's bytes, or nil if nothing was written or encoding failed. `done` runs on
    /// any queue.
    func finish(_ done: @escaping (Data?) -> Void) {
        guard firstTimestamp != nil, writer.status == .writing else {
            cancel()
            done(nil)
            return
        }
        input.markAsFinished()
        writer.finishWriting { [self] in
            let data = writer.status == .completed ? try? Data(contentsOf: url) : nil
            try? FileManager.default.removeItem(at: url)
            done(data)
        }
    }

    func cancel() {
        if writer.status == .writing { writer.cancelWriting() }
        try? FileManager.default.removeItem(at: url)
    }
}

// MARK: - AVF mode camera

/// One synchronised frame of the AVF stream: the camera image (420f, landscape as captured), its
/// depth (Float32, intrinsics for the camera image, no pose), a Metal-ready copy of the depth for the
/// depth view, and during the close-up the tracked circle centre.
struct AVFStreamFrame {
    let image: CVPixelBuffer
    let imageTimestamp: Double
    let depth: DepthBundleFrame?
    let depthView: CVPixelBuffer?
    let circle: (x: Double, y: Double)?
    let tracked: Bool              // the circle tracker ran on this frame
}

/// One photo of an AVF-mode burst, converted on the photo callback's queue.
struct AVFPhotoShot {
    var depth: DepthBundleFrame?
    var planes: CapturedImagePlanes?
    var info: [String: Any] = [:]
    var problem: String?
}

/// Follows the marked circle in the camera image with Vision's object tracker. Captured-image pixels,
/// x right, y down, pixel (0, 0) is the centre of the top-left pixel. Not thread-safe: use it from one
/// queue.
final class CircleTracker {
    private var handler = VNSequenceRequestHandler()
    private var request: VNTrackObjectRequest?
    private(set) var lastError: Error?
    private(set) var lastConfidence: Float = 0
    var minConfidence: Float = 0.3

    var isTracking: Bool { request != nil }

    /// The tracked box is a square 3 radii wide (some surroundings help the tracker); it is taken
    /// from the next image passed to track().
    func start(centre: (x: Double, y: Double), radius: Double, imageRows: Int, imageCols: Int) {
        let w = Double(imageCols), h = Double(imageRows)
        let side = min(3 * max(radius, 10), min(w, h))
        let x0 = min(max((centre.x + 0.5 - side / 2) / w, 0), 1 - side / w)
        let y0 = min(max(1 - (centre.y + 0.5 + side / 2) / h, 0), 1 - side / h)   // Vision: origin bottom left
        let box = CGRect(x: x0, y: y0, width: side / w, height: side / h)
        let r = VNTrackObjectRequest(detectedObjectObservation: VNDetectedObjectObservation(boundingBox: box))
        r.trackingLevel = .accurate
        handler = VNSequenceRequestHandler()
        request = r
        lastError = nil
    }

    func stop() {
        request = nil
    }

    /// Circle centre in this image, or nil when the tracker is not sure where it is.
    func track(_ image: CVPixelBuffer) -> (x: Double, y: Double)? {
        guard let request else { return nil }
        do {
            try handler.perform([request], on: image, orientation: .up)
        } catch {
            lastError = error
            return nil
        }
        guard let seen = request.results?.first as? VNDetectedObjectObservation else { return nil }
        request.inputObservation = seen
        lastConfidence = seen.confidence
        guard seen.confidence >= minConfidence else { return nil }
        let b = seen.boundingBox
        let w = Double(CVPixelBufferGetWidth(image)), h = Double(CVPixelBufferGetHeight(image))
        return (Double(b.midX) * w - 0.5, (1 - Double(b.midY)) * h - 0.5)
    }
}

/// AVFoundation LiDAR camera for AVF mode: one session with a photo output (photos with unfiltered
/// depth for the capture), and video plus unfiltered depth data outputs joined by a synchroniser (the
/// preview, distance guidance and the close-up step).
final class AVFDepthCamera: NSObject, AVCaptureDataOutputSynchronizerDelegate, AVCapturePhotoCaptureDelegate {
    enum Setup {
        case ready([String: Any])
        case unsupported
        case denied
        case failed(String)
    }

    var onFrame: ((AVFStreamFrame) -> Void)?     // main queue
    var onPhoto: ((AVFPhotoShot) -> Void)?       // main queue

    let session = AVCaptureSession()
    private let sessionQueue = DispatchQueue(label: "3d_exporter.avf.session")
    private let dataQueue = DispatchQueue(label: "3d_exporter.avf.data", qos: .userInitiated)
    private let photoOutput = AVCapturePhotoOutput()
    private let videoOutput = AVCaptureVideoDataOutput()
    private let depthOutput = AVCaptureDepthDataOutput()
    private var synchronizer: AVCaptureDataOutputSynchronizer?
    private var configured = false              // sessionQueue
    private var info: [String: Any] = [:]       // sessionQueue
    private var photoFormat = kCVPixelFormatType_420YpCbCr8BiPlanarFullRange
    private let tracker = CircleTracker()       // dataQueue
    private var frameInFlight = false           // dataQueue

    static func fourCC(_ code: OSType) -> String {
        let bytes = [24, 16, 8, 0].map { UInt8((code >> UInt32($0)) & 0xFF) }
        return String(bytes: bytes, encoding: .ascii) ?? "\(code)"
    }

    private static var lidarAvailable: Bool {
        if #available(iOS 16.0, *) {
            return AVCaptureDevice.default(.builtInLiDARDepthCamera, for: .video, position: .back) != nil
        }
        return false
    }

    /// `done` runs on the main queue.
    func start(_ done: @escaping (Setup) -> Void) {
        let finish = { (setup: Setup) in DispatchQueue.main.async { done(setup) } }
        guard AVFDepthCamera.lidarAvailable else {
            finish(.unsupported)
            return
        }
        switch AVCaptureDevice.authorizationStatus(for: .video) {
        case .authorized:
            sessionQueue.async { finish(self.configureAndRun()) }
        case .notDetermined:
            AVCaptureDevice.requestAccess(for: .video) { granted in
                if granted {
                    self.sessionQueue.async { finish(self.configureAndRun()) }
                } else {
                    finish(.denied)
                }
            }
        default:
            finish(.denied)
        }
    }

    /// `done` runs on the main queue once the session has stopped and released the camera.
    func stop(_ done: (() -> Void)? = nil) {
        sessionQueue.async {
            if self.session.isRunning { self.session.stopRunning() }
            if let done { DispatchQueue.main.async(execute: done) }
        }
        dataQueue.async { self.tracker.stop() }
    }

    func startTracking(centre: (x: Double, y: Double), radius: Double) {
        dataQueue.async { self.pendingStart = (centre, radius) }
    }

    func stopTracking() {
        dataQueue.async {
            self.pendingStart = nil
            self.tracker.stop()
        }
    }

    private var pendingStart: (centre: (x: Double, y: Double), radius: Double)?   // dataQueue

    private func configureAndRun() -> Setup {
        if configured {
            if !session.isRunning { session.startRunning() }
            return .ready(info)
        }
        guard #available(iOS 16.0, *),
              let device = AVCaptureDevice.default(.builtInLiDARDepthCamera, for: .video, position: .back) else {
            return .unsupported
        }
        let full = kCVPixelFormatType_420YpCbCr8BiPlanarFullRange
        let candidates = device.formats.filter { f in
            let d = CMVideoFormatDescriptionGetDimensions(f.formatDescription)
            return CMFormatDescriptionGetMediaSubType(f.formatDescription) == full && d.width == 1920 && d.height == 1440
                && !f.supportedDepthDataFormats.isEmpty
        }
        guard let format = candidates.first(where: { !$0.isVideoBinned }) ?? candidates.first else {
            return .failed("no 1920x1440 camera format with depth")
        }
        let depthFormats = format.supportedDepthDataFormats.filter { d in
            let t = CMFormatDescriptionGetMediaSubType(d.formatDescription)
            return t == kCVPixelFormatType_DepthFloat32 || t == kCVPixelFormatType_DepthFloat16
        }
        guard let depthFormat = depthFormats.max(by: {
            CMVideoFormatDescriptionGetDimensions($0.formatDescription).width
                < CMVideoFormatDescriptionGetDimensions($1.formatDescription).width
        }) else {
            return .failed("no Float16/32 depth format")
        }

        session.beginConfiguration()
        session.sessionPreset = .inputPriority
        do {
            let input = try AVCaptureDeviceInput(device: device)
            guard session.canAddInput(input) else { throw DepthBundleError("cannot add the camera input") }
            session.addInput(input)
            for output in [photoOutput, videoOutput, depthOutput] as [AVCaptureOutput] {
                guard session.canAddOutput(output) else { throw DepthBundleError("cannot add \(type(of: output))") }
                session.addOutput(output)
            }
            try device.lockForConfiguration()
            device.activeFormat = format
            device.activeDepthDataFormat = depthFormat
            device.unlockForConfiguration()
        } catch {
            session.commitConfiguration()
            return .failed(error.localizedDescription)
        }
        videoOutput.videoSettings = [kCVPixelBufferPixelFormatTypeKey as String: full]
        videoOutput.alwaysDiscardsLateVideoFrames = true
        depthOutput.isFilteringEnabled = false
        depthOutput.alwaysDiscardsLateDepthData = true
        if let connection = videoOutput.connection(with: .video), connection.isCameraIntrinsicMatrixDeliverySupported {
            connection.isCameraIntrinsicMatrixDeliveryEnabled = true
        }
        photoOutput.isDepthDataDeliveryEnabled = photoOutput.isDepthDataDeliverySupported
        photoOutput.maxPhotoQualityPrioritization = .balanced
        // The smallest photo at least as wide as the stream: the jpg is 720x720 anyway.
        let photoDims = format.supportedMaxPhotoDimensions
            .filter { $0.width >= 1920 }
            .min { Int($0.width) * Int($0.height) < Int($1.width) * Int($1.height) }
        if let photoDims { photoOutput.maxPhotoDimensions = photoDims }
        let formats = photoOutput.availablePhotoPixelFormatTypes
        if formats.contains(full) {
            photoFormat = full
        } else if formats.contains(kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange) {
            photoFormat = kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange
        } else {
            session.commitConfiguration()
            return .failed("no 420 photo format")
        }
        session.commitConfiguration()
        guard photoOutput.isDepthDataDeliveryEnabled else { return .failed("photos without depth on this camera") }

        let sync = AVCaptureDataOutputSynchronizer(dataOutputs: [videoOutput, depthOutput])
        sync.setDelegate(self, queue: dataQueue)
        synchronizer = sync
        let vd = CMVideoFormatDescriptionGetDimensions(format.formatDescription)
        let dd = CMVideoFormatDescriptionGetDimensions(depthFormat.formatDescription)
        let pd = photoOutput.maxPhotoDimensions
        info = [
            "video_format": "\(vd.width)x\(vd.height) 420f",
            "video_binned": format.isVideoBinned,
            "stream_depth_format": "\(dd.width)x\(dd.height) "
                + AVFDepthCamera.fourCC(CMFormatDescriptionGetMediaSubType(depthFormat.formatDescription)),
            "stream_depth_filtered": false,
            "photo_max_dimensions": [Int(pd.width), Int(pd.height)],
            "photo_pixel_format": AVFDepthCamera.fourCC(photoFormat),
            "photo_quality_prioritization": "balanced",
        ]
        configured = true
        session.startRunning()
        return .ready(info)
    }

    // MARK: Photos

    func takePhoto() {
        sessionQueue.async {
            guard self.configured else { return }
            let settings = AVCapturePhotoSettings(format: [kCVPixelBufferPixelFormatTypeKey as String: self.photoFormat])
            settings.isDepthDataDeliveryEnabled = self.photoOutput.isDepthDataDeliveryEnabled
            settings.isDepthDataFiltered = false
            if #available(iOS 16.0, *) { settings.maxPhotoDimensions = self.photoOutput.maxPhotoDimensions }
            settings.photoQualityPrioritization = .balanced
            self.photoOutput.capturePhoto(with: settings, delegate: self)
        }
    }

    func photoOutput(_ output: AVCapturePhotoOutput, didFinishProcessingPhoto photo: AVCapturePhoto, error: Error?) {
        let shot = AVFDepthCamera.convert(photo, error: error)
        DispatchQueue.main.async { [weak self] in self?.onPhoto?(shot) }
    }

    private static func convert(_ photo: AVCapturePhoto, error: Error?) -> AVFPhotoShot {
        var shot = AVFPhotoShot()
        if let error {
            shot.problem = "photo failed: \(error.localizedDescription)"
            return shot
        }
        guard let pb = photo.pixelBuffer else {
            shot.problem = "the photo has no image buffer"
            return shot
        }
        shot.planes = capturedPlanes(pb)
        guard let raw = photo.depthData else { return shot }   // the burst reports the missing depth
        let depth = raw.depthDataType == kCVPixelFormatType_DepthFloat32
            ? raw : raw.converting(toDepthDataType: kCVPixelFormatType_DepthFloat32)
        guard let packed = packPixelBuffer(depth.depthDataMap, plane: nil, bytesPerPixel: 4) else {
            shot.problem = "could not read the photo depth"
            return shot
        }
        guard let calibration = raw.cameraCalibrationData else {
            shot.problem = "the photo depth has no calibration"
            return shot
        }
        let ref = calibration.intrinsicMatrixReferenceDimensions
        let size = (cols: CVPixelBufferGetWidth(pb), rows: CVPixelBufferGetHeight(pb))
        let reference = DepthBundleWriter.matrixRows(calibration.intrinsicMatrix)
        do {
            let k = try DepthBundleWriter.scaleIntrinsics(reference, reference: (cols: Int(ref.width), rows: Int(ref.height)),
                                                          to: size)
            shot.depth = DepthBundleFrame(depth: packed.data, confidence: nil, rows: packed.rows, cols: packed.cols,
                                          timestamp: photo.timestamp.seconds, intrinsics: k,
                                          cameraToWorld: DepthBundleFrame.noPose, trackingState: nil)
        } catch {
            shot.problem = error.localizedDescription
            return shot
        }
        let centre = calibration.lensDistortionCenter
        shot.info = [
            "depth_data_accuracy": raw.depthDataAccuracy == .absolute ? "absolute" : "relative",
            "depth_data_quality": raw.depthDataQuality == .high ? "high" : "low",
            "depth_filtered": raw.isDepthDataFiltered,
            "depth_original_type": fourCC(raw.depthDataType),
            "intrinsic_reference_size": [Int(ref.width), Int(ref.height)],
            "intrinsic_matrix_reference": reference,
            "lens_distortion_center": [Double(centre.x), Double(centre.y)],
            "pixel_size_mm": Double(calibration.pixelSize),
        ]
        return shot
    }

    // MARK: Stream

    func dataOutputSynchronizer(_ synchronizer: AVCaptureDataOutputSynchronizer,
                                didOutput collection: AVCaptureSynchronizedDataCollection) {
        guard let video = collection.synchronizedData(for: videoOutput) as? AVCaptureSynchronizedSampleBufferData,
              !video.sampleBufferWasDropped,
              let image = CMSampleBufferGetImageBuffer(video.sampleBuffer) else { return }
        var depth: DepthBundleFrame?
        var depthView: CVPixelBuffer?
        if let synced = collection.synchronizedData(for: depthOutput) as? AVCaptureSynchronizedDepthData,
           !synced.depthDataWasDropped {
            (depth, depthView) = AVFDepthCamera.streamDepth(synced.depthData, timestamp: synced.timestamp.seconds,
                                                            image: image, sample: video.sampleBuffer)
        }
        // The tracker sees every frame, even ones the main queue is too busy for.
        if let start = pendingStart {
            pendingStart = nil
            tracker.start(centre: start.centre, radius: start.radius,
                          imageRows: CVPixelBufferGetHeight(image), imageCols: CVPixelBufferGetWidth(image))
        }
        let tracked = tracker.isTracking
        let circle = tracked ? tracker.track(image) : nil
        guard !frameInFlight else { return }
        frameInFlight = true
        let frame = AVFStreamFrame(image: image, imageTimestamp: video.timestamp.seconds, depth: depth,
                                   depthView: depthView, circle: circle, tracked: tracked)
        DispatchQueue.main.async { [weak self] in
            self?.onFrame?(frame)
            self?.dataQueue.async { self?.frameInFlight = false }
        }
    }

    private static func streamDepth(_ data: AVDepthData, timestamp: Double, image: CVPixelBuffer,
                                    sample: CMSampleBuffer) -> (DepthBundleFrame?, CVPixelBuffer?) {
        let depth = data.depthDataType == kCVPixelFormatType_DepthFloat32
            ? data : data.converting(toDepthDataType: kCVPixelFormatType_DepthFloat32)
        guard let packed = packPixelBuffer(depth.depthDataMap, plane: nil, bytesPerPixel: 4) else { return (nil, nil) }
        let view = metalDepthBuffer(packed)
        let size = (cols: CVPixelBufferGetWidth(image), rows: CVPixelBufferGetHeight(image))
        var k: [[Double]]?
        if let calibration = data.cameraCalibrationData {
            let ref = calibration.intrinsicMatrixReferenceDimensions
            k = try? DepthBundleWriter.scaleIntrinsics(DepthBundleWriter.matrixRows(calibration.intrinsicMatrix),
                                                       reference: (cols: Int(ref.width), rows: Int(ref.height)), to: size)
        } else if let attached = CMGetAttachment(sample, key: kCMSampleBufferAttachmentKey_CameraIntrinsicMatrix,
                                                 attachmentModeOut: nil) as? Data,
                  attached.count >= MemoryLayout<matrix_float3x3>.size {
            // Intrinsics of the video buffer as delivered.
            k = DepthBundleWriter.matrixRows(attached.withUnsafeBytes { $0.loadUnaligned(as: matrix_float3x3.self) })
        }
        guard let k else { return (nil, view) }
        let frame = DepthBundleFrame(depth: packed.data, confidence: nil, rows: packed.rows, cols: packed.cols,
                                     timestamp: timestamp, intrinsics: k, cameraToWorld: DepthBundleFrame.noPose,
                                     trackingState: nil)
        return (frame, view)
    }

    /// IOSurface-backed Float32 copy of the depth, which Metal can read as a texture.
    private static func metalDepthBuffer(_ packed: (data: Data, rows: Int, cols: Int)) -> CVPixelBuffer? {
        var pb: CVPixelBuffer?
        let attrs: [String: Any] = [kCVPixelBufferMetalCompatibilityKey as String: true,
                                    kCVPixelBufferIOSurfacePropertiesKey as String: [String: Any]()]
        guard CVPixelBufferCreate(kCFAllocatorDefault, packed.cols, packed.rows, kCVPixelFormatType_DepthFloat32,
                                  attrs as CFDictionary, &pb) == kCVReturnSuccess, let pb else { return nil }
        CVPixelBufferLockBaseAddress(pb, [])
        defer { CVPixelBufferUnlockBaseAddress(pb, []) }
        guard let base = CVPixelBufferGetBaseAddress(pb) else { return nil }
        let rowBytes = CVPixelBufferGetBytesPerRow(pb), n = packed.cols * 4
        packed.data.withUnsafeBytes { (raw: UnsafeRawBufferPointer) in
            guard let src = raw.baseAddress else { return }
            for y in 0..<packed.rows { memcpy(base + y * rowBytes, src + y * n, n) }
        }
        return pb
    }
}
