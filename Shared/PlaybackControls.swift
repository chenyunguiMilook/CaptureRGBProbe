import SwiftUI

extension View {
    func autoHidePlaybackControls(_ visible: Binding<Bool>, whenPlaying: Bool, activity: Int) -> some View {
        task(id: visible.wrappedValue && whenPlaying ? activity : nil) {
            guard visible.wrappedValue, whenPlaying else { return }
            do {
                try await Task.sleep(for: .seconds(5))
            } catch {
                return
            }
            guard !Task.isCancelled else { return }
            visible.wrappedValue = false
        }
    }
}
