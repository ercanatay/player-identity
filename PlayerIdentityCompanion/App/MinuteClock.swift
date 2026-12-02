import SwiftUI

/// The lists must not hold a `TimelineView`: it is a single `List` row, so a `ForEach` or `Section` inside it merges
/// every row into one. The views keep `now` in state and this modifier refreshes it once a minute instead.
struct MinuteClock: ViewModifier {
    @Binding var now: Date

    func body(content: Content) -> some View {
        content.task {
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(60))
                now = Date()
            }
        }
    }
}

extension View {
    func minuteClock(now: Binding<Date>) -> some View { modifier(MinuteClock(now: now)) }
}
