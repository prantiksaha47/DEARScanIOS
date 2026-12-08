import SwiftUI

struct ContentView: View {
    @EnvironmentObject private var store: AppStore

    var body: some View {
        ZStack {
            TabView {
                CodesListView()
                    .tabItem {
                        Label("Stockist", systemImage: "folder.fill")
                    }

                QuickScanView()
                    .tabItem {
                        Label("Scan", systemImage: "camera.viewfinder")
                    }

                StockView()
                    .tabItem {
                        Label("Stock", systemImage: "doc.text.magnifyingglass")
                    }

                SettingsView()
                    .tabItem {
                        Label("Settings", systemImage: "gearshape.fill")
                    }
            }
            .tint(AppTheme.accent)

            if store.isParsing {
                ZStack {
                    Color.black.opacity(0.45).ignoresSafeArea()
                    VStack(spacing: 14) {
                        ProgressView()
                            .scaleEffect(1.25)
                            .tint(AppTheme.accent)
                        Text(store.parsingStatusText)
                            .font(.subheadline.weight(.semibold))
                            .multilineTextAlignment(.center)
                    }
                    .padding(.horizontal, 28)
                    .padding(.vertical, 22)
                    .background(.regularMaterial)
                    .clipShape(RoundedRectangle(cornerRadius: 20, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: 20, style: .continuous)
                            .stroke(Color.white.opacity(0.25), lineWidth: 1)
                    )
                    .shadow(color: Color.black.opacity(0.25), radius: 18, x: 0, y: 8)
                    .padding(.horizontal, 36)
                }
            }
        }
        .alert(
            "Notice",
            isPresented: Binding(
                get: { store.alertMessage != nil },
                set: { if !$0 { store.alertMessage = nil } }
            )
        ) {
            Button("OK", role: .cancel) {
                store.alertMessage = nil
            }
        } message: {
            Text(store.alertMessage ?? "")
        }
    }
}
