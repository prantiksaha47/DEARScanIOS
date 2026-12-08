import SwiftUI

struct SplashScreenView: View {
    @State private var pulse = false
    @State private var appeared = false

    var body: some View {
        ZStack {
            LinearGradient(
                colors: [
                    Color(red: 0.04, green: 0.07, blue: 0.10),
                    Color(red: 0.04, green: 0.16, blue: 0.18),
                    Color(red: 0.03, green: 0.05, blue: 0.08)
                ],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            )
            .ignoresSafeArea()

            VStack(spacing: 26) {
                Spacer()

                ZStack {
                    Circle()
                        .fill(AppTheme.accent.opacity(0.28))
                        .frame(width: 180, height: 180)
                        .blur(radius: 14)
                        .scaleEffect(pulse ? 1.12 : 0.94)

                    Image("AppLogo")
                        .resizable()
                        .scaledToFill()
                        .frame(width: 128, height: 128)
                        .clipShape(RoundedRectangle(cornerRadius: 28, style: .continuous))
                        .overlay(
                            RoundedRectangle(cornerRadius: 28, style: .continuous)
                                .stroke(
                                    LinearGradient(
                                        colors: [
                                            Color(red: 0.98, green: 0.82, blue: 0.35).opacity(0.85),
                                            Color(red: 0.15, green: 0.72, blue: 0.65).opacity(0.7)
                                        ],
                                        startPoint: .topLeading,
                                        endPoint: .bottomTrailing
                                    ),
                                    lineWidth: 2
                                )
                        )
                        .shadow(color: AppTheme.accent.opacity(0.45), radius: 24, y: 10)
                        .scaleEffect(appeared ? 1.0 : 0.88)
                        .opacity(appeared ? 1.0 : 0.0)
                }

                VStack(spacing: 10) {
                    Text("DEARScan")
                        .font(.system(size: 32, weight: .bold, design: .rounded))
                        .foregroundStyle(.white)
                        .multilineTextAlignment(.center)

                    Text("Smart Ticket Stack Parser & Excel Ledger")
                        .font(.subheadline)
                        .foregroundStyle(.white.opacity(0.75))
                        .multilineTextAlignment(.center)
                }
                .opacity(appeared ? 1.0 : 0.0)
                .offset(y: appeared ? 0 : 8)

                Spacer()

                VStack(spacing: 4) {
                    Text("Developed by")
                        .font(.caption2)
                        .textCase(.uppercase)
                        .tracking(1.6)
                        .foregroundStyle(.white.opacity(0.55))

                    Text("Manju Agency")
                        .font(.headline.weight(.semibold))
                        .foregroundStyle(Color(red: 0.98, green: 0.82, blue: 0.35))
                }
                .padding(.bottom, 42)
            }
            .padding(.horizontal, 24)
        }
        .onAppear {
            withAnimation(.easeOut(duration: 0.45)) {
                appeared = true
            }
            withAnimation(.easeInOut(duration: 1.5).repeatForever(autoreverses: true)) {
                pulse = true
            }
        }
    }
}
