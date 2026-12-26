import SwiftUI

/// BA2: the before-and-after button, bottom-left over the photo as on Mobile, in the loupe and in full screen alike.
/// A click latches the original on or off; a press that lasts `BeforeAfterModel.holdSeconds` shows it only while held.
struct BeforeAfterButton: View {
    @Binding var model: BeforeAfterModel
    var enabled = true
    @State private var holdTask: Task<Void, Never>?
    @State private var holding = false

    var body: some View {
        Image(systemName: BeforeAfterModel.symbol)
            .font(.system(size: 14, weight: .regular))
            .foregroundStyle(.white.opacity(enabled ? (model.showsOriginal ? 1 : 0.85) : 0.25))
            .frame(width: 32, height: 32)
            .background(Theme.loupeRule(model.showsOriginal ? 0.18 : 0), in: Circle())
            .glassEffect(.regular, in: Circle())
            .contentShape(Circle())
            .gesture(DragGesture(minimumDistance: 0)
                .onChanged { _ in
                    guard enabled, holdTask == nil else { return }
                    holdTask = Task {
                        try? await Task.sleep(for: .seconds(BeforeAfterModel.holdSeconds))
                        guard !Task.isCancelled else { return }
                        holding = true
                        model.hold(true)
                    }
                }
                .onEnded { _ in
                    guard enabled else { return }
                    holdTask?.cancel()
                    holdTask = nil
                    if holding { model.hold(false) } else { model.toggle() }
                    holding = false
                })
            .hoverMessage(BeforeAfterModel.help)
            .accessibilityLabel("Before and after")
            .accessibilityAddTraits(.isButton)
            .accessibilityAction { if enabled { model.toggle() } }
            .onDisappear {
                holdTask?.cancel()
                holdTask = nil
                if holding { holding = false; model.hold(false) }
            }
    }
}

/// BA2: "ORIGINAL" over the top of the photo while the original is on show.
struct BeforeAfterLabel: View {
    var body: some View {
        Text(BeforeAfterModel.label)
            .font(.system(size: 10, weight: .semibold)).tracking(1.2)
            .foregroundStyle(.white)
            .padding(.horizontal, 10).padding(.vertical, 4)
            .glassEffect(.regular, in: Capsule())
            .padding(10)
            .allowsHitTesting(false)
    }
}
