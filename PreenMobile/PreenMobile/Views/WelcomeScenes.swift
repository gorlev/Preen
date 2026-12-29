// SPDX-License-Identifier: GPL-3.0-or-later
import SwiftUI

/// The moving pictures of the welcome. Each is drawn for one step at a time on
/// a stage of a fixed size, which is scaled to the room there is.
enum WelcomePage: Int, CaseIterable, Identifiable {
    case renew, install, remind

    var id: Self { self }

    var title: LocalizedStringKey {
        switch self {
        case .renew: "Preen'e Hoş Geldiniz"
        case .install: "Yenilerini kurun"
        case .remind: "Zamanında haber alın"
        }
    }

    var text: LocalizedStringKey {
        switch self {
        case .renew: "Uygulamalarınızı süreleri dolmadan Wi-Fi üzerinden yenileyin. Mac'inizin yanınızda olması gerekmez."
        case .install: "Kaynaklardan, bir bağlantıdan ya da Dosyalar'dan."
        case .remind: "Bir uygulamanın süresi dolmadan ve yeni sürümü çıkınca Preen size bildirebilir."
        }
    }

    /// How long each step stays, in seconds.
    fileprivate var steps: [Double] {
        switch self {
        case .renew: [1, 0.55, 0.55, 1, 0.3, 0.4, 0.4, 2.2]
        case .install: [1.1, 0.3, 1.3, 2.4]
        case .remind: [0.7, 1.1, 1.2, 0.3, 2.4]
        }
    }

    /// The step that says the most without moving.
    fileprivate var still: Int {
        switch self {
        case .renew: 3
        case .install: 3
        case .remind: 2
        }
    }
}

struct WelcomeStage: View {
    static let size = CGSize(width: 300, height: 276)
    let page: WelcomePage
    let isPlaying: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var step = 0

    var body: some View {
        GeometryReader { area in
            let scale = max(0.1, min(area.size.width / Self.size.width, area.size.height / Self.size.height, 1.9))
            scene
                .frame(width: Self.size.width, height: Self.size.height)
                .scaleEffect(scale)
                .position(x: area.size.width / 2, y: area.size.height / 2)
        }
        // A picture: its words do not grow, the ones below it do.
        .dynamicTypeSize(.large)
        .environment(\.colorScheme, .light)
        .accessibilityHidden(true)
        .task(id: isPlaying) { await play() }
    }

    @ViewBuilder private var scene: some View {
        switch page {
        case .renew: RenewScene(step: step)
        case .install: InstallScene(step: step)
        case .remind: RemindScene(step: step)
        }
    }

    private func play() async {
        guard !reduceMotion else {
            step = page.still
            return
        }
        guard isPlaying else { return }
        step = 0
        while !Task.isCancelled {
            for (index, seconds) in page.steps.enumerated() {
                withAnimation(.smooth(duration: 0.45)) { step = index }
                guard (try? await Task.sleep(for: .seconds(seconds))) != nil else { return }
            }
        }
    }
}

// MARK: Pieces

private extension Color {
    static let ink = Color(red: 0.11, green: 0.12, blue: 0.22)
    static let brand = Color(red: 0.29, green: 0.36, blue: 0.9)
    static let coral = Color(red: 0.86, green: 0.3, blue: 0.18)
}

private struct SceneIcon: View {
    enum Kind {
        case film, night, notes, music

        var look: (symbol: String, color: Color) {
            switch self {
            case .film: ("play.fill", Color(red: 0.13, green: 0.55, blue: 0.48))
            case .night: ("moon.stars.fill", Color(red: 0.36, green: 0.27, blue: 0.7))
            case .notes: ("text.alignleft", Color(red: 0.93, green: 0.68, blue: 0.16))
            case .music: ("music.note", Color(red: 0.85, green: 0.28, blue: 0.44))
            }
        }
    }

    let kind: Kind

    var body: some View {
        Image(systemName: kind.look.symbol)
            .font(.system(size: 19, weight: .semibold))
            .foregroundStyle(.white)
            .frame(width: 42, height: 42)
            .background(kind.look.color.gradient, in: .rect(cornerRadius: 10, style: .continuous))
    }
}

/// Stands for a name, which needs no translation.
private struct NameBar: View {
    let width: CGFloat

    var body: some View {
        Capsule().fill(Color.ink.opacity(0.16)).frame(width: width, height: 9)
    }
}

private struct ScenePill: View {
    let title: LocalizedStringKey
    let isPressed: Bool

    var body: some View {
        Text(title)
            .font(.system(size: 15, weight: .semibold))
            .lineLimit(1)
            .minimumScaleFactor(0.7)
            .foregroundStyle(.white)
            .padding(.horizontal, 12)
            .frame(maxWidth: .infinity, minHeight: 40)
            .background(Color.brand, in: .capsule)
            .scaleEffect(isPressed ? 0.93 : 1)
            .opacity(isPressed ? 0.75 : 1)
    }
}

private struct SceneRow: View {
    let kind: SceneIcon.Kind?
    let name: CGFloat
    let days: Int
    var isRenewed = false

    var body: some View {
        HStack(spacing: 12) {
            Group { if let kind { SceneIcon(kind: kind) } else { Color.clear } }.frame(width: 42, height: 42)
            NameBar(width: name)
            Spacer(minLength: 0)
            if isRenewed {
                Image(systemName: "checkmark")
                    .font(.system(size: 13, weight: .bold))
                    .foregroundStyle(Color.brand)
                    .transition(.scale.combined(with: .opacity))
            }
            Text("\(days) gün")
                .font(.system(size: 16, weight: .medium))
                .monospacedDigit()
                .foregroundStyle(days <= 1 ? Color.coral : Color.ink.opacity(0.6))
                .contentTransition(.numericText(value: Double(days)))
                .fixedSize()
        }
        .padding(.horizontal, 16)
        .frame(height: 58)
    }
}

private extension View {
    func sceneCard() -> some View {
        background(.white).clipShape(.rect(cornerRadius: 24, style: .continuous))
    }
}

// MARK: Scenes

/// The days run out, and one tap brings them back.
private struct RenewScene: View {
    let step: Int
    private static let days = [[7, 5, 3, 1], [7, 6, 4, 2], [7, 6, 5, 4]]
    private static let apps: [(SceneIcon.Kind, CGFloat)] = [(.film, 92), (.night, 74), (.notes, 104)]

    var body: some View {
        VStack(spacing: 0) {
            ForEach(0..<3, id: \.self) { row in
                let isRenewed = step >= 5 + row
                SceneRow(kind: Self.apps[row].0, name: Self.apps[row].1,
                         days: isRenewed ? 7 : Self.days[row][min(step, 3)], isRenewed: isRenewed)
            }
            ScenePill(title: "Tümünü Yenile", isPressed: step == 4)
                .padding(.horizontal, 16)
                .padding(.top, 6)
        }
        .padding(.top, 8)
        .padding(.bottom, 16)
        .sceneCard()
    }
}

/// An app of a source moves in with the installed ones.
private struct InstallScene: View {
    let step: Int

    var body: some View {
        ZStack(alignment: .topLeading) {
            VStack(spacing: 16) {
                HStack(spacing: 12) {
                    SceneIcon(kind: .music)
                    VStack(alignment: .leading, spacing: 8) {
                        NameBar(width: 84)
                        NameBar(width: 56).opacity(0.6)
                    }
                    Spacer(minLength: 0)
                    button.frame(width: 76)
                }
                .padding(.horizontal, 16)
                .frame(height: 68)
                .sceneCard()
                VStack(spacing: 0) {
                    SceneRow(kind: .film, name: 92, days: 5)
                    SceneRow(kind: .night, name: 74, days: 6)
                    if step >= 3 { SceneRow(kind: nil, name: 84, days: 7).transition(.opacity) }
                }
                .padding(.vertical, 8)
                .sceneCard()
            }
            if step >= 3 {
                SceneIcon(kind: .music)
                    .offset(x: 16, y: 216)
                    .transition(.asymmetric(insertion: .offset(y: -203), removal: .opacity))
            }
        }
        .frame(maxHeight: .infinity, alignment: .top)
    }

    @ViewBuilder private var button: some View {
        if step == 2 {
            ProgressRing().transition(.opacity)
        } else if step >= 3 {
            Image(systemName: "checkmark")
                .font(.system(size: 17, weight: .bold))
                .foregroundStyle(Color.brand)
                .frame(height: 40)
                .transition(.scale.combined(with: .opacity))
        } else {
            ScenePill(title: "Kur", isPressed: step == 1).transition(.opacity)
        }
    }
}

private struct ProgressRing: View {
    @State private var part = 0.04

    var body: some View {
        ZStack {
            Circle().stroke(Color.brand.opacity(0.18), lineWidth: 3.5)
            Circle().trim(from: 0, to: part)
                .stroke(Color.brand, style: StrokeStyle(lineWidth: 3.5, lineCap: .round))
                .rotationEffect(.degrees(-90))
        }
        .frame(width: 26, height: 26)
        .frame(height: 40)
        .onAppear { withAnimation(.easeInOut(duration: 1.1)) { part = 1 } }
    }
}

/// A reminder on the Lock Screen, with its button.
private struct RemindScene: View {
    let step: Int
    private let isPad = UIDevice.current.userInterfaceIdiom == .pad

    var body: some View {
        let screen = UnevenRoundedRectangle(topLeadingRadius: isPad ? 26 : 44, topTrailingRadius: isPad ? 26 : 44, style: .continuous)
        VStack(spacing: 16) {
            Text(verbatim: "9:41")
                .font(.system(size: 58, weight: .semibold, design: .rounded))
                .foregroundStyle(.white)
            if step >= 1 {
                reminder.transition(.asymmetric(insertion: .move(edge: .bottom).combined(with: .opacity), removal: .opacity))
            }
        }
        .padding(.top, 30)
        .padding(.horizontal, 12)
        .frame(width: isPad ? 300 : 256, height: WelcomeStage.size.height, alignment: .top)
        .background(.white.opacity(0.1), in: screen)
        .overlay { screen.strokeBorder(.white.opacity(0.4), lineWidth: 3) }
        .clipShape(screen)
        .mask {
            LinearGradient(stops: [.init(color: .black, location: 0.8), .init(color: .clear, location: 1)],
                           startPoint: .top, endPoint: .bottom)
        }
    }

    private var reminder: some View {
        VStack(spacing: 12) {
            HStack(spacing: 10) {
                Image("PreenIcon").resizable().frame(width: 38, height: 38)
                VStack(alignment: .leading, spacing: 7) {
                    Text("Yarın kapanacak")
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(Color.ink)
                        .lineLimit(1)
                        .minimumScaleFactor(0.7)
                    NameBar(width: 110)
                }
                Spacer(minLength: 0)
            }
            if step >= 4 {
                Label("Yenilendi", systemImage: "checkmark")
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(Color.brand)
                    .frame(maxWidth: .infinity, minHeight: 40)
                    .transition(.opacity)
            } else if step >= 2 {
                ScenePill(title: "Tümünü Yenile", isPressed: step == 3).transition(.opacity)
            }
        }
        .padding(12)
        .sceneCard()
    }
}
