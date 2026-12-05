import AppKit
import YeeXCore

@MainActor
final class Canvas: NSView {
    private enum Zoom {
        case fit
        case actualSize
        case belowFit(CGFloat)
        case custom(CGFloat)
    }

    private struct ZoomAnimation {
        let startRect: CGRect
        let startTime = ProcessInfo.processInfo.systemUptime
        static let duration = 0.22

        var progress: CGFloat {
            CGFloat(min(1, (ProcessInfo.processInfo.systemUptime - startTime) / Self.duration))
        }
    }

    weak var controller: Viewer?
    private(set) var image: CGImage?
    private var zoom: Zoom = .fit
    private var pan = CGPoint.zero
    private var smartZoomOrigin: (zoom: Zoom, pan: CGPoint)?
    private var zoomAnimation: ZoomAnimation?
    private var zoomTimer: Timer?
    private var isPanningScrollGesture = false
    private lazy var scrollNavigation = ScrollNavigation(isFree: { [weak self] in
        self?.controller?.freeScroll == true
    }, onDecay: { [weak self] in
        self?.needsDisplay = true
    })

    init() {
        super.init(frame: .zero)
        clipsToBounds = true
        registerForDraggedTypes([.fileURL])
        setAccessibilityElement(true)
        setAccessibilityRole(.image)
    }

    required init?(coder: NSCoder) { fatalError("Canvas is created in code") }
    override var acceptsFirstResponder: Bool { true }
    override var isOpaque: Bool { true }

    private var naturalSize: CGSize {
        guard let image else { return .zero }
        return CGSize(width: image.width, height: image.height)
    }

    private var fittedScale: CGFloat {
        guard image != nil, bounds.width > 0, bounds.height > 0 else { return 1 }
        return min(bounds.width / naturalSize.width, bounds.height / naturalSize.height)
    }

    private var actualScale: CGFloat { 1 / (window?.backingScaleFactor ?? 1) }

    private var displayScale: CGFloat {
        switch zoom {
        case .fit: fittedScale
        case .actualSize: actualScale
        case .belowFit(let scale): max(actualScale, scale)
        case .custom(let scale): max(fittedScale, scale)
        }
    }

    private var displayedSize: CGSize {
        let scale = displayScale
        return CGSize(width: naturalSize.width * scale, height: naturalSize.height * scale)
    }

    private var imageRect: CGRect {
        let size = displayedSize
        return CGRect(x: bounds.midX - size.width / 2 + pan.x, y: bounds.midY - size.height / 2 + pan.y,
                      width: size.width, height: size.height)
    }

    private var presentedImageRect: CGRect {
        let end = imageRect
        guard let animation = zoomAnimation else { return end }
        let start = animation.startRect
        let t = animation.progress
        let eased = t * t * (3 - 2 * t)
        return CGRect(x: start.minX + (end.minX - start.minX) * eased,
                      y: start.minY + (end.minY - start.minY) * eased,
                      width: start.width + (end.width - start.width) * eased,
                      height: start.height + (end.height - start.height) * eased)
    }

    func show(_ image: CGImage?, reset: Bool) {
        let previousSize = naturalSize
        self.image = image
        if reset {
            fit()
        } else {
            if naturalSize != previousSize {
                stopZoomAnimation()
                smartZoomOrigin = nil
            }
            clampPan()
        }
        needsDisplay = true
    }

    func fit() {
        stopZoomAnimation()
        smartZoomOrigin = nil
        zoom = .fit
        pan = .zero
        needsDisplay = true
    }

    func actualSize() {
        guard image != nil else { return }
        takeOverZoomAnimation()
        smartZoomOrigin = nil
        setZoom(.actualSize)
    }

    func scale(by factor: CGFloat, around anchor: CGPoint? = nil) {
        guard image != nil, factor != 1 else { return }
        takeOverZoomAnimation()
        smartZoomOrigin = nil
        let current = displayScale
        let fitScale = fittedScale
        let requested = current * factor
        if current < fitScale, requested < fitScale {
            // A view entered through Actual Size can zoom between 1:1 and Fit.
            let newZoom: Zoom = requested <= actualScale ? .actualSize : .belowFit(requested)
            setZoom(newZoom, around: anchor)
        } else if requested <= fitScale {
            fit()
        } else {
            let maximum = max(current, fitScale * 128, actualScale)
            setZoom(.custom(min(requested, maximum)), around: anchor)
        }
    }

    func toggleSmartZoom(around point: CGPoint) {
        guard image != nil, bounds.width > 0, bounds.height > 0 else { return }
        let start = presentedImageRect
        if let origin = smartZoomOrigin {
            let previous = imageRect
            smartZoomOrigin = nil
            zoom = origin.zoom
            pan = origin.pan
            clampPan()
            // A resize may already have made both states show the same image rectangle.
            if imageRect != previous {
                animateZoom(from: start)
                return
            }
        }

        let fitScale = fittedScale
        let fillScale = max(bounds.width / naturalSize.width, bounds.height / naturalSize.height)
        let target = min(fitScale * 3, max(fitScale * 1.5, fillScale, actualScale))
        let origin = (zoom, pan)
        if displayScale >= target {
            fit()
        } else {
            let focus = start.contains(point) ? point : CGPoint(x: start.midX, y: start.midY)
            let ratio = target / (start.width / naturalSize.width)
            zoom = .custom(target)
            pan = CGPoint(x: (start.midX - focus.x) * ratio, y: (start.midY - focus.y) * ratio)
            clampPan()
        }
        smartZoomOrigin = origin
        animateZoom(from: start)
    }

    private func animateZoom(from start: CGRect) {
        stopZoomAnimation()
        needsDisplay = true
        guard start != imageRect, window?.isVisible == true,
              !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion else { return }
        zoomAnimation = ZoomAnimation(startRect: start)
        let timer = Timer(timeInterval: 1.0 / 60, repeats: true) { [weak self] timer in
            guard let self else { return timer.invalidate() }
            MainActor.assumeIsolated {
                if (self.zoomAnimation?.progress ?? 1) >= 1 { self.stopZoomAnimation() }
                self.needsDisplay = true
            }
        }
        zoomTimer = timer
        RunLoop.main.add(timer, forMode: .common)
    }

    private func stopZoomAnimation() {
        zoomTimer?.invalidate()
        zoomTimer = nil
        zoomAnimation = nil
    }

    private func takeOverZoomAnimation() {
        guard zoomAnimation != nil else { return }
        let rect = presentedImageRect
        stopZoomAnimation()
        let scale = rect.width / naturalSize.width
        zoom = scale < fittedScale ? .belowFit(scale) : .custom(scale)
        pan = CGPoint(x: rect.midX - bounds.midX, y: rect.midY - bounds.midY)
        clampPan()
        needsDisplay = true
    }

    private func setZoom(_ newZoom: Zoom, around anchor: CGPoint? = nil) {
        let before = displayScale
        let anchor = anchor ?? CGPoint(x: bounds.midX, y: bounds.midY)
        let offset = CGPoint(x: anchor.x - bounds.midX, y: anchor.y - bounds.midY)
        zoom = newZoom
        let ratio = displayScale / before
        pan.x = offset.x - (offset.x - pan.x) * ratio
        pan.y = offset.y - (offset.y - pan.y) * ratio
        clampPan()
        needsDisplay = true
    }

    private func clampPan() {
        let size = displayedSize
        let x = max(0, (size.width - bounds.width) / 2)
        let y = max(0, (size.height - bounds.height) / 2)
        pan.x = min(x, max(-x, pan.x))
        pan.y = min(y, max(-y, pan.y))
    }

    override func setFrameSize(_ newSize: NSSize) {
        if newSize != frame.size { stopZoomAnimation() }
        super.setFrameSize(newSize)
        clampPan()
        needsDisplay = true
    }

    override func viewDidChangeBackingProperties() {
        super.viewDidChangeBackingProperties()
        stopZoomAnimation()
        clampPan()
        needsDisplay = true
    }

    override func draw(_ dirtyRect: NSRect) {
        NSColor(white: 0.105, alpha: 1).setFill()
        dirtyRect.fill()
        if let image, let context = NSGraphicsContext.current?.cgContext {
            var rect = presentedImageRect
            let actual = actualScale
            if zoomAnimation == nil, abs(displayScale - actual) <= actual.ulp * 2 {
                // Centering or panning can put a 1:1 image between backing pixels.
                let origin = context.convertToDeviceSpace(rect).origin
                let aligned = CGPoint(x: origin.x.rounded(), y: origin.y.rounded())
                rect = context.convertToUserSpace(CGRect(origin: aligned, size: naturalSize))
            }
            context.interpolationQuality = .high
            context.draw(image, in: rect)
        } else {
            let hint = controller?.emptyMessage ?? "Open an image or folder"
            let attributes: [NSAttributedString.Key: Any] = [
                .foregroundColor: NSColor(white: 0.72, alpha: 1), .font: NSFont.systemFont(ofSize: 15)
            ]
            let size = (hint as NSString).size(withAttributes: attributes)
            (hint as NSString).draw(at: CGPoint(x: bounds.midX - size.width / 2, y: bounds.midY - size.height / 2),
                                    withAttributes: attributes)
        }
        drawGauge(vertical: true, value: scrollNavigation.amount.y)
        drawGauge(vertical: false, value: scrollNavigation.amount.x)
    }

    private func drawGauge(vertical: Bool, value: Double) {
        guard value != 0 else { return }
        let length = min(90, abs(value) / 100 * 90)
        NSColor.controlAccentColor.withAlphaComponent(0.85).setFill()
        let rect = vertical
            ? CGRect(x: 3, y: bounds.midY + (value > 0 ? 0 : -length), width: 4, height: length)
            : CGRect(x: bounds.midX + (value > 0 ? -length : 0), y: bounds.maxY - 7, width: length, height: 4)
        NSBezierPath(roundedRect: rect, xRadius: 2, yRadius: 2).fill()
    }

    override func keyDown(with event: NSEvent) {
        guard let controller else { return super.keyDown(with: event) }
        if controller.handleTransferKey(event) { return }
        switch event.keyCode {
        case 126: controller.navigate(vertical: true, forward: true)
        case 125: controller.navigate(vertical: true, forward: false)
        case 123: controller.navigate(vertical: false, forward: true)
        case 124: controller.navigate(vertical: false, forward: false)
        default:
            switch event.charactersIgnoringModifiers {
            case "=", "+": scale(by: 1.25)
            case "-": scale(by: 0.8)
            default: super.keyDown(with: event)
            }
        }
    }

    override func scrollWheel(with event: NSEvent) {
        _ = scrollImage(with: event, pointerInside: true)
    }

    func scrollImage(with event: NSEvent, pointerInside: Bool) -> Bool {
        let multiplier: CGFloat = event.hasPreciseScrollingDeltas ? 1 : 40
        let delta = CGPoint(x: event.scrollingDeltaX * multiplier, y: event.scrollingDeltaY * multiplier)
        return scrollImage(by: delta, phase: event.phase, momentumPhase: event.momentumPhase, pointerInside: pointerInside)
    }

    func scrollImage(by delta: CGPoint, phase: NSEvent.Phase, momentumPhase: NSEvent.Phase, pointerInside: Bool) -> Bool {
        let hasPhase = !phase.isEmpty || !momentumPhase.isEmpty
        if !hasPhase || phase.contains(.mayBegin) || phase.contains(.began) {
            isPanningScrollGesture = false
        }
        guard pointerInside || isPanningScrollGesture else { return false }

        let cancelled = phase.contains(.cancelled) || momentumPhase.contains(.cancelled)
        defer {
            // The fingers can lift before AppKit starts sending momentum events.
            if cancelled || momentumPhase.contains(.ended) { isPanningScrollGesture = false }
        }
        guard !cancelled, delta != .zero else { return true }

        let vertical = abs(delta.y) >= abs(delta.x)
        let size = presentedImageRect.size
        let canPanX = size.width > bounds.width + 0.5
        let canPanY = size.height > bounds.height + 0.5
        if isPanningScrollGesture || (vertical ? canPanY : canPanX) {
            isPanningScrollGesture = hasPhase
            let movement = CGPoint(x: canPanX ? delta.x : 0, y: canPanY ? -delta.y : 0)
            if movement != .zero {
                takeOverZoomAnimation()
                pan.x += movement.x
                pan.y += movement.y
                clampPan()
                needsDisplay = true
            }
            return true
        }

        guard zoomAnimation == nil else { return true }

        if let forward = scrollNavigation.accumulate(vertical ? delta.y : delta.x, vertical: vertical) {
            controller?.navigate(vertical: vertical, forward: forward)
        }
        needsDisplay = true
        return true
    }

    func stopScrollDecay() {
        scrollNavigation.stopDecay()
    }

    override func magnify(with event: NSEvent) {
        scale(by: max(0.1, 1 + event.magnification), around: convert(event.locationInWindow, from: nil))
    }

    override func smartMagnify(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        guard image != nil, bounds.contains(point) else { return super.smartMagnify(with: event) }
        toggleSmartZoom(around: point)
    }

    override func mouseDown(with event: NSEvent) {
        window?.makeFirstResponder(self)
        if event.clickCount == 2 { controller?.fitWindow(); return }
        let size = presentedImageRect.size
        if size.width <= bounds.width + 0.5, size.height <= bounds.height + 0.5 {
            window?.performDrag(with: event)
        }
    }

    override func mouseDragged(with event: NSEvent) {
        takeOverZoomAnimation()
        pan.x += event.deltaX
        pan.y -= event.deltaY
        clampPan()
        needsDisplay = true
    }

    override func menu(for event: NSEvent) -> NSMenu? {
        let menu = NSMenu()
        menu.addItem(withTitle: "Reveal in Finder", action: #selector(Viewer.reveal), keyEquivalent: "").target = controller
        menu.addItem(withTitle: "Info", action: #selector(Viewer.toggleInfo), keyEquivalent: "").target = controller
        return menu
    }

    override func draggingEntered(_ sender: any NSDraggingInfo) -> NSDragOperation {
        dropURLs(sender).isEmpty ? [] : .copy
    }

    override func performDragOperation(_ sender: any NSDraggingInfo) -> Bool {
        let urls = dropURLs(sender)
        guard let controller, let first = urls.first else { return false }
        controller.open(first)
        for url in urls.dropFirst() { (NSApp.delegate as? Application)?.newViewer(opening: url) }
        return true
    }

    private func dropURLs(_ sender: any NSDraggingInfo) -> [URL] {
        sender.draggingPasteboard.readObjects(forClasses: [NSURL.self],
            options: [.urlReadingFileURLsOnly: true]) as? [URL] ?? []
    }
}
