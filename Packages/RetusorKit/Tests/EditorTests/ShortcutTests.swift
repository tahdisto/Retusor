import AppKit
import Testing
@testable import Editor

@MainActor @Suite struct ShortcutTests {
    private func pressed(_ typed: String, code: UInt16, _ modifiers: NSEvent.ModifierFlags = [], type: NSEvent.EventType = .keyDown) throws -> CanvasKey? {
        CanvasKey(try key(typed, code: code, modifiers, type: type))
    }

    private func key(_ typed: String, code: UInt16, _ modifiers: NSEvent.ModifierFlags = [], type: NSEvent.EventType = .keyDown) throws -> NSEvent {
        try #require(NSEvent.keyEvent(with: type, location: .zero, modifierFlags: modifiers, timestamp: 0, windowNumber: 0, context: nil,
                                      characters: typed, charactersIgnoringModifiers: typed, isARepeat: false, keyCode: code))
    }

    @Test func plainKeysAreCommands() throws {
        #expect(try pressed("f", code: 3) == .photoOnly)
        #expect(try pressed("r", code: 15) == .crop)
        #expect(try pressed("\\", code: 42) == .original)
        #expect(try pressed("\\", code: 42, type: .keyUp) == .original)
        #expect(try pressed(" ", code: 49) == .hand)
        #expect(try pressed("\r", code: 36) == .finish)
        #expect(try pressed("\u{1b}", code: 53) == .cancel)
        #expect(try pressed("q", code: 12) == .retouch && pressed("h", code: 4) == .marks && pressed("w", code: 13) == nil)
        #expect(try pressed("m", code: 46) == .masks && pressed("o", code: 31) == .wash && pressed("x", code: 7) == .eraser && pressed("x", code: 7, .command) == nil)
        #expect(try pressed("[", code: 33) == .smaller && pressed("]", code: 30) == .larger && pressed("{", code: 33, .shift) == .softer && pressed("}", code: 30, .shift) == .harder)
        // From one stroke to the next, as ⌥ with an arrow goes from word to word.
        #expect(try pressed("\u{F702}", code: 123, [.option, .function, .numericPad]) == .previousStroke && pressed("\u{F703}", code: 124, .option) == .nextStroke)
        #expect(try pressed("\u{F702}", code: 123, [.option, .command]) == nil && pressed("\u{F702}", code: 123) == .previous)
        #expect(try pressed("[", code: 33, .command) == nil && pressed("]", code: 30, .option) == nil)
        // On a Russian, a German and a French keyboard.
        #expect(try pressed("х", code: 33) == .smaller && pressed("+", code: 30) == .larger && pressed("", code: 33) == .smaller)
        #expect(try pressed("\u{7F}", code: 51) == .delete && pressed("\u{F728}", code: 117, .function) == .delete && pressed("\u{7F}", code: 51, .command) == nil)
    }

    /// By the key, as it types nothing on any layout. Such keys always come with the function flag.
    @Test func arrowsStep() throws {
        #expect(try pressed("\u{F702}", code: 123, [.function, .numericPad]) == .previous)
        #expect(try pressed("\u{F703}", code: 124, [.function, .numericPad]) == .next)
        #expect(try pressed("\u{F702}", code: 123, [.function, .numericPad, .command]) == nil)
        #expect(try pressed("\u{F700}", code: 126, [.function, .numericPad]) == nil)
    }

    /// Caps Lock is on by accident; the others belong to menus.
    @Test func modifiersMakeItAnotherKey() throws {
        #expect(try pressed("f", code: 3, .command) == nil)
        #expect(try pressed("f", code: 3, .option) == nil)
        #expect(try pressed("f", code: 3, .control) == nil)
        #expect(try pressed("F", code: 3, .capsLock) == .photoOnly)
    }

    /// A key that types a non-Latin letter (here Russian а and к) reads as the Latin letter of the same key, so the
    /// commands work on any layout.
    @Test func nonLatinLayoutsReachTheSameKeys() throws {
        try #require(CanvasKey.latinCharacter(for: 3) == "f", "needs a QWERTY layout among the Mac's keyboards")
        #expect(try pressed("а", code: 3) == .photoOnly)
        #expect(try pressed("к", code: 15) == .crop)
        #expect(try pressed("ё", code: 42) == .original)
    }

    /// A dead key types nothing.
    @Test func aKeyWithNoCharactersIsNotACommand() throws {
        #expect(try pressed("", code: 24) == nil)
    }

    /// Held keys have to be let go of, whatever else is held by then.
    @Test func aHeldKeyIsReleasedUnderAnyModifier() throws {
        for (characters, code, key) in [("\\", UInt16(42), CanvasKey.original), (" ", 49, .hand)] {
            let event = try #require(NSEvent.keyEvent(with: .keyUp, location: .zero, modifierFlags: [.command, .option], timestamp: 0, windowNumber: 0, context: nil,
                                                      characters: characters, charactersIgnoringModifiers: characters, isARepeat: false, keyCode: code))
            #expect(CanvasKey(event) == key)
        }
    }
}
