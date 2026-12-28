import SwiftUI

struct ContentView: View {
    @EnvironmentObject private var model: AppModel

    var body: some View {
        VStack(spacing: 0) {
            HeaderView()

            StageView()
                .padding(.top, 22)

            KeyboardCardView()
                .padding(.top, 22)

            Spacer(minLength: 0)
        }
        .padding(.horizontal, 36)
        .padding(.top, 16)
        .padding(.bottom, 24)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .background(Palette.background.ignoresSafeArea())
        .frame(minWidth: 1000, minHeight: 738)
        .background(WindowConfigurator())
        .background(KeyEventMonitor(model: model).frame(width: 0, height: 0))
        .onAppear {
            model.start()
            DebugHarness.beginIfRequested(model: model)
        }
        .onDisappear {
            model.stop()
        }
    }
}
