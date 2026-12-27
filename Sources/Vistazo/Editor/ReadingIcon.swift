import SwiftUI

/// Where the extraction of the text is.
enum Reading { case working, done, nothing }

/// Turns while the text is being read, and then draws a check, or a cross if there was none.
struct ReadingIcon: View {
    let state: Reading
    var size: CGFloat = 16
    @Environment(\.accessibilityReduceMotion) private var isStill
    @State private var turned = false
    @State private var drawn = false

    private var color: Color {
        switch state {
        case .working: .accentColor
        case .done: .green
        case .nothing: .orange
        }
    }

    var body: some View {
        ZStack {
            Circle().stroke(.primary.opacity(state == .working ? 0.2 : 0), lineWidth: 2)
            // The arc closes into a ring that fills up.
            Circle().trim(from: 0, to: state == .working ? 0.3 : 1)
                .stroke(color, style: StrokeStyle(lineWidth: 2, lineCap: .round))
                .rotationEffect(.degrees(turned ? 270 : -90))
                .animation(isStill ? nil : .linear(duration: 0.8).repeatForever(autoreverses: false), value: turned)
            Circle().fill(color).scaleEffect(state == .working ? 0.01 : 1).opacity(state == .working ? 0 : 1)
            Mark(isCheck: state != .nothing).trim(from: 0, to: drawn ? 1 : 0)
                .stroke(.white, style: StrokeStyle(lineWidth: 2, lineCap: .round, lineJoin: .round))
                .padding(size * 0.28)
        }
        .frame(width: size, height: size)
        .animation(isStill ? nil : .spring(duration: 0.35, bounce: 0.3), value: state)
        .onAppear { turned = true; draw() }
        .onChange(of: state) { draw() }
        .accessibilityHidden(true)
    }

    private func draw() {
        withAnimation(isStill || state == .working ? nil : .easeOut(duration: 0.3).delay(0.2)) { drawn = state != .working }
    }

    private struct Mark: Shape {
        var isCheck: Bool
        func path(in r: CGRect) -> Path {
            Path { p in
                if isCheck {
                    p.move(to: CGPoint(x: r.minX, y: r.midY + r.height * 0.08))
                    p.addLine(to: CGPoint(x: r.minX + r.width * 0.36, y: r.maxY - r.height * 0.08))
                    p.addLine(to: CGPoint(x: r.maxX, y: r.minY + r.height * 0.12))
                } else {
                    p.move(to: r.origin)
                    p.addLine(to: CGPoint(x: r.maxX, y: r.maxY))
                    p.move(to: CGPoint(x: r.maxX, y: r.minY))
                    p.addLine(to: CGPoint(x: r.minX, y: r.maxY))
                }
            }
        }
    }
}
