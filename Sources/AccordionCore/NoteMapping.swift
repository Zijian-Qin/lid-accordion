import Foundation

// MARK: - Reed registers

public enum RegisterID: Int, CaseIterable, Sendable {
    case musette = 0
    case clarinet = 1
    case bandoneon = 2
    case bassoon = 3
}

public struct ReedSpec: Sendable {
    /// Frequency multiplier relative to the played note (0.5 = octave below, 2 = octave above).
    public let harmonic: Double
    /// Detuning in cents. Opposing detunings create the accordion's musette shimmer.
    public let cents: Double
    public let gain: Double

    public init(harmonic: Double, cents: Double, gain: Double) {
        self.harmonic = harmonic
        self.cents = cents
        self.gain = gain
    }
}

public struct AccordionRegister: Identifiable, Sendable {
    public let id: RegisterID
    public let name: String
    public let frenchName: String
    public let tagline: String
    public let reeds: [ReedSpec]
    public let brightness: Double
    public let level: Double
}

public enum Registers {
    public static let all: [AccordionRegister] = [
        AccordionRegister(
            id: .musette,
            name: "缪塞特",
            frenchName: "MUSETTE",
            tagline: "三片簧片，法式摇曳",
            reeds: [
                ReedSpec(harmonic: 1.0, cents: -13, gain: 0.34),
                ReedSpec(harmonic: 1.0, cents: 0, gain: 0.38),
                ReedSpec(harmonic: 1.0, cents: 13, gain: 0.34),
                ReedSpec(harmonic: 2.0, cents: 4, gain: 0.13),
            ],
            brightness: 1.0,
            level: 1.0
        ),
        AccordionRegister(
            id: .clarinet,
            name: "单簧管",
            frenchName: "CLARINET",
            tagline: "单片簧片，清澈通透",
            reeds: [
                ReedSpec(harmonic: 1.0, cents: 0, gain: 0.92),
                ReedSpec(harmonic: 2.0, cents: 0, gain: 0.08),
            ],
            brightness: 1.25,
            level: 0.68
        ),
        AccordionRegister(
            id: .bandoneon,
            name: "班多钮",
            frenchName: "BANDONEON",
            tagline: "双簧微差，探戈低语",
            reeds: [
                ReedSpec(harmonic: 1.0, cents: -7, gain: 0.45),
                ReedSpec(harmonic: 1.0, cents: 7, gain: 0.45),
                ReedSpec(harmonic: 0.5, cents: 0, gain: 0.18),
                ReedSpec(harmonic: 2.0, cents: 0, gain: 0.10),
            ],
            brightness: 0.88,
            level: 0.98
        ),
        AccordionRegister(
            id: .bassoon,
            name: "巴松",
            frenchName: "BASSOON",
            tagline: "低八度，浑厚温暖",
            reeds: [
                ReedSpec(harmonic: 0.5, cents: 0, gain: 0.62),
                ReedSpec(harmonic: 1.0, cents: 0, gain: 0.28),
                ReedSpec(harmonic: 2.0, cents: 0, gain: 0.06),
            ],
            brightness: 0.58,
            level: 1.02
        ),
    ]

    public static func register(_ id: RegisterID) -> AccordionRegister {
        all[id.rawValue]
    }
}

// MARK: - Computer keyboard -> piano keys

/// One physical piano key, mapped to a physical Mac key code (layout independent).
public struct PianoNote: Identifiable, Hashable, Sendable {
    public let id: Int
    public let semitone: Int
    public let isBlack: Bool
    public let keyLabel: String
    public let keyCode: UInt16
    public let letter: String
    public let accidental: String
    public let solfege: String

    public static let baseMIDI = 60 // C4

    public func midi(shift: Int) -> Int {
        Self.baseMIDI + shift * 12 + semitone
    }

    public func name(shift: Int) -> String {
        let m = midi(shift: shift)
        return "\(letter)\(accidental)\(m / 12 - 1)"
    }

    public var plainName: String {
        "\(letter)\(accidental)\(Self.baseMIDI / 12 - 1 + (semitone >= 12 ? 1 : 0))"
    }

    public static let all: [PianoNote] = [
        PianoNote(id: 0, semitone: 0, isBlack: false, keyLabel: "A", keyCode: 0, letter: "C", accidental: "", solfege: "do"),
        PianoNote(id: 1, semitone: 1, isBlack: true, keyLabel: "W", keyCode: 13, letter: "C", accidental: "♯", solfege: ""),
        PianoNote(id: 2, semitone: 2, isBlack: false, keyLabel: "S", keyCode: 1, letter: "D", accidental: "", solfege: "re"),
        PianoNote(id: 3, semitone: 3, isBlack: true, keyLabel: "E", keyCode: 14, letter: "D", accidental: "♯", solfege: ""),
        PianoNote(id: 4, semitone: 4, isBlack: false, keyLabel: "D", keyCode: 2, letter: "E", accidental: "", solfege: "mi"),
        PianoNote(id: 5, semitone: 5, isBlack: false, keyLabel: "F", keyCode: 3, letter: "F", accidental: "", solfege: "fa"),
        PianoNote(id: 6, semitone: 6, isBlack: true, keyLabel: "T", keyCode: 17, letter: "F", accidental: "♯", solfege: ""),
        PianoNote(id: 7, semitone: 7, isBlack: false, keyLabel: "G", keyCode: 5, letter: "G", accidental: "", solfege: "sol"),
        PianoNote(id: 8, semitone: 8, isBlack: true, keyLabel: "Y", keyCode: 16, letter: "G", accidental: "♯", solfege: ""),
        PianoNote(id: 9, semitone: 9, isBlack: false, keyLabel: "H", keyCode: 4, letter: "A", accidental: "", solfege: "la"),
        PianoNote(id: 10, semitone: 10, isBlack: true, keyLabel: "U", keyCode: 32, letter: "A", accidental: "♯", solfege: ""),
        PianoNote(id: 11, semitone: 11, isBlack: false, keyLabel: "J", keyCode: 38, letter: "B", accidental: "", solfege: "si"),
        PianoNote(id: 12, semitone: 12, isBlack: false, keyLabel: "K", keyCode: 40, letter: "C", accidental: "", solfege: "do"),
        PianoNote(id: 13, semitone: 13, isBlack: true, keyLabel: "O", keyCode: 31, letter: "C", accidental: "♯", solfege: ""),
        PianoNote(id: 14, semitone: 14, isBlack: false, keyLabel: "L", keyCode: 37, letter: "D", accidental: "", solfege: "re"),
        PianoNote(id: 15, semitone: 15, isBlack: true, keyLabel: "P", keyCode: 35, letter: "D", accidental: "♯", solfege: ""),
        PianoNote(id: 16, semitone: 16, isBlack: false, keyLabel: ";", keyCode: 41, letter: "E", accidental: "", solfege: "mi"),
        PianoNote(id: 17, semitone: 17, isBlack: false, keyLabel: "'", keyCode: 39, letter: "F", accidental: "", solfege: "fa"),
    ]

    public static let whiteNotes: [PianoNote] = all.filter { !$0.isBlack }
    public static let blackNotes: [PianoNote] = all.filter { $0.isBlack }

    public static let byKeyCode: [UInt16: PianoNote] = {
        Dictionary(uniqueKeysWithValues: all.map { ($0.keyCode, $0) })
    }()

    public static func rangeLabel(shift: Int) -> String {
        "\(all.first!.name(shift: shift)) – \(all.last!.name(shift: shift))"
    }

    public static func displayName(midi: Int) -> String {
        let names = ["C", "C♯", "D", "D♯", "E", "F", "F♯", "G", "G♯", "A", "A♯", "B"]
        let pc = ((midi % 12) + 12) % 12
        return "\(names[pc])\(midi / 12 - 1)"
    }
}

// MARK: - Fixed shortcut key codes (ANSI physical positions)

public enum ShortcutKey {
    public static let registerKeys: [UInt16] = [18, 19, 20, 21] // 1, 2, 3, 4
    public static let octaveDown: UInt16 = 6 // Z
    public static let octaveUp: UInt16 = 7 // X
    public static let escape: UInt16 = 53
    public static let arrowLeft: UInt16 = 123
    public static let arrowRight: UInt16 = 124
    public static let arrowDown: UInt16 = 125
    public static let arrowUp: UInt16 = 126

    public static let arrowKeys: Set<UInt16> = [
        arrowLeft, arrowRight, arrowDown, arrowUp,
    ]

    public static func isSimulationKey(_ code: UInt16) -> Bool {
        code == arrowLeft || code == arrowRight || code == arrowDown || code == arrowUp
    }
}
