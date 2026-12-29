// SPDX-License-Identifier: GPL-3.0-or-later
import SwiftUI

/// Whether the very first start still has to be welcomed. A phone that was in
/// use before there was a welcome has its state already.
enum Welcome {
    static let key = "preen.welcomeShown"

    static func isNeeded(defaults: UserDefaults = .standard, store: PhoneStore = .standard) -> Bool {
        !defaults.bool(forKey: key) && store.load() == nil
    }
}

/// What Preen is for, in three moving pages. On the first start the launch
/// screen turns into it: the mark moves up from where iOS drew it and the rest
/// follows.
struct WelcomeView: View {
    /// Opened again from "Hakkında".
    var isReplay = false
    let close: () -> Void
    @Environment(PhoneModel.self) private var model
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.dynamicTypeSize) private var typeSize
    @Environment(\.verticalSizeClass) private var height
    @State private var hasOpened = false
    @State private var page: WelcomePage? = .renew
    @State private var isAsking = false

    private var isOpen: Bool { hasOpened || isReplay }
    private var current: WelcomePage { page ?? .renew }
    /// The last page asks for notifications unless they are on already.
    private var asks: Bool { current == .remind && !model.remindersOn }

    var body: some View {
        GeometryReader { area in
            let middle = (area.size.height + area.safeAreaInsets.bottom + area.safeAreaInsets.top) / 2
            VStack(spacing: 0) {
                if height != .compact { mark(middle: middle) }
                pages.opacity(isOpen ? 1 : 0)
                controls.opacity(isOpen ? 1 : 0)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .foregroundStyle(.white)
        .background(Color("LaunchGround").ignoresSafeArea())
        .task {
            guard !isOpen, (try? await Task.sleep(for: .seconds(0.35))) != nil else { return }
            withAnimation(reduceMotion ? .easeOut(duration: 0.3) : .smooth(duration: 0.8)) { hasOpened = true }
        }
    }

    private func mark(middle: CGFloat) -> some View {
        let isInPlace = isOpen || reduceMotion
        return Image("LaunchMark")
            .resizable()
            .scaledToFit()
            .frame(width: 88, height: 88)
            .scaleEffect(isInPlace ? 0.68 : 1)
            .visualEffect { [isInPlace] content, place in
                content.offset(y: isInPlace ? 0 : middle - place.frame(in: .global).midY)
            }
            .frame(height: 64)
            .padding(.top, 12)
            .accessibilityHidden(true)
    }

    // MARK: Pages

    private var pages: some View {
        ScrollView(.horizontal) {
            HStack(spacing: 0) {
                ForEach(WelcomePage.allCases) { page in
                    content(of: page)
                        .containerRelativeFrame(.horizontal)
                }
            }
            .scrollTargetLayout()
        }
        .scrollTargetBehavior(.paging)
        .scrollPosition(id: $page)
        .scrollIndicators(.hidden)
    }

    @ViewBuilder private func content(of page: WelcomePage) -> some View {
        let stage = WelcomeStage(page: page, isPlaying: isOpen && page == current)
        if typeSize.isAccessibilitySize {
            // The words need all the room.
            ScrollView { words(of: page).padding(.horizontal, 28).padding(.vertical, 20) }
                .scrollBounceBehavior(.basedOnSize)
        } else if height == .compact {
            HStack(spacing: 32) {
                stage
                words(of: page)
            }
            .padding(.horizontal, 24)
            .padding(.top, 12)
        } else {
            VStack(spacing: 28) {
                stage.frame(maxHeight: 530)
                words(of: page)
            }
            .padding(.horizontal, 32)
            .padding(.vertical, 20)
            .frame(maxHeight: .infinity)
        }
    }

    private func words(of page: WelcomePage) -> some View {
        VStack(spacing: 10) {
            Text(page.title)
                .font(.title.bold())
                .accessibilityAddTraits(.isHeader)
            // Three lines for each, so that nothing jumps between the pages.
            Text(page.text)
                .font(.body)
                .opacity(0.88)
                .lineLimit(typeSize.isAccessibilitySize ? 30 : 3, reservesSpace: !typeSize.isAccessibilitySize && height != .compact)
        }
        // Only here: around the page it would show the picture to VoiceOver.
        .accessibilityHidden(page != current)
        .fixedSize(horizontal: false, vertical: true)
        .multilineTextAlignment(.center)
        .frame(maxWidth: 460)
        .frame(maxWidth: .infinity)
    }

    // MARK: Buttons

    private var controls: some View {
        VStack(spacing: height == .compact ? 6 : 14) {
            dots
            VStack(spacing: 2) {
                Button(action: goOn) { Text(asks ? "Bildirimleri Aç" : current == .remind ? (isReplay ? "Tamam" : "Başla") : "Devam") }
                    .buttonStyle(WelcomeButtonStyle())
                Button(action: close) { Text(asks ? "Şimdi Değil" : "Atla") }
                    .buttonStyle(TextButtonStyle(color: .white))
                    // Its room stays when there is nothing left to skip.
                    .opacity(current == .remind && !asks ? 0 : 1)
                    .accessibilityHidden(current == .remind && !asks)
            }
            .disabled(isAsking)
        }
        .frame(maxWidth: 456)
        .padding(.horizontal, 32)
        .padding(.bottom, 8)
        .frame(maxWidth: .infinity)
        .animation(.default, value: current)
    }

    private var dots: some View {
        HStack(spacing: 8) {
            ForEach(WelcomePage.allCases) { page in
                Capsule()
                    .fill(.white.opacity(page == current ? 1 : 0.35))
                    .frame(width: page == current ? 22 : 8, height: 8)
            }
        }
        .accessibilityHidden(true)
    }

    private func goOn() {
        if let next = WelcomePage(rawValue: current.rawValue + 1) {
            withAnimation(reduceMotion ? nil : .smooth(duration: 0.5)) { page = next }
        } else if asks {
            isAsking = true
            Task {
                await model.turnOnRemindersFromWelcome()
                close()
            }
        } else {
            close()
        }
    }
}

private struct WelcomeButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.headline)
            .foregroundStyle(Color("LaunchGround"))
            .frame(maxWidth: .infinity, minHeight: 54)
            .background(.white, in: .capsule)
            .contentShape(.capsule)
            .opacity(configuration.isPressed ? 0.75 : 1)
    }
}
