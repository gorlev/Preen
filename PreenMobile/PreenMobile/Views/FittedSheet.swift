// SPDX-License-Identifier: GPL-3.0-or-later
import SwiftUI

/// The frame of the small sheets: as tall as what is in it, with a close
/// button, and the main button fixed below what scrolls.
struct FittedSheet<Content: View, Actions: View>: View {
    var alignment = HorizontalAlignment.center
    /// The app the sheet is about, at its top.
    var icon: AppIcon?
    let close: () -> Void
    @ViewBuilder let content: Content
    @ViewBuilder let actions: Actions

    @Environment(\.dynamicTypeSize) private var typeSize
    @Environment(\.verticalSizeClass) private var height
    @State private var contentHeight: CGFloat = 320
    @State private var actionsHeight: CGFloat = 0

    /// Where a fixed button would leave no room for the text, it scrolls too.
    private var scrollsActions: Bool { typeSize.isAccessibilitySize || height == .compact }

    var body: some View {
        VStack(spacing: 0) {
            ScrollView {
                VStack(spacing: 0) {
                    if let icon {
                        IconStage(icon: icon)
                            .frame(height: 196)
                            .fadesOut()
                            .padding(.horizontal, -28)
                    }
                    VStack(alignment: alignment, spacing: 0) { content }
                        .frame(maxWidth: .infinity, alignment: Alignment(horizontal: alignment, vertical: .center))
                        .padding(.top, icon == nil ? 36 : 4)
                    if scrollsActions { bottom }
                }
                .padding(.horizontal, 28)
                .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { contentHeight = $0 }
            }
            .scrollBounceBehavior(.basedOnSize)
            if !scrollsActions {
                bottom
                    .padding(.horizontal, 28)
                    .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { actionsHeight = $0 }
            }
        }
        .multilineTextAlignment(alignment == .leading ? .leading : .center)
        .overlay(alignment: .topTrailing) {
            CloseButton(action: close).padding([.top, .trailing], 18)
        }
        .modifier(FittedSize(height: contentHeight + (scrollsActions ? 0 : actionsHeight)))
        .presentationDragIndicator(.hidden)
        // The main button behind it would shine through glass.
        .presentationBackground(Color(.systemBackground))
    }

    private var bottom: some View {
        VStack(spacing: 6) { actions }
            .frame(maxWidth: .infinity)
            .padding(.top, 22)
            .padding(.bottom, 20)
    }
}

/// From the bottom of an iPhone, and as a small window in the middle of an iPad,
/// which knows no detents.
private struct FittedSize: ViewModifier {
    let height: CGFloat

    func body(content: Content) -> some View {
        let content = content.presentationDetents([.height(height)])
        if #available(iOS 18, *) {
            content.frame(idealWidth: 460, maxWidth: .infinity, idealHeight: height, maxHeight: .infinity)
                .presentationSizing(.fitted)
        } else {
            content
        }
    }
}

/// Title and text of a sheet.
struct SheetText: View {
    let title: Text
    var text: Text?

    var body: some View {
        title
            .font(.title2.bold())
            .accessibilityAddTraits(.isHeader)
            .fixedSize(horizontal: false, vertical: true)
        if let text {
            text
                .foregroundStyle(Color.muted)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.top, 10)
        }
    }
}

/// "Sürüm … 2.4" with a line below, or below each other in very large text.
struct FactRow: View {
    let title: LocalizedStringKey
    let value: String

    var body: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 16) {
                Text(title)
                Spacer(minLength: 0)
                Text(verbatim: value).foregroundStyle(Color.muted)
            }
            .lineLimit(1)
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                Text(verbatim: value).foregroundStyle(Color.muted)
            }
            .multilineTextAlignment(.leading)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.vertical, 8)
        .frame(minHeight: 46)
        .accessibilityElement(children: .combine)
    }
}
