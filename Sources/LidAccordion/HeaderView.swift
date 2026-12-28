import SwiftUI
import AccordionCore

struct HeaderView: View {
    @EnvironmentObject private var model: AppModel

    var body: some View {
        HStack(spacing: 11) {
            BrandMark()
                .frame(width: 28, height: 28)

            Text("手风琴")
                .font(FontBook.display(21, weight: .semibold))
                .tracking(1.0)
                .foregroundStyle(Palette.ink)

            Spacer(minLength: 12)

            HStack(spacing: 8) {
                HeaderIconButton(
                    icon: "arrow.left.arrow.right",
                    selected: model.simulateMode,
                    help: model.isSensorConnected
                        ? "模拟风箱：用 ← / → 推拉"
                        : "未检测到铰链，已启用模拟风箱（← / →）"
                ) {
                    model.toggleSimulate()
                }
                .accessibilityLabel("模拟风箱")

                HeaderIconButton(
                    icon: model.demoActive ? "stop.fill" : "play.fill",
                    selected: model.demoActive,
                    help: model.demoActive ? "停止自动演示" : "自动演示《风箱圆舞曲》"
                ) {
                    model.toggleDemo()
                }
                .accessibilityLabel(model.demoActive ? "停止演示" : "自动演示")
            }
        }
        .frame(height: 42)
        .overlay(alignment: .bottom) {
            Rectangle()
                .fill(Palette.hairline)
                .frame(height: 1)
        }
    }
}

/// A small, flat black tile with a white geometric accordion mark.
struct BrandMark: View {
    var body: some View {
        Canvas { context, size in
            let side = min(size.width, size.height)
            let tile = CGRect(x: 0, y: 0, width: side, height: side)
            context.fill(
                Path(roundedRect: tile, cornerRadius: side * 0.28, style: .continuous),
                with: .color(Palette.ink)
            )

            let unit = side / 28.0
            let panelTop = 7.0 * unit
            let panelHeight = 14.0 * unit
            let panelWidth = 4.6 * unit

            // Left and right boards.
            context.fill(
                Path(roundedRect: CGRect(x: 5.0 * unit, y: panelTop, width: panelWidth, height: panelHeight), cornerRadius: 1.5 * unit, style: .continuous),
                with: .color(.white)
            )
            context.fill(
                Path(roundedRect: CGRect(x: 18.4 * unit, y: panelTop, width: panelWidth, height: panelHeight), cornerRadius: 1.5 * unit, style: .continuous),
                with: .color(.white)
            )

            // Three crisp bellows folds.
            for index in 0..<4 {
                let x = (10.2 + Double(index) * 2.0) * unit
                let inset = index % 2 == 0 ? 1.4 * unit : 0.0
                context.fill(
                    Path(CGRect(x: x, y: panelTop + 2.0 * unit + inset, width: 1.15 * unit, height: panelHeight - 4.0 * unit - inset * 2)),
                    with: .color(index % 2 == 0 ? .white : Color.white.opacity(0.62))
                )
            }
        }
    }
}

struct HeaderIconButton: View {
    let icon: String
    let selected: Bool
    let help: String
    let action: () -> Void

    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            Image(systemName: icon)
                .font(.system(size: 12.5, weight: .semibold))
                .foregroundStyle(selected ? Color.white : Palette.ink)
                .frame(width: 34, height: 34)
                .background(
                    RoundedRectangle(cornerRadius: 9, style: .continuous)
                        .fill(selected ? Palette.ink : (hovering ? Palette.keyHover : Color.white))
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 9, style: .continuous)
                        .strokeBorder(selected ? Palette.ink : Palette.hairline, lineWidth: 1)
                )
                .contentShape(RoundedRectangle(cornerRadius: 9, style: .continuous))
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .help(help)
        .animation(.easeOut(duration: 0.12), value: selected)
        .animation(.easeOut(duration: 0.12), value: hovering)
    }
}
