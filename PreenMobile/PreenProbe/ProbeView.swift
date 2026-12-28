// SPDX-License-Identifier: GPL-3.0-or-later
import SwiftUI

struct ProbeView: View {
    let runner: ProbeRunner
    private let log = ProbeLog.shared

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                List(ProbeAction.allCases) { action in
                    Button(action.title) { runner.run([action]) }
                        .disabled(runner.isRunning)
                }
                Divider()
                resultLog
            }
            .navigationTitle("Preen Probe")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                if runner.isRunning {
                    ProgressView()
                }
            }
        }
    }

    private var resultLog: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 2) {
                    ForEach(log.lines) { line in
                        Text(line.text)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                }
                .font(.caption.monospaced())
                .textSelection(.enabled)
                .padding(8)
            }
            .onChange(of: log.lines.last?.id) { _, last in
                if let last { proxy.scrollTo(last, anchor: .bottom) }
            }
        }
    }
}
