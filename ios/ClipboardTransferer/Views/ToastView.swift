import SwiftUI

/// Transient toast for explicit-action feedback ("Copied", "Token
/// saved", errors). Driven by `AppState.toast`, which auto-clears
/// after a couple of seconds. Attach as a bottom overlay on any
/// screen that can trigger those actions.
struct ToastOverlay: View {
    @EnvironmentObject private var appState: AppState

    var body: some View {
        if let toast = appState.toast {
            Label(
                toast.message,
                systemImage: toast.isError
                    ? "exclamationmark.triangle.fill"
                    : "checkmark.circle.fill"
            )
            .font(.callout.weight(.medium))
            .foregroundStyle(.white)
            .padding(.horizontal, 16)
            .padding(.vertical, 10)
            .background(
                toast.isError ? Color.red.opacity(0.94) : Color.green.opacity(0.94),
                in: Capsule()
            )
            .shadow(color: .black.opacity(0.25), radius: 10, y: 4)
            .padding(.horizontal, 24)
            .padding(.bottom, 20)
            .transition(.move(edge: .bottom).combined(with: .opacity))
            .accessibilityLabel(toast.message)
        }
    }
}
