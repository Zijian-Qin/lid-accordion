import AccordionCore
import SwiftUI

/// The black performance panel: one large angle readout, a quiet pressure meter,
/// and a flat black-and-white accordion whose bellows follow the lid.
struct StageView: View {
    @EnvironmentObject private var model: AppModel

    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 24, style: .continuous)
                .fill(Palette.panel)

            MonoAccordionCanvas(angle: model.displayAngle)
                .allowsHitTesting(false)

            VStack(spacing: 0) {
                HStack(alignment: .top, spacing: 16) {
                    angleReadout
                    Spacer(minLength: 8)
                    statusCluster
                        .padding(.top, 7)
                }

                Spacer(minLength: 0)

                if let hint = model.sceneHint {
                    Text(hint)
                        .font(FontBook.body(11.5, weight: .medium))
                        .tracking(0.2)
                        .foregroundStyle(Palette.panelTextMuted)
                        .lineLimit(1)
                        .transition(.opacity)
                }
            }
            .padding(.horizontal, 26)
            .padding(.top, 14)
            .padding(.bottom, 15)
            .animation(.easeInOut(duration: 0.18), value: model.sceneHint)

            if model.demoActive {
                VStack {
                    Spacer()
                    GeometryReader { proxy in
                        ZStack(alignment: .leading) {
                            Rectangle().fill(Palette.panelSoft)
                            Rectangle().fill(Palette.white.opacity(0.75))
                                .frame(width: max(2, proxy.size.width * model.demoProgress))
                        }
                    }
                    .frame(height: 2)
                    .padding(.horizontal, 26)
                    .padding(.bottom, 8)
                }
                .allowsHitTesting(false)
            }
        }
        .frame(height: 340)
        .clipShape(RoundedRectangle(cornerRadius: 24, style: .continuous))
    }

    private var angleReadout: some View {
        HStack(alignment: .firstTextBaseline, spacing: 2) {
            Text(String(format: "%.1f", model.angle))
                .font(FontBook.numeral(68))
                .foregroundStyle(Palette.white)
                .monospacedDigit()
            Text("°")
                .font(.system(size: 28, weight: .thin))
                .foregroundStyle(Palette.white.opacity(0.68))
                .padding(.leading, 1)
        }
        .lineLimit(1)
        .minimumScaleFactor(0.75)
        .help("MacBook 铰链角度")
    }

    private var statusCluster: some View {
        HStack(spacing: 12) {
            HStack(spacing: 6) {
                modeDot
                Text(model.modeLabel)
                    .font(FontBook.body(10.5, weight: .semibold))
                    .tracking(1.4)
                    .foregroundStyle(Palette.white.opacity(0.68))
            }

            Image(systemName: arrowIcon)
                .font(.system(size: 11.5, weight: .semibold))
                .foregroundStyle(arrowColor)
                .frame(width: 16, height: 16)

            PressureBars(value: model.pressure)
        }
        .help("风压与风箱方向")
    }

    @ViewBuilder
    private var modeDot: some View {
        if model.modeLabel == "模拟" {
            Circle()
                .strokeBorder(Palette.white.opacity(0.8), lineWidth: 1.2)
                .frame(width: 6, height: 6)
        } else {
            Circle()
                .fill(model.modeLabel == "连接中" ? Palette.panelTextMuted : Palette.white)
                .frame(width: 5, height: 5)
        }
    }

    private var arrowIcon: String {
        if model.pressure > 0.025 {
            return model.direction >= 0 ? "arrow.right" : "arrow.left"
        }
        return "wind"
    }

    private var arrowColor: Color {
        model.pressure > 0.025 ? Palette.white : Color(hex: 0x5E5E5E)
    }
}

private struct PressureBars: View {
    let value: Double

    var body: some View {
        HStack(alignment: .bottom, spacing: 4) {
            ForEach(0..<14, id: \.self) { index in
                let threshold = (Double(index) + 0.5) / 14.0
                let lit = value >= threshold
                let height = CGFloat(5.0 + Double(index) * 1.05)
                Capsule()
                    .fill(lit ? Palette.white : Color(hex: 0x333333))
                    .frame(width: 3, height: height)
            }
        }
    }
}

// MARK: - Flat monochrome accordion

private struct AccordionLayout {
    let w: CGFloat
    let h: CGFloat
    let cx: CGFloat
    let cy: CGFloat
    let endW: CGFloat
    let endH: CGFloat
    let bellowsH: CGFloat
    let bellowsW: CGFloat
    let leftX: CGFloat
    let bellowsX0: CGFloat
    let bellowsX1: CGFloat

    init(size: CGSize, angle: Double) {
        w = size.width
        h = size.height
        cx = w * 0.5
        cy = h * 0.61
        endW = min(138, max(106, w * 0.12))
        endH = min(196, max(174, h * 0.575))
        bellowsH = endH * 0.80
        let maxBellows = min(430, max(250, w * 0.385))
        let minBellows = max(86, maxBellows * 0.28)
        let normalized = min(1.0, max(0.0, (angle - 28.0) / 107.0))
        let eased = normalized * normalized * (3.0 - 2.0 * normalized)
        bellowsW = minBellows + (maxBellows - minBellows) * CGFloat(eased)
        leftX = cx - (endW * 2 + bellowsW) * 0.5
        bellowsX0 = leftX + endW + 3
        bellowsX1 = leftX + endW + bellowsW - 3
    }
}

private struct MonoAccordionCanvas: View {
    let angle: Double

    var body: some View {
        Canvas { context, size in
            let layout = AccordionLayout(size: size, angle: angle)
            drawBellows(&context, layout: layout)
            drawLeftBoard(&context, layout: layout)
            drawRightBoard(&context, layout: layout)
        }
    }

    private func drawBellows(_ context: inout GraphicsContext, layout g: AccordionLayout) {
        let top = g.cy - g.bellowsH * 0.5
        let bottom = g.cy + g.bellowsH * 0.5
        let foldCount = 8
        let foldWidth = (g.bellowsX1 - g.bellowsX0) / CGFloat(foldCount)

        // Two thin white rules frame the folds without adding ornament.
        var topRule = Path()
        topRule.move(to: CGPoint(x: g.bellowsX0, y: top))
        topRule.addLine(to: CGPoint(x: g.bellowsX1, y: top))
        var bottomRule = Path()
        bottomRule.move(to: CGPoint(x: g.bellowsX0, y: bottom))
        bottomRule.addLine(to: CGPoint(x: g.bellowsX1, y: bottom))
        context.stroke(topRule, with: .color(Palette.white.opacity(0.85)), lineWidth: 1.5)
        context.stroke(bottomRule, with: .color(Palette.white.opacity(0.85)), lineWidth: 1.5)

        for index in 0..<foldCount {
            let x0 = g.bellowsX0 + CGFloat(index) * foldWidth
            let rect = CGRect(x: x0, y: top, width: foldWidth, height: bottom - top)
            let fill = index % 2 == 0 ? Palette.white : Palette.foldGray
            context.fill(Path(rect), with: .color(fill))

            if index > 0 {
                var crease = Path()
                crease.move(to: CGPoint(x: x0, y: top))
                crease.addLine(to: CGPoint(x: x0, y: bottom))
                context.stroke(crease, with: .color(Palette.panel), lineWidth: 1.6)
            }
        }
    }

    private func drawLeftBoard(_ context: inout GraphicsContext, layout g: AccordionLayout) {
        let rect = CGRect(x: g.leftX, y: g.cy - g.endH * 0.5, width: g.endW, height: g.endH)
        let panel = Path(roundedRect: rect, cornerRadius: 16, style: .continuous)
        context.fill(panel, with: .color(Palette.white))

        let rows = 4
        let columns = 3
        let rowGap = rect.height * 0.155
        let colGap = rect.width * 0.235
        let centerY = rect.midY
        let centerX = rect.midX
        let radius = rect.width * 0.050

        for row in 0..<rows {
            for column in 0..<columns {
                let center = CGPoint(
                    x: centerX + CGFloat(column - 1) * colGap,
                    y: centerY + CGFloat(row - 2) * rowGap + rowGap * 0.5
                )
                let circle = Path(
                    ellipseIn: CGRect(
                        x: center.x - radius,
                        y: center.y - radius,
                        width: radius * 2,
                        height: radius * 2
                    )
                )
                let hollow = (row == 1 && column == 1) || (row == 2 && column != 1)
                if hollow {
                    context.stroke(circle, with: .color(Palette.ink), lineWidth: 1.7)
                } else {
                    context.fill(circle, with: .color(Palette.ink))
                }
            }
        }
    }

    private func drawRightBoard(_ context: inout GraphicsContext, layout g: AccordionLayout) {
        let rect = CGRect(
            x: g.bellowsX1 + 3,
            y: g.cy - g.endH * 0.5,
            width: g.endW,
            height: g.endH
        )
        let panel = Path(roundedRect: rect, cornerRadius: 16, style: .continuous)
        context.fill(panel, with: .color(Palette.white))

        let center = CGPoint(x: rect.midX, y: rect.midY)
        let radius = rect.width * 0.31
        let disc = Path(ellipseIn: CGRect(x: center.x - radius, y: center.y - radius, width: radius * 2, height: radius * 2))
        context.fill(disc, with: .color(Palette.ink))

        // Minimal white grille: spokes, one ring and a centre pin.
        for index in 0..<10 {
            let a = CGFloat(index) * .pi * 2 / 10
            var spoke = Path()
            spoke.move(to: CGPoint(x: center.x + cos(a) * radius * 0.20, y: center.y + sin(a) * radius * 0.20))
            spoke.addLine(to: CGPoint(x: center.x + cos(a) * radius * 0.82, y: center.y + sin(a) * radius * 0.82))
            context.stroke(spoke, with: .color(Palette.white.opacity(0.9)), lineWidth: 1.5)
        }

        let ringRadius = radius * 0.58
        let ringRect = CGRect(x: center.x - ringRadius, y: center.y - ringRadius, width: ringRadius * 2, height: ringRadius * 2)
        context.stroke(Path(ellipseIn: ringRect), with: .color(Palette.white.opacity(0.9)), lineWidth: 1.4)

        let pinRadius = radius * 0.12
        let pinRect = CGRect(x: center.x - pinRadius, y: center.y - pinRadius, width: pinRadius * 2, height: pinRadius * 2)
        context.fill(Path(ellipseIn: pinRect), with: .color(Palette.white))
    }
}
