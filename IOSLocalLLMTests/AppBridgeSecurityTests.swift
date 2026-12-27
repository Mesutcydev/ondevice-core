import XCTest
import UIKit
@testable import IOSLocalLLM

final class AppBridgeSecurityTests: XCTestCase {

    func test_isSafeShareFilename_rejectsTraversal() {
        XCTAssertFalse(AppBridge.isSafeShareFilename("../secrets.txt"))
        XCTAssertFalse(AppBridge.isSafeShareFilename(".."))
        XCTAssertFalse(AppBridge.isSafeShareFilename("foo/bar.jpg"))
        XCTAssertFalse(AppBridge.isSafeShareFilename("..\\windows"))
        XCTAssertFalse(AppBridge.isSafeShareFilename(".hidden"))
    }

    func test_isSafeShareFilename_rejectsNullBytes() {
        XCTAssertFalse(AppBridge.isSafeShareFilename("photo\0.jpg"))
        XCTAssertFalse(AppBridge.isSafeShareFilename("\0"))
        XCTAssertFalse(AppBridge.isSafeShareFilename("share.txt\0"))
    }

    func test_isSafeShareFilename_acceptsSingleComponent() {
        XCTAssertTrue(AppBridge.isSafeShareFilename("photo.jpg"))
        XCTAssertTrue(AppBridge.isSafeShareFilename("share-2026-07-09.txt"))
    }

    func test_isResolvedPathInside_rejectsSymlinkEscape() throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent("AppBridgeSymlinkTest-\(UUID().uuidString)")
        let stagingDir = root.appendingPathComponent("SharedImages", isDirectory: true)
        let outsideFile = root.appendingPathComponent("secret.txt")
        let insideFile = stagingDir.appendingPathComponent("safe.jpg")
        let escapeLink = stagingDir.appendingPathComponent("escape.jpg")

        try fm.createDirectory(at: stagingDir, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: root) }

        try Data("secret".utf8).write(to: outsideFile)
        try Data("safe".utf8).write(to: insideFile)
        try fm.createSymbolicLink(at: escapeLink, withDestinationURL: outsideFile)

        XCTAssertTrue(AppBridge.isResolvedPathInside(directory: stagingDir, candidate: insideFile))
        XCTAssertFalse(AppBridge.isResolvedPathInside(directory: stagingDir, candidate: escapeLink))
    }

    func test_loadBoundedImage_rejectsOversizedAndInvalidFiles() throws {
        let fm = FileManager.default
        let dir = fm.temporaryDirectory.appendingPathComponent("AppBridgeImageTest-\(UUID().uuidString)")
        try fm.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: dir) }

        let emptyURL = dir.appendingPathComponent("empty.jpg")
        try Data().write(to: emptyURL)
        XCTAssertNil(AppBridge.loadBoundedImage(from: emptyURL))

        let corruptURL = dir.appendingPathComponent("corrupt.jpg")
        try Data("not an image".utf8).write(to: corruptURL)
        XCTAssertNil(AppBridge.loadBoundedImage(from: corruptURL))

        let oversizedURL = dir.appendingPathComponent("oversized.bin")
        try Data(repeating: 0xAA, count: 1024).write(to: oversizedURL)
        XCTAssertNil(AppBridge.loadBoundedImage(from: oversizedURL, maxBytes: 512))
    }

    func test_loadBoundedImage_downsamplesLargeImage() throws {
        let fm = FileManager.default
        let dir = fm.temporaryDirectory.appendingPathComponent("AppBridgeImageDownsample-\(UUID().uuidString)")
        try fm.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: dir) }

        let size = CGSize(width: 600, height: 300)
        let renderer = UIGraphicsImageRenderer(size: size)
        let data = renderer.jpegData(withCompressionQuality: 0.9) { ctx in
            UIColor.systemBlue.setFill()
            ctx.fill(CGRect(origin: .zero, size: size))
        }
        let imageURL = dir.appendingPathComponent("large.jpg")
        try data.write(to: imageURL)

        let loaded = AppBridge.loadBoundedImage(from: imageURL, maxPixelSize: 128)
        XCTAssertNotNil(loaded)
        if let cgImage = loaded?.cgImage {
            XCTAssertLessThanOrEqual(max(cgImage.width, cgImage.height), 128)
        }
    }

    @MainActor
    func test_handleIncomingURL_isCaseInsensitiveForSchemes() {
        let bridge = AppBridge.shared
        let savedDownloads = bridge.requestedDownloads
        let savedVoice = bridge.pendingVoiceStart
        let savedPairing = bridge.pendingMCPPairing
        defer {
            bridge.requestedDownloads = savedDownloads
            bridge.pendingVoiceStart = savedVoice
            bridge.pendingMCPPairing = savedPairing
        }

        bridge.requestedDownloads = false
        bridge.handleIncomingURL(URL(string: "HTTPS://mesut.uk/apps/token/downloads")!)
        XCTAssertTrue(bridge.requestedDownloads)

        bridge.requestedDownloads = false
        bridge.handleIncomingURL(URL(string: "TOKENAI://DOWNLOADS")!)
        XCTAssertTrue(bridge.requestedDownloads)

        bridge.pendingVoiceStart = false
        bridge.handleIncomingURL(URL(string: "HtTpS://mesut.uk/apps/token/voice")!)
        XCTAssertTrue(bridge.pendingVoiceStart)
    }
}
