import AppKit
import ImageIO
import ScreenCaptureKit
import UniformTypeIdentifiers
import Vision

extension NSScreen {
    var displayID: CGDirectDisplayID? { (deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value }
    static var pointerScreen: NSScreen? { screens.first { $0.frame.contains(NSEvent.mouseLocation) } ?? main }
}

struct Observation {
    let jpeg: Data
    let text: String
    let displayID: CGDirectDisplayID
    let bounds: CGRect
    let width: Int
    let height: Int

    /// Quartz global points, including the origin of a secondary display.
    func point(_ x: Int, _ y: Int) -> CGPoint {
        func offset(_ value: Int, _ length: CGFloat) -> CGFloat {
            // Never land on the next monitor, including at 1000.
            min(length - 1, max(0, (CGFloat(value) * length / 1000).rounded()))
        }
        return CGPoint(x: bounds.minX + offset(x, bounds.width),
                       y: bounds.minY + offset(y, bounds.height))
    }

    static func imageSize(_ bounds: CGRect, pixelScale: CGFloat) -> (width: Int, height: Int) {
        let factor = min(pixelScale, 1440 / max(1, max(bounds.width, bounds.height)))
        func even(_ length: CGFloat) -> Int { max(2, Int((length * factor / 2).rounded()) * 2) }
        return (even(bounds.width), even(bounds.height))
    }

    /// Vision uses normalized coordinates with the origin at the lower left.
    static func textCenter(_ box: CGRect) -> (x: Int, y: Int) {
        func unit(_ v: CGFloat) -> Int { Int((min(1, max(0, v)) * 1000).rounded()) }
        return (unit(box.midX), unit(1 - box.midY))
    }

    private static func recognize(_ image: CGImage) throws -> String {
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .accurate
        request.automaticallyDetectsLanguage = true
        request.usesLanguageCorrection = false
        try VNImageRequestHandler(cgImage: image).perform([request])
        var lines: [String] = []
        var length = 0
        for item in request.results ?? [] {
            guard let candidate = item.topCandidates(1).first else { continue }
            let center = textCenter(item.boundingBox)
            let line = "[\(center.x),\(center.y)] \(candidate.string.prefix(512))"
            length += line.utf8.count + 1
            if length > 16_000 { break }
            lines.append(line)
        }
        return lines.joined(separator: "\n")
    }

    // Run encoding and Vision off the main actor so the stop button stays responsive.
    static func process(_ image: CGImage, displayID: CGDirectDisplayID, bounds: CGRect,
                        ocr: Bool) async throws -> Observation {
        try Task.checkCancellation()
        let data = NSMutableData()
        guard let target = CGImageDestinationCreateWithData(
            data, UTType.jpeg.identifier as CFString, 1, nil
        ) else { throw DesktopError("Couldn’t prepare the screen image.") }
        CGImageDestinationAddImage(target, image, [kCGImageDestinationLossyCompressionQuality: 0.84] as CFDictionary)
        guard CGImageDestinationFinalize(target) else {
            throw DesktopError("Couldn’t encode the screen image.")
        }
        let text = ocr ? try recognize(image) : ""
        try Task.checkCancellation()
        return Observation(jpeg: data as Data, text: text, displayID: displayID,
                           bounds: bounds, width: image.width, height: image.height)
    }
}

private struct DesktopError: LocalizedError {
    let message: String
    init(_ message: String) { self.message = message }
    var errorDescription: String? { message }
}

/// Validate an entire keyboard action before any event can be posted.
enum DesktopInput {
    struct KeyStroke {
        let code: CGKeyCode
        let down: Bool
        let flags: CGEventFlags
    }

    private static let keyCodes: [String: CGKeyCode] = [
        "a": 0, "s": 1, "d": 2, "f": 3, "h": 4, "g": 5, "z": 6, "x": 7,
        "c": 8, "v": 9, "b": 11, "q": 12, "w": 13, "e": 14, "r": 15, "y": 16,
        "t": 17, "1": 18, "2": 19, "3": 20, "4": 21, "6": 22, "5": 23, "=": 24,
        "9": 25, "7": 26, "-": 27, "8": 28, "0": 29, "]": 30, "o": 31,
        "u": 32, "[": 33, "i": 34, "p": 35, "return": 36, "enter": 36, "l": 37,
        "j": 38, "'": 39, "k": 40, ";": 41, "\\": 42, ",": 43, "/": 44, "n": 45,
        "m": 46, ".": 47, "tab": 48, "space": 49, "`": 50, "delete": 51,
        "backspace": 51, "escape": 53, "esc": 53, "home": 115, "pageup": 116,
        "forwarddelete": 117, "end": 119, "pagedown": 121, "left": 123,
        "right": 124, "down": 125, "up": 126, "f1": 122, "f2": 120, "f3": 99,
        "f4": 118, "f5": 96, "f6": 97, "f7": 98, "f8": 100, "f9": 101,
        "f10": 109, "f11": 103, "f12": 111
    ]
    private static let modifiers: [String: (CGKeyCode, CGEventFlags)] = [
        "cmd": (55, .maskCommand), "command": (55, .maskCommand),
        "ctrl": (59, .maskControl), "control": (59, .maskControl),
        "alt": (58, .maskAlternate), "option": (58, .maskAlternate),
        "shift": (56, .maskShift)
    ]

    static func keySequence(_ keys: [String]) throws -> [KeyStroke] {
        let names = keys.map { $0.trimmingCharacters(in: .whitespaces).lowercased() }
        guard let last = names.last, let code = keyCodes[last] else {
            throw DesktopError("Unsupported shortcut. Use modifiers followed by one key.")
        }
        var flags = CGEventFlags()
        var downs: [KeyStroke] = []
        var ups: [KeyStroke] = []
        for name in names.dropLast() {
            guard let (key, mask) = modifiers[name], !flags.contains(mask) else {
                throw DesktopError("Unsupported or repeated shortcut modifier.")
            }
            ups.append(KeyStroke(code: key, down: false, flags: flags))
            flags.insert(mask)
            downs.append(KeyStroke(code: key, down: true, flags: flags))
        }
        let main = [KeyStroke(code: code, down: true, flags: flags),
                    KeyStroke(code: code, down: false, flags: flags)]
        return downs + main + ups.reversed()
    }

    /// Quartz supports 20 UTF-16 code units per event. Keep graphemes intact.
    static func textChunks(_ text: String) throws -> [[UniChar]] {
        var chunks: [[UniChar]] = []
        var chunk: [UniChar] = []
        for character in text {
            let units = String(character).utf16
            guard units.count <= 20 else {
                throw DesktopError("This text contains an unsupported character sequence.")
            }
            if chunk.count + units.count > 20 {
                chunks.append(chunk)
                chunk = []
            }
            chunk.append(contentsOf: units)
        }
        if !chunk.isEmpty { chunks.append(chunk) }
        return chunks
    }

    static func wheelDelta(_ amount: Int?) throws -> Int32 {
        guard let amount, amount != 0, (-3000...3000).contains(amount) else {
            throw DesktopError("The scroll distance is out of range.")
        }
        // Quartz counts upward motion as positive. The model counts downward.
        return Int32(-amount)
    }
}

@MainActor final class Desktop {
    nonisolated static let eventTag: Int64 = 0x474C494445

    func observe(ocr: Bool, displayID: CGDirectDisplayID? = nil) async throws -> Observation {
        try Task.checkCancellation()
        guard CGPreflightScreenCaptureAccess() else {
            throw DesktopError("Allow Screen Recording for Glide in System Settings, then reopen Glide.")
        }
        let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
        try Task.checkCancellation()
        // Pick the display once per task. A moving pointer must not change what the model sees.
        guard let selected = displayID ?? NSScreen.pointerScreen?.displayID,
              let display = content.displays.first(where: { $0.displayID == selected })
        else { throw DesktopError("The task’s display is no longer available.") }
        let id = display.displayID
        let bounds = CGDisplayBounds(id)
        let ownApps = content.applications.filter { $0.processID == getpid() }
        let filter: SCContentFilter
        if ownApps.isEmpty {
            let windowIDs = Set(NSApp.windows.map { CGWindowID(truncatingIfNeeded: $0.windowNumber) })
            let ownWindows = content.windows.filter {
                $0.owningApplication?.processID == getpid() || windowIDs.contains($0.windowID)
            }
            filter = SCContentFilter(display: display, excludingWindows: ownWindows)
        } else {
            filter = SCContentFilter(display: display, excludingApplications: ownApps, exceptingWindows: [])
        }
        let size = Observation.imageSize(bounds, pixelScale: CGFloat(filter.pointPixelScale))
        let config = SCStreamConfiguration()
        config.width = size.width
        config.height = size.height
        config.showsCursor = true
        config.colorSpaceName = CGColorSpace.sRGB
        let image = try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: config)
        return try await Observation.process(image, displayID: id, bounds: bounds, ocr: ocr)
    }

    func perform(_ action: Action, in frame: Observation) async throws {
        try Task.checkCancellation()
        guard AXIsProcessTrusted() else {
            throw DesktopError("Allow Accessibility for Glide in System Settings to click and type.")
        }
        guard CGDisplayIsActive(frame.displayID) != 0, CGDisplayBounds(frame.displayID) == frame.bounds else {
            throw DesktopError("The display changed. Try the request again.")
        }
        let sender = try InputSender()
        switch action.kind {
        case "type":
            guard let text = action.text, !text.isEmpty else { throw DesktopError("Missing text.") }
            let target = try keyboardTarget()
            for chunk in try DesktopInput.textChunks(text) {
                try Task.checkCancellation()
                guard try keyboardTarget() == target else {
                    throw DesktopError("Stopped typing because the focused app changed.")
                }
                try sender.type(chunk)
                try await Task.sleep(for: .milliseconds(12))
            }
        case "key":
            _ = try keyboardTarget()
            try sender.press(DesktopInput.keySequence(action.keys ?? []))
        case "click", "doubleClick", "rightClick", "move", "drag", "scroll":
            let start = try target(action.x, action.y, frame)
            let end = action.kind == "drag" ? try target(action.x2, action.y2, frame) : nil
            let scroll = action.kind == "scroll" ? try DesktopInput.wheelDelta(action.amount) : nil
            try sender.move(to: start)
            if action.kind == "move" { return }
            try await Task.sleep(for: .milliseconds(28))
            try Task.checkCancellation()
            if let end {
                try await sender.drag(from: start, to: end)
            } else if let scroll {
                try sender.scroll(at: start, by: scroll)
            } else {
                try sender.click(at: start, right: action.kind == "rightClick", count: 1)
                if action.kind == "doubleClick" {
                    try await Task.sleep(for: .milliseconds(52))
                    try Task.checkCancellation()
                    try sender.click(at: start, right: false, count: 2)
                }
            }
        default: throw DesktopError("Unsupported desktop action.")
        }
    }

    private func keyboardTarget() throws -> pid_t {
        guard NSApp.keyWindow == nil, let app = NSWorkspace.shared.frontmostApplication,
              app.processIdentifier != getpid() else {
            throw DesktopError("Focus the destination app and try again.")
        }
        return app.processIdentifier
    }

    private func target(_ x: Int?, _ y: Int?, _ frame: Observation) throws -> CGPoint {
        guard let x, let y, (0...1000).contains(x), (0...1000).contains(y) else {
            throw DesktopError("Target is outside the observed display.")
        }
        let point = frame.point(x, y)
        let cocoa = CGPoint(x: point.x, y: CGDisplayBounds(CGMainDisplayID()).height - point.y)
        if NSApp.windows.contains(where: {
            $0.isVisible && !$0.ignoresMouseEvents && $0.alphaValue > 0 && $0.frame.contains(cocoa)
        }) { throw DesktopError("Move the Glide panel away from the target and try again.") }
        return point
    }
}

@MainActor private struct InputSender {
    let source: CGEventSource

    init() throws {
        guard let source = CGEventSource(stateID: .privateState) else { throw Self.inputError }
        source.localEventsSuppressionInterval = 0
        source.userData = Desktop.eventTag
        self.source = source
    }

    private static var inputError: DesktopError { DesktopError("Couldn’t create a Mac input event.") }

    private func post(_ event: CGEvent) {
        event.setIntegerValueField(.eventSourceUserData, value: Desktop.eventTag)
        event.post(tap: .cghidEventTap)
    }

    func press(_ strokes: [DesktopInput.KeyStroke]) throws {
        // Construct all key-down and key-up events first. Never suspend mid-chord.
        let events = try strokes.map { stroke -> CGEvent in
            guard let event = CGEvent(keyboardEventSource: source, virtualKey: stroke.code, keyDown: stroke.down)
            else { throw Self.inputError }
            event.flags = stroke.flags
            return event
        }
        events.forEach(post)
    }

    func type(_ units: [UniChar]) throws {
        guard let down = CGEvent(keyboardEventSource: source, virtualKey: 0, keyDown: true),
              let up = CGEvent(keyboardEventSource: source, virtualKey: 0, keyDown: false)
        else { throw Self.inputError }
        for event in [down, up] {
            event.flags = []
            event.keyboardSetUnicodeString(stringLength: units.count, unicodeString: units)
            post(event)
        }
    }

    func scroll(at p: CGPoint, by delta: Int32) throws {
        guard let event = CGEvent(scrollWheelEvent2Source: source, units: .pixel, wheelCount: 1,
                                  wheel1: delta, wheel2: 0, wheel3: 0)
        else { throw Self.inputError }
        event.location = p
        post(event)
    }

    private func mouse(_ type: CGEventType, _ p: CGPoint, _ button: CGMouseButton = .left) throws -> CGEvent {
        guard let event = CGEvent(mouseEventSource: source, mouseType: type, mouseCursorPosition: p, mouseButton: button)
        else { throw Self.inputError }
        return event
    }

    func move(to p: CGPoint) throws { post(try mouse(.mouseMoved, p)) }

    func click(at p: CGPoint, right: Bool, count: Int64) throws {
        let button: CGMouseButton = right ? .right : .left
        let down = try mouse(right ? .rightMouseDown : .leftMouseDown, p, button)
        let up = try mouse(right ? .rightMouseUp : .leftMouseUp, p, button)
        for event in [down, up] {
            event.setIntegerValueField(.mouseEventClickState, value: count)
            post(event)
        }
    }

    func drag(from start: CGPoint, to end: CGPoint) async throws {
        let down = try mouse(.leftMouseDown, start)
        let up = try mouse(.leftMouseUp, start)
        down.setIntegerValueField(.mouseEventClickState, value: 1)
        up.setIntegerValueField(.mouseEventClickState, value: 1)
        post(down)
        // Cancellation must release at the last posted position, not jump to the destination.
        defer { post(up) }
        try await Task.sleep(for: .milliseconds(65))
        for step in 1...20 {
            try Task.checkCancellation()
            let f = CGFloat(step) / 20
            let point = CGPoint(x: start.x + (end.x - start.x) * f,
                                y: start.y + (end.y - start.y) * f)
            let event = try mouse(.leftMouseDragged, point)
            post(event)
            up.location = point
            try await Task.sleep(for: .milliseconds(12))
        }
    }
}
