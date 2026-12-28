import AppKit
import Carbon.HIToolbox

/// Keys that work without ⌘ while the photo, not a text field, has the keyboard.
public enum CanvasKey: Sendable {
    /// Held: shows the photo as it was.
    case original
    case photoOnly
    case crop, retouch, masks
    /// The brush.
    case smaller, larger, softer, harder, eraser
    /// The marks of what was painted over.
    case marks
    /// What a mask covers, in red.
    case wash
    case delete, previousStroke, nextStroke
    /// Held: drags the photo whatever tool is active.
    case hand
    case finish, cancel
    /// The photo beside this one.
    case previous, next

    public init?(_ event: NSEvent) {
        if event.type == .keyDown, event.modifierFlags.intersection([.command, .option, .control]) == .option {
            switch Int(event.keyCode) {
            case kVK_LeftArrow: self = .previousStroke; return
            case kVK_RightArrow: self = .nextStroke; return
            default: break
            }
        }
        // A key let go of is the one that was pressed, whatever is held with it by now.
        guard event.type == .keyUp || event.modifierFlags.isDisjoint(with: [.command, .option, .control]) else { return nil }
        // Right of P, whatever is typed there: letters on some layouts, and accents that type nothing on others.
        switch Int(event.keyCode) {
        case kVK_ANSI_LeftBracket: self = event.modifierFlags.contains(.shift) ? .softer : .smaller; return
        case kVK_ANSI_RightBracket: self = event.modifierFlags.contains(.shift) ? .harder : .larger; return
        default: break
        }
        guard let typed = event.charactersIgnoringModifiers?.lowercased(), !typed.isEmpty else { return nil }
        // On other layouts the backslash key types a letter, and may have no backslash at all.
        if Int(event.keyCode) == kVK_ANSI_Backslash {
            self = .original
            return
        }
        switch Int(event.keyCode) {
        case kVK_LeftArrow: self = .previous; return
        case kVK_RightArrow: self = .next; return
        case kVK_Delete, kVK_ForwardDelete: self = .delete; return
        default: break
        }
        let isLatin = typed.unicodeScalars.allSatisfy(\.isASCII)
        switch isLatin ? typed : Self.latinCharacter(for: event.keyCode) ?? typed {
        case "\\": self = .original
        case "f": self = .photoOnly
        case "r": self = .crop
        case "q": self = .retouch
        case "h": self = .marks
        case "m": self = .masks
        case "o": self = .wash
        case "x": self = .eraser
        case " ": self = .hand
        case "\r", "\u{3}": self = .finish
        case "\u{1b}": self = .cancel
        default: return nil
        }
    }

    /// What a key types on the person's Latin keyboard layout.
    static func latinCharacter(for keyCode: UInt16) -> String? {
        guard let source = TISCopyCurrentASCIICapableKeyboardLayoutInputSource()?.takeRetainedValue(),
              let pointer = TISGetInputSourceProperty(source, kTISPropertyUnicodeKeyLayoutData) else { return nil }
        let layout = Unmanaged<CFData>.fromOpaque(pointer).takeUnretainedValue() as Data
        var deadKeys: UInt32 = 0, length = 0
        var characters = [UniChar](repeating: 0, count: 4)
        let status = layout.withUnsafeBytes { bytes -> OSStatus in
            guard let base = bytes.bindMemory(to: UCKeyboardLayout.self).baseAddress else { return -1 }
            return UCKeyTranslate(base, keyCode, UInt16(kUCKeyActionDown), 0, UInt32(LMGetKbdType()), OptionBits(kUCKeyTranslateNoDeadKeysBit),
                                  &deadKeys, characters.count, &length, &characters)
        }
        return status == noErr && length > 0 ? String(utf16CodeUnits: characters, count: length) : nil
    }
}
