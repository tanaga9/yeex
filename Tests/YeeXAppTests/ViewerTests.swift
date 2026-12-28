import AppKit
import ImageIO
import Testing
import UniformTypeIdentifiers
@testable import YeeX

private let requiresDesktop = ConditionTrait.enabled(if: CGSessionCopyCurrentDictionary() != nil,
                                                     "Requires a macOS desktop session")

@MainActor
@Suite(.serialized)
struct ViewerTests {
    @Test(requiresDesktop) func newViewerStartsWithOnlyVerticalCoverFlow() throws {
        _ = NSApplication.shared
        let viewer = Viewer()
        defer { viewer.close() }
        viewer.showWindow(nil)
        let content = try #require(viewer.window?.contentView)
        let canvas = try #require(viewer.window?.initialFirstResponder as? Canvas)
        let horizontal = NSMenuItem(title: "", action: #selector(Viewer.toggleHorizontalCoverFlow), keyEquivalent: "")
        let vertical = NSMenuItem(title: "", action: #selector(Viewer.toggleVerticalCoverFlow), keyEquivalent: "")
        content.layoutSubtreeIfNeeded()
        #expect(viewer.validateMenuItem(horizontal))
        #expect(horizontal.state == .off)
        #expect(viewer.validateMenuItem(vertical))
        #expect(vertical.state == .on)
        let initialHeight = canvas.bounds.height

        viewer.toggleHorizontalCoverFlow()
        content.layoutSubtreeIfNeeded()
        #expect(viewer.validateMenuItem(horizontal))
        #expect(horizontal.state == .on)
        #expect(canvas.bounds.height < initialHeight)

        viewer.toggleHorizontalCoverFlow()
        content.layoutSubtreeIfNeeded()
        #expect(canvas.bounds.height == initialHeight)
    }

    @Test(requiresDesktop) func copyButtonUsesTheDestinationChangedInAnotherWindow() async throws {
        _ = NSApplication.shared
        let files = FileManager.default
        let temporary = files.temporaryDirectory.resolvingSymlinksInPath()
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        try files.createDirectory(at: temporary, withIntermediateDirectories: false)
        defer { try? files.removeItem(at: temporary) }
        let folders = ["Source", "Old destination", "New destination"].map {
            temporary.appendingPathComponent($0, isDirectory: true)
        }
        for folder in folders { try files.createDirectory(at: folder, withIntermediateDirectories: false) }
        let source = folders[0].appendingPathComponent("image.png")
        try writePNG(redImage(), to: source)

        let suite = "YeeXAppTests.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let first = Viewer(destinationDefaults: defaults)
        let second = Viewer(destinationDefaults: defaults)
        defer {
            first.close()
            second.close()
        }

        first.setDestination(folders[1].path, slot: 1, mode: .copy)
        second.toggleCopy()
        let content = try #require(second.window?.contentView)
        let initial = try #require(copyButton(in: content, to: folders[1]))
        #expect(initial.title == folders[1].lastPathComponent)

        first.setDestination(folders[2].path, slot: 1, mode: .copy)
        let updated = try #require(copyButton(in: content, to: folders[2]))
        #expect(updated.title == folders[2].lastPathComponent)
        #expect(copyButton(in: content, to: folders[1]) == nil)

        second.open(source)
        try await waitUntil { second.displayedRecord?.url.path == source.path }
        updated.performClick(nil)
        try await waitUntil { !second.transferInProgress }
        let output = folders[2].appendingPathComponent(source.lastPathComponent)
        #expect(try Data(contentsOf: output) == Data(contentsOf: source))
        #expect(!files.fileExists(atPath: folders[1].appendingPathComponent(source.lastPathComponent).path))
    }

    @Test(requiresDesktop) func holdingMoveShortcutDoesNotMoveTheNextImage() async throws {
        _ = NSApplication.shared
        let files = FileManager.default
        let folder = files.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        let destination = folder.appendingPathComponent("Moved", isDirectory: true)
        try files.createDirectory(at: destination, withIntermediateDirectories: true)
        defer { try? files.removeItem(at: folder) }
        let first = folder.appendingPathComponent("first.png")
        let second = folder.appendingPathComponent("second.png")
        try writePNG(redImage(), to: first)
        try writePNG(redImage(), to: second)

        let suite = "YeeXAppTests.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let viewer = Viewer(destinationDefaults: defaults)
        defer { viewer.close() }
        viewer.setDestination(destination.path, slot: 1, mode: .move)
        viewer.open(first)
        try await waitUntil { viewer.displayedRecord?.name == first.lastPathComponent }

        #expect(viewer.handleTransferKey(try moveKey(repeating: false)))
        try await waitUntil { !viewer.transferInProgress && viewer.displayedRecord?.name == second.lastPathComponent }
        #expect(files.fileExists(atPath: destination.appendingPathComponent(first.lastPathComponent).path))

        #expect(viewer.handleTransferKey(try moveKey(repeating: true)))
        try await waitUntil { !viewer.transferInProgress }
        #expect(files.fileExists(atPath: second.path))

        #expect(viewer.handleTransferKey(try moveKey(repeating: false)))
        try await waitUntil { !viewer.transferInProgress }
        #expect(!files.fileExists(atPath: second.path))
        #expect(files.fileExists(atPath: destination.appendingPathComponent(second.lastPathComponent).path))
    }

    private func moveKey(repeating: Bool) throws -> NSEvent {
        try #require(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: .shift,
                                      timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: 0,
                                      context: nil, characters: "!", charactersIgnoringModifiers: "1",
                                      isARepeat: repeating, keyCode: 18))
    }

    enum BrowseStep { case up, down, left, right, thumbnail, open, upDuringMove }

    @Test(requiresDesktop, arguments: [
        ("a", BrowseStep.up, "c", false, ["e", "b"]),
        ("e", .down, "c", false, ["a", "d"]),
        ("d", .left, "c", false, ["b", "a"]),
        ("b", .right, "c", false, ["d", "e"]),
        ("b", .upDuringMove, "c", false, ["e", "b"]),
        ("a", .thumbnail, "c", false, ["d", "e"]),
        ("d", .right, "e", false, ["d", "c"]),
        ("d", .right, "e", true, ["a", "b"]),
        ("c", .open, "c", false, ["a", "d"])
    ])
    func moveContinuesBrowsing(start: String, step: BrowseStep, selected: String,
                               loop: Bool, expected: [String]) async throws {
        _ = NSApplication.shared
        let files = FileManager.default
        let folder = files.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        let destination = folder.appendingPathComponent("Moved", isDirectory: true)
        try files.createDirectory(at: destination, withIntermediateDirectories: true)
        defer { try? files.removeItem(at: folder) }
        // From c, all four directions have different neighbors. Up goes from newer to older.
        for (index, name) in ["d", "a", "c", "e", "b"].enumerated() {
            let file = folder.appendingPathComponent("\(name).png")
            try writePNG(redImage(), to: file)
            let date = Date(timeIntervalSince1970: TimeInterval(1000 - index))
            try files.setAttributes([.modificationDate: date], ofItemAtPath: file.path)
        }
        let suite = "YeeXAppTests.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let viewer = Viewer(destinationDefaults: defaults)
        defer { viewer.close() }
        viewer.setDestination(destination.path, slot: 1, mode: .move)
        viewer.cycleHorizontal() // Filename
        if loop { viewer.toggleLoop() }
        viewer.open(folder.appendingPathComponent("\(start).png"))
        try await waitUntil { viewer.displayedRecord?.name == "\(start).png" }
        let canvas = try #require(viewer.window?.initialFirstResponder as? Canvas)
        let original = try #require(canvas.image)
        viewer.reload()
        try await waitUntil { canvas.image.map { $0 !== original } == true }

        switch step {
        case .up, .down: viewer.navigate(vertical: true, forward: step == .up)
        case .left, .right, .upDuringMove: viewer.navigate(vertical: false, forward: step == .left)
        case .thumbnail:
            viewer.toggleVerticalCoverFlow()
            viewer.toggleHorizontalCoverFlow()
            let content = try #require(viewer.window?.contentView)
            content.layoutSubtreeIfNeeded()
            let button = try #require(thumbnailButton(in: content, named: "\(selected).png"))
            button.performClick(nil)
        case .open: break
        }
        try await waitUntil { viewer.displayedRecord?.name == "\(selected).png" }
        for (index, name) in expected.enumerated() {
            let record = try #require(viewer.displayedRecord)
            let target = destination.appendingPathComponent(record.name)
            if step == .upDuringMove && index == 0 {
                viewer.activeTransfer = (.move, record.id)
                try files.moveItem(at: record.url, to: target)
                // Complete the move before the new selection can finish decoding.
                viewer.navigate(vertical: true, forward: true)
                viewer.didMove(record)
                viewer.finishTransfer()
            } else {
                #expect(viewer.handleTransferKey(try moveKey(repeating: false)))
            }
            try await waitUntil { !viewer.transferInProgress && viewer.displayedRecord != nil }
            #expect(files.fileExists(atPath: target.path))
            try #require(viewer.displayedRecord?.name == "\(name).png")
        }
    }

    @Test(requiresDesktop) func quitIsBlockedDuringTransfersEvenAfterWindowClose() {
        let app = NSApplication.shared
        let previous = app.delegate
        let delegate = Application()
        app.delegate = delegate
        defer { app.delegate = previous }
        let copy = delegate.newViewer()
        let move = delegate.newViewer()
        copy.activeTransfer = (.copy, "a.png")
        move.activeTransfer = (.move, "b.png")
        copy.close()
        move.close()
        copy.finishTransfer()

        // Dismiss the warning without asking AppKit to actually quit the test process.
        RunLoop.main.perform(inModes: [.modalPanel]) {
            MainActor.assumeIsolated { NSApp.abortModal() }
        }
        #expect(delegate.applicationShouldTerminate(app) == .terminateCancel)
        move.finishTransfer()
        #expect(delegate.applicationShouldTerminate(app) == .terminateNow)
    }

    @Test(requiresDesktop) func moveFailureRemainsVisibleThroughRescan() async throws {
        _ = NSApplication.shared
        let files = FileManager.default
        let folder = files.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try files.createDirectory(at: folder, withIntermediateDirectories: false)
        defer { try? files.removeItem(at: folder) }
        let source = folder.appendingPathComponent("image.png")
        try writePNG(redImage(), to: source)
        let suite = "YeeXAppTests.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let viewer = Viewer(destinationDefaults: defaults)
        defer { viewer.close() }
        viewer.setDestination(folder.appendingPathComponent("missing").path, slot: 1, mode: .move)
        let content = try #require(viewer.window?.contentView)
        let notifications = try #require(content.subviews.compactMap { $0 as? WindowNotifications }.first)
        let canvas = try #require(viewer.window?.initialFirstResponder as? Canvas)
        viewer.open(source)
        try await waitUntil { viewer.displayedRecord?.name == source.lastPathComponent }
        #expect(viewer.handleTransferKey(try moveKey(repeating: false)))
        try await waitUntil { !viewer.transferInProgress && canvas.image != nil }
        #expect(files.fileExists(atPath: source.path))
        let original = try #require(canvas.image)
        viewer.reload()
        try await waitUntil { canvas.image.map { $0 !== original } == true }
        let banner = try #require(notifications.arrangedSubviews.first)
        func labels(in view: NSView) -> [String] {
            if let label = view as? NSTextField { return [label.stringValue] }
            return view.subviews.flatMap { labels(in: $0) }
        }
        let text = labels(in: banner)
        #expect(text.contains("Move failed"))
        #expect(text.contains { !$0.isEmpty && $0 != "Move failed" })
    }

    private func thumbnailButton(in view: NSView, named name: String) -> NSButton? {
        if let strip = view as? CoverFlowStrip, strip.orientation == .horizontal {
            return strip.subviews.compactMap { $0 as? NSButton }.first { $0.toolTip == name }
        }
        for child in view.subviews {
            if let button = thumbnailButton(in: child, named: name) { return button }
        }
        return nil
    }

    @Test(requiresDesktop) func failedReloadKeepsTheDisplayedImageUntilRecoveryOrDeletion() async throws {
        _ = NSApplication.shared
        let files = FileManager.default
        let folder = files.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try files.createDirectory(at: folder, withIntermediateDirectories: false)
        defer { try? files.removeItem(at: folder) }
        let source = folder.appendingPathComponent("a.png")
        let other = folder.appendingPathComponent("b.png")
        try writePNG(redImage(), to: source)
        try writePNG(redImage(), to: other)

        let viewer = Viewer()
        defer { viewer.close() }
        let canvas = try #require(viewer.window?.initialFirstResponder as? Canvas)
        let content = try #require(viewer.window?.contentView)
        let notices = try #require(content.subviews.compactMap { $0 as? WindowNotifications }.first)
        viewer.open(source)
        try await waitUntil { viewer.displayedRecord?.name == "a.png" }
        let original = try #require(canvas.image)
        let displayed = try #require(viewer.displayedRecord)

        try Data().write(to: source)
        viewer.reload()
        try await waitUntil { !notices.arrangedSubviews.isEmpty }
        #expect(canvas.image === original)
        #expect(viewer.displayedRecord == displayed)

        try writePNG(redImage(in: CGRect(x: 0, y: 0, width: 4, height: 4)), to: source)
        viewer.reload()
        try await waitUntil { canvas.image.map { $0 !== original } == true }
        #expect(viewer.displayedRecord?.name == "a.png")

        try files.removeItem(at: source)
        viewer.reload()
        try await waitUntil { viewer.displayedRecord?.name == "b.png" }
    }

    @Test(requiresDesktop) func manualReloadKeepsZoomAndPanForTheDisplayedImage() async throws {
        _ = NSApplication.shared
        let files = FileManager.default
        let folder = files.temporaryDirectory.resolvingSymlinksInPath()
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        try files.createDirectory(at: folder, withIntermediateDirectories: false)
        defer { try? files.removeItem(at: folder) }
        let source = folder.appendingPathComponent("image.png")
        try writePNG(redImage(in: CGRect(x: 6, y: 6, width: 4, height: 4)), to: source)
        // Opening and rescanning can return different spellings of the same path (/var and /private/var).
        let sourcePath = source.resolvingSymlinksInPath().path

        let viewer = Viewer()
        defer { viewer.close() }
        let canvas = try #require(viewer.window?.initialFirstResponder as? Canvas)
        viewer.open(source)
        try await waitUntil {
            canvas.image != nil && viewer.displayedRecord?.url.resolvingSymlinksInPath().path == sourcePath
        }
        let original = try #require(canvas.image)
        viewer.window?.contentView?.layoutSubtreeIfNeeded()

        let fitted = try snapshot(of: canvas)
        canvas.scale(by: 2)
        let centered = try snapshot(of: canvas)
        try #require(centered != fitted)
        canvas.fit()
        canvas.scale(by: 2, around: CGPoint(x: canvas.bounds.width * 0.65, y: canvas.bounds.height * 0.65))
        let beforeReload = try snapshot(of: canvas)
        try #require(beforeReload != centered)

        viewer.reload()
        // Hold the original so a fresh decode can be distinguished by identity.
        try await waitUntil { canvas.image.map { $0 !== original } == true }
        #expect(viewer.displayedRecord?.url.resolvingSymlinksInPath().path == sourcePath)
        #expect(try snapshot(of: canvas) == beforeReload)
    }

    @Test(requiresDesktop) func actualSizeDrawsSmallImageAtOneBackingPixelPerImagePixel() throws {
        _ = NSApplication.shared
        // An odd backing width puts the centered image between pixels before alignment.
        let rect = NSRect(x: 0, y: 0, width: 640.5, height: 640.5)
        let window = RetinaTestWindow(contentRect: rect, styleMask: .borderless, backing: .buffered, defer: false)
        let canvas = Canvas()
        window.contentView = canvas
        canvas.frame = rect
        canvas.show(try redImage(), reset: true)
        canvas.actualSize()

        let bitmap = try render(canvas, scale: 2)
        let pixels = try #require(bitmap.data).assumingMemoryBound(to: UInt8.self)
        var redPixelCount = 0
        for y in 0..<bitmap.height {
            for x in 0..<bitmap.width {
                let index = y * bitmap.bytesPerRow + x * 4
                if pixels[index] > 240 && pixels[index + 1] < 10 && pixels[index + 2] < 10 {
                    redPixelCount += 1
                }
            }
        }
        #expect(redPixelCount == 16 * 16)
    }

    @Test func zoomOutStopsAtFitAndActualSizeCanStillBeSmaller() throws {
        let canvas = Canvas()
        canvas.setFrameSize(NSSize(width: 128, height: 128))
        canvas.show(try redImage(in: CGRect(x: 6, y: 6, width: 4, height: 4)), reset: true)
        let fitted = try snapshot(of: canvas)

        canvas.scale(by: 2)
        canvas.scale(by: 0.4)
        #expect(try snapshot(of: canvas) == fitted)
        canvas.scale(by: 0.8)
        #expect(try snapshot(of: canvas) == fitted)

        canvas.actualSize()
        let actual = try snapshot(of: canvas)
        #expect(actual != fitted)
        canvas.scale(by: 0.8)
        #expect(try snapshot(of: canvas) == actual)

        canvas.scale(by: 1.25)
        let aboveActual = try snapshot(of: canvas)
        #expect(aboveActual != actual)
        #expect(aboveActual != fitted)
        canvas.scale(by: 0.5)
        #expect(try snapshot(of: canvas) == actual)
    }

    @Test func smartZoomUsesThePointerAndTogglesBackToFit() throws {
        let canvas = Canvas()
        canvas.setFrameSize(NSSize(width: 128, height: 128))
        canvas.show(try redImage(in: CGRect(x: 6, y: 6, width: 4, height: 4)), reset: true)
        let fitted = try snapshot(of: canvas)
        canvas.scale(by: 1.5)
        let centered = try snapshot(of: canvas)
        canvas.fit()

        let point = CGPoint(x: 88, y: 88)
        canvas.toggleSmartZoom(around: point)
        let zoomed = try snapshot(of: canvas)
        #expect(zoomed != fitted)
        #expect(zoomed != centered)
        canvas.toggleSmartZoom(around: point)
        #expect(try snapshot(of: canvas) == fitted)
        canvas.toggleSmartZoom(around: point)
        #expect(try snapshot(of: canvas) == zoomed)
    }

    @Test func smartZoomCanReachActualSizeAndRestoreManualZoom() throws {
        let canvas = Canvas()
        canvas.setFrameSize(NSSize(width: 8, height: 8))
        canvas.show(try redImage(in: CGRect(x: 6, y: 6, width: 4, height: 4)), reset: true)
        canvas.actualSize()
        let actual = try snapshot(of: canvas)

        canvas.fit()
        canvas.scale(by: 1.25)
        let previous = try snapshot(of: canvas)
        #expect(previous != actual)
        let center = CGPoint(x: 4, y: 4)
        canvas.toggleSmartZoom(around: center)
        #expect(try snapshot(of: canvas) == actual)
        canvas.toggleSmartZoom(around: center)
        #expect(try snapshot(of: canvas) == previous)
    }

    @Test func smartZoomCanZoomOutAndRestoreThePannedView() throws {
        let canvas = Canvas()
        canvas.setFrameSize(NSSize(width: 128, height: 128))
        canvas.show(try redImage(in: CGRect(x: 6, y: 6, width: 4, height: 4)), reset: true)
        let fitted = try snapshot(of: canvas)
        let point = CGPoint(x: 80, y: 80)
        canvas.scale(by: 2, around: point)
        let panned = try snapshot(of: canvas)

        canvas.toggleSmartZoom(around: point)
        #expect(try snapshot(of: canvas) == fitted)
        canvas.toggleSmartZoom(around: point)
        #expect(try snapshot(of: canvas) == panned)
    }

    @Test func smartZoomWorksOnTheFirstTapAfterResizingToFit() throws {
        let canvas = Canvas()
        canvas.setFrameSize(NSSize(width: 128, height: 128))
        canvas.show(try redImage(in: CGRect(x: 6, y: 6, width: 4, height: 4)), reset: true)
        canvas.toggleSmartZoom(around: CGPoint(x: 64, y: 64))

        canvas.setFrameSize(NSSize(width: 256, height: 256))
        let fitted = try snapshot(of: canvas)
        let center = CGPoint(x: 128, y: 128)
        canvas.toggleSmartZoom(around: center)
        #expect(try snapshot(of: canvas) != fitted)
        canvas.toggleSmartZoom(around: center)
        #expect(try snapshot(of: canvas) == fitted)
    }

    @Test func canvasResizePreservesManualZoomAndUpdatesFit() throws {
        let canvas = Canvas()
        let small = CGSize(width: 128, height: 128)
        let large = CGSize(width: 160, height: 160)
        let region = CGSize(width: 96, height: 96)
        canvas.setFrameSize(small)
        canvas.show(try redImage(in: CGRect(x: 6, y: 6, width: 4, height: 4)), reset: true)
        let smallFit = try snapshot(of: canvas, centerRegion: region)

        canvas.scale(by: 2, around: CGPoint(x: 88, y: 88))
        let zoomed = try snapshot(of: canvas, centerRegion: region)
        canvas.setFrameSize(large)
        #expect(try snapshot(of: canvas, centerRegion: region) == zoomed)

        canvas.fit()
        #expect(try snapshot(of: canvas, centerRegion: region) != smallFit)
        canvas.setFrameSize(small)
        #expect(try snapshot(of: canvas, centerRegion: region) == smallFit)
    }

    @Test func diagonalScrollPansBothAxes() throws {
        let canvas = Canvas()
        canvas.setFrameSize(NSSize(width: 128, height: 128))
        canvas.show(try redImage(in: CGRect(x: 6, y: 6, width: 4, height: 4)), reset: true)
        canvas.scale(by: 2)

        #expect(canvas.scrollImage(by: CGPoint(x: 12, y: 8), phase: .began, momentumPhase: [], pointerInside: true))
        let scrolled = try snapshot(of: canvas)

        canvas.fit()
        // At 2x, anchoring left and above center moves the image right and down.
        canvas.scale(by: 2, around: CGPoint(x: 52, y: 72))
        #expect(try snapshot(of: canvas) == scrolled)
    }

    @Test func panConsumesMomentumAtTheEdgeAndAcrossTheCanvasBoundary() throws {
        let canvas = Canvas()
        defer { canvas.stopScrollDecay() }
        canvas.setFrameSize(NSSize(width: 256, height: 128))
        canvas.show(try redImage(in: CGRect(x: 6, y: 6, width: 4, height: 4)), reset: true)
        canvas.scale(by: 1.5)

        #expect(canvas.scrollImage(by: CGPoint(x: 0, y: 80), phase: .began, momentumPhase: [], pointerInside: true))
        let edge = try snapshot(of: canvas)
        #expect(canvas.scrollImage(by: CGPoint(x: 40, y: 8), phase: .changed, momentumPhase: [], pointerInside: true))
        #expect(canvas.scrollImage(by: .zero, phase: .ended, momentumPhase: [], pointerInside: true))
        #expect(canvas.scrollImage(by: CGPoint(x: 40, y: 8), phase: [], momentumPhase: .began, pointerInside: false))
        #expect(try snapshot(of: canvas) == edge)
        #expect(canvas.scrollImage(by: .zero, phase: [], momentumPhase: .ended, pointerInside: false))
        #expect(!canvas.scrollImage(by: CGPoint(x: 40, y: 0), phase: .began, momentumPhase: [], pointerInside: false))

        // A separate horizontal gesture can still browse on the axis that fits.
        #expect(canvas.scrollImage(by: CGPoint(x: 40, y: 0), phase: .began, momentumPhase: [], pointerInside: true))
        #expect(try snapshot(of: canvas) != edge)
    }

    @Test(requiresDesktop) func resizingAndOpeningInfoKeepTheZoomedCenter() throws {
        _ = NSApplication.shared
        let viewer = Viewer()
        defer { viewer.close() }
        let window = try #require(viewer.window)
        let canvas = try #require(window.initialFirstResponder as? Canvas)
        window.setContentSize(NSSize(width: 800, height: 600))
        window.contentView?.layoutSubtreeIfNeeded()
        canvas.show(try redImage(in: CGRect(x: 6, y: 6, width: 4, height: 4)), reset: true)
        canvas.scale(by: 2, around: CGPoint(x: canvas.bounds.midX + 40, y: canvas.bounds.midY + 40))
        let region = CGSize(width: 192, height: 192)
        let zoomed = try snapshot(of: canvas, centerRegion: region)

        let beforeResize = canvas.bounds.size
        window.setContentSize(NSSize(width: 920, height: 720))
        window.contentView?.layoutSubtreeIfNeeded()
        try #require(canvas.bounds.size != beforeResize)
        #expect(try snapshot(of: canvas, centerRegion: region) == zoomed)

        let beforePanel = canvas.bounds.size
        viewer.toggleInfo()
        window.contentView?.layoutSubtreeIfNeeded()
        try #require(canvas.bounds.size != beforePanel)
        #expect(try snapshot(of: canvas, centerRegion: region) == zoomed)
    }

    private func copyButton(in view: NSView, to folder: URL) -> ActionButton? {
        if let button = view as? ActionButton, button.toolTip == folder.path { return button }
        for child in view.subviews {
            if let button = copyButton(in: child, to: folder) { return button }
        }
        return nil
    }

    private func waitUntil(_ condition: () -> Bool) async throws {
        let deadline = ContinuousClock.now + .seconds(5)
        while !condition(), ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(10))
        }
        try #require(condition())
    }

    private func writePNG(_ image: CGImage, to url: URL) throws {
        let writer = try #require(CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil))
        CGImageDestinationAddImage(writer, image, nil)
        try #require(CGImageDestinationFinalize(writer))
    }

    private func redImage(in rect: CGRect = CGRect(x: 0, y: 0, width: 16, height: 16)) throws -> CGImage {
        let bitmap = try bitmapContext(width: 16, height: 16)
        bitmap.clear(CGRect(x: 0, y: 0, width: 16, height: 16))
        bitmap.setFillColor(red: 1, green: 0, blue: 0, alpha: 1)
        bitmap.fill(rect)
        return try #require(bitmap.makeImage())
    }

    private func snapshot(of canvas: Canvas, centerRegion: CGSize? = nil) throws -> Data {
        let bitmap = try render(canvas, scale: 1, centerRegion: centerRegion)
        return Data(bytes: try #require(bitmap.data), count: bitmap.height * bitmap.bytesPerRow)
    }

    private func render(_ canvas: Canvas, scale: CGFloat, centerRegion: CGSize? = nil) throws -> CGContext {
        let size = centerRegion ?? canvas.bounds.size
        let width = Int((size.width * scale).rounded(.up))
        let height = Int((size.height * scale).rounded(.up))
        try #require(width > 0 && height > 0)
        let bitmap = try bitmapContext(width: width, height: height)
        bitmap.clear(CGRect(x: 0, y: 0, width: width, height: height))
        bitmap.scaleBy(x: scale, y: scale)
        if centerRegion != nil {
            bitmap.translateBy(x: size.width / 2 - canvas.bounds.midX, y: size.height / 2 - canvas.bounds.midY)
        }
        let previous = NSGraphicsContext.current
        defer { NSGraphicsContext.current = previous }
        NSGraphicsContext.current = NSGraphicsContext(cgContext: bitmap, flipped: false)
        canvas.draw(canvas.bounds)
        return bitmap
    }

    private func bitmapContext(width: Int, height: Int) throws -> CGContext {
        try #require(CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
                               space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
    }
}

private final class RetinaTestWindow: NSWindow {
    override var backingScaleFactor: CGFloat { 2 }
}
