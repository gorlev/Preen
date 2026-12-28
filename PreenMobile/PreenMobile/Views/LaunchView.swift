// SPDX-License-Identifier: GPL-3.0-or-later
import SwiftUI

/// Goes on where the launch screen of iOS ends, with the same picture, and
/// opens onto the app once there is something to show.
struct LaunchView: View {
    let isDone: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var isGone = false

    var body: some View {
        if !isGone {
            ZStack {
                Color("LaunchGround").opacity(isDone ? 0 : 1)
                Image("LaunchMark")
                    .scaleEffect(isDone && !reduceMotion ? 1.35 : 1)
                    .opacity(isDone ? 0 : 1)
            }
            .ignoresSafeArea()
            .animation(.easeOut(duration: 0.45), value: isDone)
            .allowsHitTesting(!isDone)
            .accessibilityHidden(true)
            .task(id: isDone) {
                guard isDone, (try? await Task.sleep(for: .seconds(0.5))) != nil else { return }
                isGone = true
            }
        }
    }
}
