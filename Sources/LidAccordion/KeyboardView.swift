import AccordionCore
import SwiftUI

struct KeyboardCardView: View {
    var body: some View {
        VStack(spacing: 14) {
            HStack(alignment: .center, spacing: 12) {
                RegisterPicker()
                Spacer(minLength: 12)
                OctaveStepper()
            }
            .frame(height: 32)

            MonoKeyboardView()
                .frame(height: 186)
        }
    }
}

// MARK: - Sound register selector

private struct RegisterPicker: View {
    @EnvironmentObject private var model: AppModel

    var body: some View {
        HStack(spacing: 4) {
            ForEach(Array(Registers.all.enumerated()), id: \.element.id) { index, register in
                let selected = model.registerID == register.id
                Button {
                    model.chooseRegister(register.id)
                } label: {
                    HStack(spacing: 5) {
                        Text("\(index + 1)")
                            .font(FontBook.mono(9.5, weight: .semibold))
                            .foregroundStyle(selected ? Palette.white.opacity(0.58) : Palette.inkMuted)
                        Text(register.name)
                            .font(FontBook.body(12, weight: .semibold))
                            .foregroundStyle(selected ? Palette.white : Palette.inkSoft)
                    }
                    .padding(.horizontal, 11)
                    .frame(height: 32)
                    .background(
                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                            .fill(selected ? Palette.ink : Color.clear)
                    )
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help("\(register.frenchName) · \(register.tagline)（快捷键 \(index + 1)）")
            }
        }
    }
}

// MARK: - Octave stepper

private struct OctaveStepper: View {
    @EnvironmentObject private var model: AppModel

    var body: some View {
        HStack(spacing: 8) {
            stepButton(
                icon: "minus",
                enabled: model.octaveShift > AppModel.minOctaveShift,
                accessibilityName: "降低八度"
            ) {
                model.stepOctave(-1)
            }
            .help("降低八度（Z）")

            Text(model.octaveRangeLabel)
                .font(FontBook.mono(12.5, weight: .medium))
                .foregroundStyle(Palette.ink)
                .monospacedDigit()
                .frame(minWidth: 72, alignment: .center)

            stepButton(
                icon: "plus",
                enabled: model.octaveShift < AppModel.maxOctaveShift,
                accessibilityName: "升高八度"
            ) {
                model.stepOctave(1)
            }
            .help("升高八度（X）")
        }
    }

    private func stepButton(
        icon: String,
        enabled: Bool,
        accessibilityName: String,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            Image(systemName: icon)
                .font(.system(size: 9.5, weight: .bold))
                .foregroundStyle(enabled ? Palette.ink : Palette.inkFaint)
                .frame(width: 28, height: 28)
                .background(
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .fill(Color.white)
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .strokeBorder(Palette.hairline, lineWidth: 1)
                )
                .contentShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
        }
        .buttonStyle(.plain)
        .disabled(!enabled)
        .accessibilityLabel(accessibilityName)
    }
}

// MARK: - Black & white piano keyboard

private struct MonoKeyboardView: View {
    @EnvironmentObject private var model: AppModel

    var body: some View {
        GeometryReader { proxy in
            let totalWidth = proxy.size.width
            let height = proxy.size.height
            let whiteCount = PianoNote.whiteNotes.count
            let whiteWidth = totalWidth / CGFloat(whiteCount)
            let blackWidth = whiteWidth * 0.58
            let blackHeight = height * 0.61
            let shift = model.octaveShift
            let held = model.heldNotes
            let outer = RoundedRectangle(cornerRadius: 10, style: .continuous)

            ZStack(alignment: .topLeading) {
                Color.white

                ForEach(Array(PianoNote.whiteNotes.enumerated()), id: \.element.id) { index, note in
                    let midi = note.midi(shift: shift)
                    MonoPianoKeyView(
                        note: note,
                        midi: midi,
                        shift: shift,
                        isBlack: false,
                        isPressed: held.contains(midi),
                        width: whiteWidth,
                        height: height,
                        showsRightLine: index < whiteCount - 1
                    )
                    .offset(x: CGFloat(index) * whiteWidth, y: 0)
                    .zIndex(1)
                }

                ForEach(PianoNote.blackNotes) { note in
                    let midi = note.midi(shift: shift)
                    let boundary = PianoNote.whiteNotes.filter { $0.semitone < note.semitone }.count
                    let x = CGFloat(boundary) * whiteWidth - blackWidth * 0.5
                    MonoPianoKeyView(
                        note: note,
                        midi: midi,
                        shift: shift,
                        isBlack: true,
                        isPressed: held.contains(midi),
                        width: blackWidth,
                        height: blackHeight,
                        showsRightLine: false
                    )
                    .offset(x: x, y: 0)
                    .zIndex(2)
                }
            }
            .frame(width: totalWidth, height: height)
            .clipShape(outer)
            .overlay(outer.strokeBorder(Palette.ink, lineWidth: 1.2))
        }
    }
}

private struct MonoPianoKeyView: View {
    let note: PianoNote
    let midi: Int
    let shift: Int
    let isBlack: Bool
    let isPressed: Bool
    let width: CGFloat
    let height: CGFloat
    let showsRightLine: Bool

    @EnvironmentObject private var model: AppModel
    @GestureState private var pressing = false
    @State private var hovering = false

    private var active: Bool { isPressed || pressing }

    private var keyShape: AnyShape {
        if isBlack {
            return AnyShape(
                UnevenRoundedRectangle(
                    topLeadingRadius: 0,
                    bottomLeadingRadius: 5,
                    bottomTrailingRadius: 5,
                    topTrailingRadius: 0,
                    style: .continuous
                )
            )
        }
        return AnyShape(Rectangle())
    }

    var body: some View {
        ZStack(alignment: .bottom) {
            fillColor

            if !isBlack && showsRightLine {
                HStack(spacing: 0) {
                    Spacer(minLength: 0)
                    Rectangle()
                        .fill(Palette.ink)
                        .frame(width: 1)
                }
            }

            if isBlack {
                Text(note.keyLabel)
                    .font(FontBook.body(13, weight: .semibold))
                    .foregroundStyle(Palette.white)
                    .padding(.bottom, 10)
                    .frame(maxWidth: .infinity)
            } else {
                VStack(spacing: 1) {
                    Text(note.name(shift: shift))
                        .font(FontBook.mono(9.5, weight: .medium))
                        .foregroundStyle(active ? Palette.inkSoft : Palette.inkMuted)
                        .lineLimit(1)
                        .minimumScaleFactor(0.75)
                    Text(note.keyLabel)
                        .font(FontBook.body(17, weight: .semibold))
                        .foregroundStyle(Palette.ink)
                        .lineLimit(1)
                }
                .padding(.bottom, 12)
                .frame(maxWidth: .infinity)
            }
        }
        .frame(width: width, height: height)
        .clipShape(keyShape)
        .contentShape(keyShape)
        .gesture(
            DragGesture(minimumDistance: 0)
                .updating($pressing) { _, state, _ in
                    state = true
                }
        )
        .onChange(of: pressing) { _, down in
            if down {
                model.pointerDown(midi: midi)
            } else {
                model.pointerUp(midi: midi)
            }
        }
        .onDisappear {
            if pressing {
                model.pointerUp(midi: midi)
            }
        }
        .onHover { hovering = $0 }
        .animation(.easeOut(duration: 0.08), value: active)
        .animation(.easeOut(duration: 0.12), value: hovering)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(note.name(shift: shift)) 琴键，键盘 \(note.keyLabel)")
        .accessibilityAddTraits(.isButton)
        .help("\(note.name(shift: shift)) · 键盘 \(note.keyLabel)")
    }

    private var fillColor: Color {
        if isBlack {
            if active { return Palette.keyPressedBlack }
            return hovering ? Palette.keyBlackHover : Palette.ink
        }
        if active { return Palette.keyActiveWhite }
        return hovering ? Palette.keyHover : Palette.keyWhite
    }
}
