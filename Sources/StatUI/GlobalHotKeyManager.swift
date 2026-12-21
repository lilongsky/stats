import AppKit
import Carbon.HIToolbox
import Foundation
import StatCore

/// Permissionless system-wide global hotkey manager backed by `Carbon.HIToolbox`
/// (`RegisterEventHotKey`). Does NOT require Accessibility (`AXIsProcessTrusted`) permission.
public final class GlobalHotKeyManager: @unchecked Sendable {
    public static let recordingStateChangedNotification = Notification.Name("eu.exelban.StatNext.hotkeyRecordingChanged")

    private static let hotKeySignature: OSType = 0x53544154 // 'STAT'
    private static let hotKeyIDValue: UInt32 = 1

    public var onTrigger: ((String) -> Void)?

    private var eventHandlerRef: EventHandlerRef?
    private var hotKeyRef: EventHotKeyRef?
    private var currentConfig = GlobalHotKeyConfig()
    private var isSuspendedForRecording = false
    private var recordingObserver: NSObjectProtocol?

    public init() {
        recordingObserver = NotificationCenter.default.addObserver(
            forName: Self.recordingStateChangedNotification,
            object: nil,
            queue: .main
        ) { [weak self] note in
            let recording = (note.object as? Bool) ?? false
            self?.suspendForRecording(recording)
        }
    }

    deinit {
        stop()
    }

    public func apply(config: GlobalHotKeyConfig) {
        if Thread.isMainThread {
            applyOnMain(config: config)
        } else {
            DispatchQueue.main.async { [weak self] in
                self?.applyOnMain(config: config)
            }
        }
    }

    public func suspendForRecording(_ suspended: Bool) {
        if Thread.isMainThread {
            isSuspendedForRecording = suspended
            refreshRegistration()
        } else {
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                self.isSuspendedForRecording = suspended
                self.refreshRegistration()
            }
        }
    }

    public func stop() {
        if let obs = recordingObserver {
            NotificationCenter.default.removeObserver(obs)
            recordingObserver = nil
        }
        unregisterHotKey()
        if let handler = eventHandlerRef {
            RemoveEventHandler(handler)
            eventHandlerRef = nil
        }
    }

    // MARK: - Private Registration

    private func applyOnMain(config: GlobalHotKeyConfig) {
        currentConfig = config
        refreshRegistration()
    }

    private func refreshRegistration() {
        unregisterHotKey()
        guard currentConfig.enabled,
              !isSuspendedForRecording,
              currentConfig.carbonModifiers != 0 else {
            return
        }
        installHandlerIfNeeded()

        let hotKeyID = EventHotKeyID(signature: Self.hotKeySignature, id: Self.hotKeyIDValue)
        var ref: EventHotKeyRef?
        let status = RegisterEventHotKey(
            currentConfig.keyCode,
            currentConfig.carbonModifiers,
            hotKeyID,
            GetApplicationEventTarget(),
            0,
            &ref
        )
        if status == noErr, let ref {
            hotKeyRef = ref
        }
    }

    private func unregisterHotKey() {
        if let ref = hotKeyRef {
            UnregisterEventHotKey(ref)
            hotKeyRef = nil
        }
    }

    private func installHandlerIfNeeded() {
        guard eventHandlerRef == nil else { return }
        var eventType = EventTypeSpec(
            eventClass: OSType(kEventClassKeyboard),
            eventKind: UInt32(kEventHotKeyPressed)
        )
        let userData = Unmanaged.passUnretained(self).toOpaque()
        var handler: EventHandlerRef?
        let status = InstallEventHandler(
            GetApplicationEventTarget(),
            Self.carbonEventCallback,
            1,
            &eventType,
            userData,
            &handler
        )
        if status == noErr, let handler {
            eventHandlerRef = handler
        }
    }

    private static let carbonEventCallback: EventHandlerUPP = { _, event, userData -> OSStatus in
        guard let event, let userData else { return OSStatus(eventNotHandledErr) }
        var hotKeyID = EventHotKeyID()
        let status = GetEventParameter(
            event,
            EventParamName(kEventParamDirectObject),
            EventParamType(typeEventHotKeyID),
            nil,
            MemoryLayout<EventHotKeyID>.size,
            nil,
            &hotKeyID
        )
        guard status == noErr,
              hotKeyID.signature == GlobalHotKeyManager.hotKeySignature,
              hotKeyID.id == GlobalHotKeyManager.hotKeyIDValue else {
            return OSStatus(eventNotHandledErr)
        }
        let manager = Unmanaged<GlobalHotKeyManager>.fromOpaque(userData).takeUnretainedValue()
        let target = manager.currentConfig.target
        DispatchQueue.main.async { [weak manager] in
            manager?.onTrigger?(target)
        }
        return noErr
    }

    // MARK: - Formatting & Conversion Helpers

    public static func carbonModifiers(from flags: NSEvent.ModifierFlags) -> UInt32 {
        var carbon: UInt32 = 0
        if flags.contains(.command) { carbon |= UInt32(cmdKey) }
        if flags.contains(.option) { carbon |= UInt32(optionKey) }
        if flags.contains(.control) { carbon |= UInt32(controlKey) }
        if flags.contains(.shift) { carbon |= UInt32(shiftKey) }
        return carbon
    }

    public static func hasPrimaryModifier(_ carbonModifiers: UInt32) -> Bool {
        let primaryMask = UInt32(cmdKey) | UInt32(optionKey) | UInt32(controlKey)
        return (carbonModifiers & primaryMask) != 0
    }

    public static func formatShortcut(keyCode: UInt32, carbonModifiers: UInt32) -> String {
        var out = ""
        if (carbonModifiers & UInt32(controlKey)) != 0 { out += "⌃" }
        if (carbonModifiers & UInt32(optionKey)) != 0 { out += "⌥" }
        if (carbonModifiers & UInt32(shiftKey)) != 0 { out += "⇧" }
        if (carbonModifiers & UInt32(cmdKey)) != 0 { out += "⌘" }
        out += keyName(for: keyCode)
        return out
    }

    private static func keyName(for keyCode: UInt32) -> String {
        switch Int(keyCode) {
        case kVK_ANSI_A: return "A"
        case kVK_ANSI_B: return "B"
        case kVK_ANSI_C: return "C"
        case kVK_ANSI_D: return "D"
        case kVK_ANSI_E: return "E"
        case kVK_ANSI_F: return "F"
        case kVK_ANSI_G: return "G"
        case kVK_ANSI_H: return "H"
        case kVK_ANSI_I: return "I"
        case kVK_ANSI_J: return "J"
        case kVK_ANSI_K: return "K"
        case kVK_ANSI_L: return "L"
        case kVK_ANSI_M: return "M"
        case kVK_ANSI_N: return "N"
        case kVK_ANSI_O: return "O"
        case kVK_ANSI_P: return "P"
        case kVK_ANSI_Q: return "Q"
        case kVK_ANSI_R: return "R"
        case kVK_ANSI_S: return "S"
        case kVK_ANSI_T: return "T"
        case kVK_ANSI_U: return "U"
        case kVK_ANSI_V: return "V"
        case kVK_ANSI_W: return "W"
        case kVK_ANSI_X: return "X"
        case kVK_ANSI_Y: return "Y"
        case kVK_ANSI_Z: return "Z"
        case kVK_ANSI_0: return "0"
        case kVK_ANSI_1: return "1"
        case kVK_ANSI_2: return "2"
        case kVK_ANSI_3: return "3"
        case kVK_ANSI_4: return "4"
        case kVK_ANSI_5: return "5"
        case kVK_ANSI_6: return "6"
        case kVK_ANSI_7: return "7"
        case kVK_ANSI_8: return "8"
        case kVK_ANSI_9: return "9"
        case kVK_ANSI_Minus: return "-"
        case kVK_ANSI_Equal: return "="
        case kVK_ANSI_LeftBracket: return "["
        case kVK_ANSI_RightBracket: return "]"
        case kVK_ANSI_Semicolon: return ";"
        case kVK_ANSI_Quote: return "'"
        case kVK_ANSI_Comma: return ","
        case kVK_ANSI_Period: return "."
        case kVK_ANSI_Slash: return "/"
        case kVK_ANSI_Backslash: return "\\"
        case kVK_ANSI_Grave: return "`"
        case kVK_Space: return "Space"
        case kVK_Return: return "↩"
        case kVK_Tab: return "⇥"
        case kVK_Delete: return "⌫"
        case kVK_Escape: return "⎋"
        case kVK_LeftArrow: return "←"
        case kVK_RightArrow: return "→"
        case kVK_UpArrow: return "↑"
        case kVK_DownArrow: return "↓"
        case kVK_F1: return "F1"
        case kVK_F2: return "F2"
        case kVK_F3: return "F3"
        case kVK_F4: return "F4"
        case kVK_F5: return "F5"
        case kVK_F6: return "F6"
        case kVK_F7: return "F7"
        case kVK_F8: return "F8"
        case kVK_F9: return "F9"
        case kVK_F10: return "F10"
        case kVK_F11: return "F11"
        case kVK_F12: return "F12"
        default: return "Key\(keyCode)"
        }
    }
}
