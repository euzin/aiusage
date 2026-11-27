import AIUsageCore
import AppKit
import SwiftUI

struct PopoverView: View {
    let store: UsageStore
    @Environment(\.openSettings) private var openSettings

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            if store.enabledProviders.isEmpty {
                Text("설정에서 provider를 선택하세요.")
                    .foregroundStyle(.secondary)
            }
            ForEach(store.enabledProviders, id: \.id) { provider in
                ProviderSection(name: provider.displayName, state: store.states[provider.id])
            }

            Divider()

            HStack {
                Button {
                    Task { await store.refresh() }
                } label: {
                    Label("새로고침", systemImage: "arrow.clockwise")
                }
                .disabled(store.isRefreshing)

                Spacer()

                Button("설정…") {
                    // Dock 아이콘이 없는 앱은 활성화하지 않으면 설정 창이 다른 창 뒤에 열린다.
                    NSApp.activate(ignoringOtherApps: true)
                    openSettings()
                }
                Button("종료") { NSApp.terminate(nil) }
            }
            .controlSize(.small)
        }
        .padding(14)
        .frame(width: 340)
    }
}

private struct ProviderSection: View {
    let name: String
    let state: ProviderState?

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text(name).font(.headline)
                Spacer()
                if let fetchedAt = state?.snapshot?.fetchedAt {
                    Text(fetchedAt, style: .time)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }

            if let snapshot = state?.snapshot {
                Grid(alignment: .trailing, horizontalSpacing: 14, verticalSpacing: 4) {
                    GridRow {
                        Text("").gridColumnAlignment(.leading)
                        Text("토큰")
                        Text("추정 비용")
                    }
                    .font(.caption)
                    .foregroundStyle(.secondary)

                    PeriodRow(label: "오늘", period: snapshot.today)
                    PeriodRow(label: "이번 주", period: snapshot.week)
                    PeriodRow(label: "이번 달", period: snapshot.month)
                }

                DisclosureGroup("오늘 토큰 내역") {
                    TokenBreakdown(tokens: snapshot.today.tokens)
                }
                .font(.caption)

                DisclosureGroup("이번 달 모델별") {
                    ModelBreakdown(period: snapshot.month)
                }
                .font(.caption)

                if !snapshot.unpricedModels.isEmpty {
                    Text("단가 미등록(비용 0으로 계산): " + snapshot.unpricedModels.sorted().joined(separator: ", "))
                        .font(.caption)
                        .foregroundStyle(.orange)
                }
            } else if state?.error == nil {
                ProgressView().controlSize(.small)
            }

            if let error = state?.error {
                Text(error)
                    .font(.caption)
                    .foregroundStyle(.red)
            }
        }
    }
}

private struct PeriodRow: View {
    let label: String
    let period: PeriodUsage

    var body: some View {
        GridRow {
            Text(label).gridColumnAlignment(.leading)
            Text(UsageFormat.tokens(period.tokens.total))
            Text(UsageFormat.cost(period.cost))
        }
        .monospacedDigit()
    }
}

private struct TokenBreakdown: View {
    let tokens: TokenUsage

    var body: some View {
        Grid(alignment: .trailing, horizontalSpacing: 14, verticalSpacing: 2) {
            row("Input", tokens.input)
            row("Output", tokens.output)
            row("Cache write", tokens.cacheWrite)
            row("Cache read", tokens.cacheRead)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.top, 2)
    }

    private func row(_ label: String, _ value: Int) -> some View {
        GridRow {
            Text(label).gridColumnAlignment(.leading)
            Text(UsageFormat.tokens(value)).monospacedDigit()
        }
    }
}

private struct ModelBreakdown: View {
    let period: PeriodUsage

    var body: some View {
        let rows = period.byModel.sorted { $0.value.cost > $1.value.cost }
        Grid(alignment: .trailing, horizontalSpacing: 14, verticalSpacing: 2) {
            ForEach(rows, id: \.key) { model, usage in
                GridRow {
                    Text(model).gridColumnAlignment(.leading)
                    Text(UsageFormat.tokens(usage.tokens.total))
                    Text(UsageFormat.cost(usage.cost))
                }
                .monospacedDigit()
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.top, 2)
    }
}
