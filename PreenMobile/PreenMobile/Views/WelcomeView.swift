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

/// What Preen is for, once. The launch screen turns into it: the mark moves up
/// from where iOS drew it and the words follow.
struct WelcomeView: View {
    let start: () -> Void
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.dynamicTypeSize) private var typeSize
    @State private var isOpen = false

    var body: some View {
        GeometryReader { area in
            let middle = (area.size.height + area.safeAreaInsets.bottom - area.safeAreaInsets.top) / 2
            ScrollView {
                VStack(spacing: 0) {
                    mark(middle: middle + area.safeAreaInsets.top)
                    words.opacity(isOpen ? 1 : 0)
                }
                .padding(.horizontal, 32)
                .padding(.vertical, 24)
                .frame(maxWidth: 520)
                .frame(maxWidth: .infinity, minHeight: area.size.height)
            }
            .scrollBounceBehavior(.basedOnSize)
        }
        .safeAreaInset(edge: .bottom) {
            Button("Başla", action: start)
                .buttonStyle(WelcomeButtonStyle())
                .frame(maxWidth: 456)
                .padding(.horizontal, 32)
                .padding(.vertical, 12)
                .frame(maxWidth: .infinity)
                .background(Color("LaunchGround").ignoresSafeArea())
                .opacity(isOpen ? 1 : 0)
        }
        .foregroundStyle(.white)
        .background(Color("LaunchGround").ignoresSafeArea())
        .task {
            guard !isOpen, (try? await Task.sleep(for: .seconds(0.35))) != nil else { return }
            withAnimation(reduceMotion ? .easeOut(duration: 0.3) : .smooth(duration: 0.8)) { isOpen = true }
        }
    }

    private func mark(middle: CGFloat) -> some View {
        let isInPlace = isOpen || reduceMotion
        return Image("LaunchMark")
            .resizable()
            .scaledToFit()
            .frame(width: 88, height: 88)
            .visualEffect { [isInPlace] content, place in
                content.offset(y: isInPlace ? 0 : middle - place.frame(in: .global).midY)
            }
            .padding(.bottom, 20)
            .accessibilityHidden(true)
    }

    private var words: some View {
        VStack(spacing: 36) {
            Text("Preen'e Hoş Geldiniz")
                .font(.largeTitle.bold())
                .lineLimit(typeSize.isAccessibilitySize ? nil : 1)
                .minimumScaleFactor(0.8)
                .multilineTextAlignment(.center)
                .accessibilityAddTraits(.isHeader)
            VStack(alignment: .leading, spacing: 26) {
                WelcomeRow(symbol: "arrow.clockwise", title: "Uygulamalarınız açık kalsın",
                           text: "Süreleri dolmadan Wi-Fi üzerinden yenileyin. Mac'inizin yanınızda olması gerekmez.")
                WelcomeRow(symbol: "square.and.arrow.down", title: "Yenilerini kurun",
                           text: "Kaynaklardan, bir bağlantıdan ya da Dosyalar'dan.")
                WelcomeRow(symbol: "bell", title: "Zamanında haber alın",
                           text: "Bir uygulamanın süresi dolmadan ve yeni sürümü çıkınca Preen size bildirebilir.")
            }
        }
    }
}

private struct WelcomeRow: View {
    let symbol: String
    let title: LocalizedStringKey
    let text: LocalizedStringKey
    @ScaledMetric(relativeTo: .headline) private var width = 32

    var body: some View {
        HStack(alignment: .top, spacing: 16) {
            Image(systemName: symbol)
                .font(.title2)
                .frame(width: min(width, 48))
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 3) {
                Text(title).font(.headline)
                Text(text).font(.subheadline).opacity(0.86)
            }
            .fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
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
