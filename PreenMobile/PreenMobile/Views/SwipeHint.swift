// SPDX-License-Identifier: GPL-3.0-or-later
import SwiftUI

/// Moves a row a little to each side and back, so that the buttons behind it
/// are found. Shown on a few visits, and no more once a row was swiped.
struct SwipeHint {
    static let key = "preen.sourceSwipeHints"
    static let limit = 3

    fileprivate static let motion = Animation.smooth(duration: 0.45)
    private static let reach: CGFloat = 68
    /// To the right is positive.
    private(set) var offset: CGFloat = 0
    /// The side whose button shows, also while the row moves back over it.
    private(set) var edge: HorizontalEdge?

    /// `move` gets each position in turn.
    @MainActor
    static func play(showsLeading: Bool, move: (SwipeHint) -> Void) async {
        guard (try? await Task.sleep(for: .seconds(0.7))) != nil else { return }
        for edge in showsLeading ? [HorizontalEdge.leading, .trailing] : [.trailing] {
            move(SwipeHint(offset: edge == .leading ? reach : -reach, edge: edge))
            try? await Task.sleep(for: .seconds(0.8))
            move(SwipeHint(edge: edge))
            guard (try? await Task.sleep(for: .seconds(0.5))) != nil else { break }
        }
        move(SwipeHint())
    }
}

extension View {
    /// The row and its background each name the animation: a list drops the one
    /// of the change for backgrounds.
    func moved(by hint: SwipeHint) -> some View {
        offset(x: hint.offset).animation(SwipeHint.motion, value: hint.offset)
    }
}

/// The background of a row, with the buttons that come out from behind it.
struct SwipeHintBackground: View {
    let hint: SwipeHint
    let leadingSymbol: String

    var body: some View {
        ZStack {
            if let edge = hint.edge {
                Color(.systemBackground)
                HStack {
                    if edge == .trailing { Spacer() }
                    if edge == .leading { button(leadingSymbol, .accentColor) } else { button("trash", .red) }
                    if edge == .leading { Spacer() }
                }
                .padding(.horizontal, 12)
            }
            Color.fill.moved(by: hint)
        }
        .accessibilityHidden(true)
    }

    private func button(_ symbol: String, _ color: Color) -> some View {
        Image(systemName: symbol)
            .font(.system(size: 17, weight: .medium))
            .foregroundStyle(.white)
            .frame(width: 44, height: 44)
            .background(color, in: .circle)
    }
}
