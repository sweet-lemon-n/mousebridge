import Foundation
import CoreGraphics

/// Injects remote input on the controlled Mac.
/// All methods are expected to be called on the main thread.
final class InputInjector {
    static let magic: Int64 = 0x4D425249444745 // "MBRIDGE"

    private let source = CGEventSource(stateID: .hidSystemState)
    private(set) var active = false
    private(set) var side: Side?
    private(set) var point = CGPoint.zero
    private var buttonsDown = Set<Int32>()
    private var keysDown = Set<UInt16>()
    private var modifierKeysDown = Set<UInt16>()
    private var currentFlags = CGEventFlags()

    /// Called when the cursor is pushed back across the edge toward the control Mac.
    var onExitRequest: ((Double) -> Void)?

    private var bounds: CGRect {
        return CGDisplayBounds(CGMainDisplayID())
    }

    func begin(side: Side, fraction: Double) {
        if active { releaseAll() }
        self.side = side
        let b = bounds
        let f = min(1.0, max(0.0, fraction))
        switch side {
        case .right:
            point = CGPoint(x: b.minX, y: b.minY + b.height * CGFloat(f))
        case .left:
            point = CGPoint(x: b.maxX - 1, y: b.minY + b.height * CGFloat(f))
        case .top:
            point = CGPoint(x: b.minX + b.width * CGFloat(f), y: b.maxY - 1)
        case .bottom:
            point = CGPoint(x: b.minX + b.width * CGFloat(f), y: b.minY)
        }
        active = true
        CGAssociateMouseAndMouseCursorPosition(1)
        CGWarpMouseCursorPosition(point)
    }

    func move(dx: Int32, dy: Int32) {
        guard active, let side else { return }
        let b = bounds
        var nx = Double(point.x) + Double(dx)
        var ny = Double(point.y) + Double(dy)

        var exitFraction: Double?
        switch side {
        case .right:
            if nx < Double(b.minX) {
                exitFraction = (ny - Double(b.minY)) / Double(b.height)
            }
        case .left:
            if nx > Double(b.maxX) {
                exitFraction = (ny - Double(b.minY)) / Double(b.height)
            }
        case .top:
            if ny < Double(b.minY) {
                exitFraction = (nx - Double(b.minX)) / Double(b.width)
            }
        case .bottom:
            if ny > Double(b.maxY) {
                exitFraction = (nx - Double(b.minX)) / Double(b.width)
            }
        }
        if let exitFraction {
            let f = min(1.0, max(0.0, exitFraction))
            releaseAll()
            onExitRequest?(f)
            return
        }

        nx = min(Double(b.maxX) - 1, max(Double(b.minX), nx))
        ny = min(Double(b.maxY) - 1, max(Double(b.minY), ny))
        point = CGPoint(x: nx, y: ny)

        let type: CGEventType
        let button: CGMouseButton
        if buttonsDown.contains(0) {
            type = .leftMouseDragged
            button = .left
        } else if buttonsDown.contains(1) {
            type = .rightMouseDragged
            button = .right
        } else if !buttonsDown.isEmpty {
            type = .otherMouseDragged
            button = .center
        } else {
            type = .mouseMoved
            button = .left
        }
        guard let event = CGEvent(mouseEventSource: source, mouseType: type,
                                  mouseCursorPosition: point, mouseButton: button) else { return }
        event.flags = currentFlags
        event.setIntegerValueField(.mouseEventDeltaX, value: Int64(dx))
        event.setIntegerValueField(.mouseEventDeltaY, value: Int64(dy))
        event.setIntegerValueField(.eventSourceUserData, value: Self.magic)
        event.post(tap: .cghidEventTap)
    }

    func button(number: Int32, down: Bool, clickState: UInt16) {
        guard active else { return }
        let type: CGEventType
        let mouseButton: CGMouseButton
        switch number {
        case 0:
            type = down ? .leftMouseDown : .leftMouseUp
            mouseButton = .left
        case 1:
            type = down ? .rightMouseDown : .rightMouseUp
            mouseButton = .right
        default:
            type = down ? .otherMouseDown : .otherMouseUp
            mouseButton = .center
        }
        if down { buttonsDown.insert(number) } else { buttonsDown.remove(number) }
        guard let event = CGEvent(mouseEventSource: source, mouseType: type,
                                  mouseCursorPosition: point, mouseButton: mouseButton) else { return }
        event.flags = currentFlags
        event.setIntegerValueField(.mouseEventButtonNumber, value: Int64(number))
        event.setIntegerValueField(.mouseEventClickState, value: Int64(max(1, clickState)))
        event.setIntegerValueField(.eventSourceUserData, value: Self.magic)
        event.post(tap: .cghidEventTap)
    }

    func scroll(lineX: Int32, lineY: Int32, pointX: Int32, pointY: Int32,
                phase: Int32, momentum: Int32, continuous: Int32, count: Int32) {
        guard active else { return }
        // Trackpads report pixel (point) deltas; a classic mouse reports line deltas.
        let usePoint = pointY != 0 || pointX != 0
        let wheelY = usePoint ? pointY : lineY * 10
        let wheelX = usePoint ? pointX : lineX * 10
        guard let event = CGEvent(scrollWheelEvent2Source: source, units: .pixel,
                                  wheelCount: 2, wheel1: wheelY, wheel2: wheelX, wheel3: 0) else { return }
        event.flags = currentFlags
        event.setIntegerValueField(.scrollWheelEventDeltaAxis1, value: Int64(lineY))
        event.setIntegerValueField(.scrollWheelEventDeltaAxis2, value: Int64(lineX))
        event.setIntegerValueField(.scrollWheelEventPointDeltaAxis1, value: Int64(pointY))
        event.setIntegerValueField(.scrollWheelEventPointDeltaAxis2, value: Int64(pointX))
        event.setIntegerValueField(.scrollWheelEventScrollPhase, value: Int64(phase))
        event.setIntegerValueField(.scrollWheelEventMomentumPhase, value: Int64(momentum))
        event.setIntegerValueField(.scrollWheelEventIsContinuous, value: Int64(continuous))
        event.setIntegerValueField(.scrollWheelEventScrollCount, value: Int64(count))
        event.setIntegerValueField(.eventSourceUserData, value: Self.magic)
        event.post(tap: .cghidEventTap)
    }

    func key(keyCode: UInt16, down: Bool, autoRepeat: Bool) {
        guard active else { return }
        if down { keysDown.insert(keyCode) } else { keysDown.remove(keyCode) }
        postKey(keyCode, down: down, autoRepeat: autoRepeat)
    }

    func flagsChanged(keyCode: UInt16, flags: UInt64) {
        guard active else { return }
        let newFlags = CGEventFlags(rawValue: flags)
        currentFlags = newFlags
        if let mask = modifierMask(for: keyCode) {
            if newFlags.contains(mask) {
                modifierKeysDown.insert(keyCode)
            } else {
                modifierKeysDown.remove(keyCode)
            }
        }
        postFlags(keyCode: keyCode, flags: newFlags)
    }

    /// Releases every key/button held on the controlled Mac and leaves remote mode.
    func releaseAll() {
        for code in keysDown { postKey(code, down: false, autoRepeat: false) }
        keysDown.removeAll()
        for number in buttonsDown {
            let type: CGEventType = number == 0 ? .leftMouseUp : (number == 1 ? .rightMouseUp : .otherMouseUp)
            let button: CGMouseButton = number == 0 ? .left : (number == 1 ? .right : .center)
            if let event = CGEvent(mouseEventSource: source, mouseType: type,
                                   mouseCursorPosition: point, mouseButton: button) {
                event.flags = currentFlags
                event.setIntegerValueField(.mouseEventButtonNumber, value: Int64(number))
                event.setIntegerValueField(.eventSourceUserData, value: Self.magic)
                event.post(tap: .cghidEventTap)
            }
        }
        buttonsDown.removeAll()
        for code in modifierKeysDown {
            if let mask = modifierMask(for: code) {
                currentFlags = currentFlags.subtracting(mask)
                postFlags(keyCode: code, flags: currentFlags)
            }
        }
        modifierKeysDown.removeAll()
        currentFlags = CGEventFlags()
        active = false
    }

    private func postKey(_ code: UInt16, down: Bool, autoRepeat: Bool) {
        guard let event = CGEvent(keyboardEventSource: source, virtualKey: code, keyDown: down) else { return }
        event.flags = currentFlags
        event.setIntegerValueField(.keyboardEventAutorepeat, value: autoRepeat ? 1 : 0)
        event.setIntegerValueField(.eventSourceUserData, value: Self.magic)
        event.post(tap: .cghidEventTap)
    }

    private func postFlags(keyCode: UInt16, flags: CGEventFlags) {
        guard let event = CGEvent(keyboardEventSource: source, virtualKey: keyCode, keyDown: true) else { return }
        event.type = .flagsChanged
        event.flags = flags
        event.setIntegerValueField(.eventSourceUserData, value: Self.magic)
        event.post(tap: .cghidEventTap)
    }

    private func modifierMask(for keyCode: UInt16) -> CGEventFlags? {
        switch keyCode {
        case 54, 55: return .maskCommand
        case 56, 60: return .maskShift
        case 58, 61: return .maskAlternate
        case 59, 62: return .maskControl
        case 63: return .maskSecondaryFn
        case 57: return .maskAlphaShift
        default: return nil
        }
    }
}
