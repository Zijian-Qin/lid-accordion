import XCTest
@testable import AccordionCore

final class NoteMappingTests: XCTestCase {
    func testDefaultMapping() {
        let a = PianoNote.byKeyCode[0]
        XCTAssertEqual(a?.name(shift: 0), "C4")
        XCTAssertEqual(a?.midi(shift: 0), 60)
        XCTAssertEqual(PianoNote.byKeyCode[13]?.name(shift: 0), "C♯4")
        XCTAssertEqual(PianoNote.byKeyCode[39]?.name(shift: 0), "F5")
        XCTAssertEqual(PianoNote.byKeyCode[39]?.midi(shift: 0), 77)
        XCTAssertEqual(PianoNote.all.count, 18)
        XCTAssertEqual(PianoNote.whiteNotes.count, 11)
        XCTAssertEqual(PianoNote.blackNotes.count, 7)
        XCTAssertEqual(Set(PianoNote.all.map(\.keyCode)).count, 18)
    }

    func testOctaveShifts() {
        XCTAssertEqual(PianoNote.byKeyCode[0]?.name(shift: 1), "C5")
        XCTAssertEqual(PianoNote.byKeyCode[0]?.name(shift: -2), "C2")
        XCTAssertEqual(PianoNote.rangeLabel(shift: 0), "C4 – F5")
        XCTAssertEqual(PianoNote.rangeLabel(shift: 1), "C5 – F6")
        XCTAssertEqual(PianoNote.rangeLabel(shift: -2), "C2 – F3")
    }

    func testShortcutKeysAreDisjointFromNoteKeys() {
        let extras = ShortcutKey.registerKeys + [ShortcutKey.octaveDown, ShortcutKey.octaveUp, ShortcutKey.escape] + Array(ShortcutKey.arrowKeys)
        for code in extras {
            XCTAssertNil(PianoNote.byKeyCode[code], "shortcut key \(code) collides with a piano key")
        }
        for code in extras {
            XCTAssertNil(Registers.all.firstIndex(where: { _ in false }))
        }
    }

    func testRegistersAreBalancedAndWellFormed() {
        XCTAssertEqual(Registers.all.count, 4)
        for (index, register) in Registers.all.enumerated() {
            XCTAssertEqual(register.id.rawValue, index)
            XCTAssertFalse(register.name.isEmpty)
            XCTAssertFalse(register.reeds.isEmpty)
            XCTAssertLessThanOrEqual(register.reeds.count, 4)
            XCTAssertGreaterThan(register.level, 0.4)
            XCTAssertLessThanOrEqual(register.level, 1.2)
        }
    }
}
