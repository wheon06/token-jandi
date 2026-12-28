import SwiftUI

/// Tabs follow the question being asked: how much was used, how much is left,
/// and how the app behaves.
enum PopoverTab: String {
    case usage
    case limits
    case settings
}

struct MenuBarPopoverView: View {
    @ObservedObject var viewModel: UsageViewModel
    @ObservedObject var folderAccess: FolderAccessManager
    @ObservedObject var localization = LocalizationManager.shared
    @StateObject private var bridge: ClaudeBridgeController
    @State private var currentTab: PopoverTab

    private static let lastTabKey = "lastPopoverTab"

    init(viewModel: UsageViewModel, folderAccess: FolderAccessManager) {
        self.viewModel = viewModel
        self.folderAccess = folderAccess
        _bridge = StateObject(wrappedValue: ClaudeBridgeController(folderAccess: folderAccess))
        // Reopen on the tab that was being looked at, so limits stay one click away
        // for people who mostly check those.
        let saved = UserDefaults.standard.string(forKey: Self.lastTabKey).flatMap(PopoverTab.init(rawValue:))
        _currentTab = State(initialValue: saved ?? .usage)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: Theme.groupSpacing) {
            HStack(spacing: 2) {
                TabButton(icon: "leaf.fill", title: L("tab.usage"), isSelected: currentTab == .usage) { select(.usage) }
                TabButton(icon: "gauge.with.needle", title: L("tab.limits"), isSelected: currentTab == .limits) { select(.limits) }
                TabButton(icon: "gearshape.fill", title: L("tab.settings"), isSelected: currentTab == .settings) { select(.settings) }

                Spacer()

                // The first load has its own indicator below.
                if currentTab != .settings && !viewModel.isLoadingWithoutData {
                    RefreshButton(viewModel: viewModel)
                }
            }

            if viewModel.isLoadingWithoutData && currentTab != .settings {
                LoadingStateView()
            } else if !viewModel.hasUsageData && currentTab != .settings {
                EmptyStateView(folderAccess: folderAccess)
            } else {
                switch currentTab {
                case .usage:
                    UsageContentView(viewModel: viewModel)
                case .limits:
                    LimitsContentView(viewModel: viewModel, bridge: bridge)
                case .settings:
                    SettingsView(
                        localization: localization,
                        viewModel: viewModel,
                        folderAccess: folderAccess,
                        bridge: bridge
                    )
                }
            }
        }
        .padding(Theme.padding)
        .frame(width: Theme.popoverWidth)
        .id(localization.selectedLanguage)
    }

    private func select(_ tab: PopoverTab) {
        currentTab = tab
        // Settings is a detour, not a place to come back to.
        if tab != .settings {
            UserDefaults.standard.set(tab.rawValue, forKey: Self.lastTabKey)
        }
    }
}

struct RefreshButton: View {
    @ObservedObject var viewModel: UsageViewModel

    var body: some View {
        Button(action: { viewModel.loadData(force: true) }) {
            ZStack {
                Image(systemName: "arrow.clockwise")
                    .font(Theme.body)
                    .opacity(viewModel.isRefreshing ? 0 : 1)
                if viewModel.isRefreshing {
                    ProgressView()
                        .controlSize(.small)
                        .scaleEffect(0.55)
                }
            }
            .frame(width: 24, height: 24)
            .foregroundColor(.secondary)
        }
        .buttonStyle(.plain)
        .disabled(viewModel.isRefreshing)
        .keyboardShortcut("r")
        .help(viewModel.isRefreshing ? L("action.refreshing") : L("action.refresh"))
        .accessibilityLabel(L("action.refresh"))
    }
}

struct TabButton: View {
    let icon: String
    let title: String
    let isSelected: Bool
    let action: () -> Void
    @State private var isHovered = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 5) {
                Image(systemName: icon)
                    .font(.system(size: 11, weight: .medium))
                Text(title)
                    .font(isSelected ? Theme.title : Theme.body)
            }
            .foregroundColor(isSelected || isHovered ? .primary : .secondary)
            .padding(.horizontal, 9)
            .frame(height: 26)
            .background(isSelected ? Theme.selection : Color.clear)
            .cornerRadius(7)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { isHovered = $0 }
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }
}

// MARK: - Usage tab

/// The same history drawn three ways.
enum UsageChart: String, CaseIterable {
    case heatmap
    case daily
    case monthly

    var title: String {
        switch self {
        case .heatmap: return L("chart.heatmap")
        case .daily: return L("chart.daily")
        case .monthly: return L("chart.monthly")
        }
    }
}

struct UsageContentView: View {
    @ObservedObject var viewModel: UsageViewModel
    @AppStorage("usageChart") private var chartRaw = UsageChart.heatmap.rawValue

    private var chart: UsageChart {
        UsageChart(rawValue: chartRaw) ?? .heatmap
    }

    var body: some View {
        VStack(alignment: .leading, spacing: Theme.groupSpacing) {
            UsageHeroView(viewModel: viewModel)

            VStack(alignment: .leading, spacing: 12) {
                TextChoices(
                    options: UsageChart.allCases.map { ($0, $0.title) },
                    selection: Binding(get: { chart }, set: { chartRaw = $0.rawValue })
                )

                switch chart {
                case .heatmap:
                    GrassHeatmapView(viewModel: viewModel)
                case .daily:
                    BarChartView(data: viewModel.recentDailyData.map {
                        (label: dayLabel($0.date), value: $0.tokens, detail: usageDateString($0.date))
                    })
                case .monthly:
                    BarChartView(data: viewModel.monthlyData.map {
                        (label: monthName($0.month), value: $0.tokens, detail: monthName($0.month))
                    })
                }
            }
        }
    }

    private func dayLabel(_ date: Date) -> String {
        let formatter = DateFormatter()
        formatter.dateFormat = "d"
        return formatter.string(from: date)
    }
}

/// "11. 20. (Fri)" in the selected language; shared by the heatmap and the chart.
func usageDateString(_ date: Date) -> String {
    let formatter = DateFormatter()
    formatter.locale = LocalizationManager.shared.locale
    formatter.setLocalizedDateFormatFromTemplate("M d EEE")
    return formatter.string(from: date)
}

/// "Dec" or "12월" in the selected language.
func monthName(_ date: Date) -> String {
    let formatter = DateFormatter()
    formatter.locale = LocalizationManager.shared.locale
    formatter.setLocalizedDateFormatFromTemplate("MMM")
    return formatter.string(from: date)
}

/// One big number, then three supporting numbers. No sentences: anything that
/// needs explaining lives in a tooltip.
struct UsageHeroView: View {
    @ObservedObject var viewModel: UsageViewModel

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            VStack(alignment: .leading, spacing: 2) {
                HStack(alignment: .firstTextBaseline, spacing: 0) {
                    Text(L("stats.today"))
                        .font(Theme.body)
                        .foregroundColor(.secondary)
                    Spacer()
                    SourceFilter(selection: $viewModel.selectedSource)
                }

                Text(formatTokenCount(viewModel.summaryStats.todayTokens))
                    .font(Theme.hero)
                    .monospacedDigit()
            }

            HStack(alignment: .top, spacing: 0) {
                StatColumn(
                    label: L("stats.last7Days"),
                    value: formatTokenCount(viewModel.summaryStats.last7DaysTokens)
                )
                StatColumn(
                    label: L("stats.streak"),
                    value: "\(viewModel.currentStreak)\(L("stats.daysSuffix"))"
                )
                StatColumn(
                    label: L("stats.total"),
                    value: formatTokenCount(viewModel.summaryStats.totalTokens) + (estimateNotice == nil ? "" : "+")
                )
                .help(estimateNotice ?? "")
            }
        }
    }

    /// Set while the totals include Codex threads that only survive in the thread
    /// database. Those are a lower bound, so the total reads "1.2B+" and the full
    /// explanation is the tooltip.
    private var estimateNotice: String? {
        guard viewModel.selectedSource != .claude,
              let fallback = viewModel.codexDatabaseFallback,
              fallback.threadCount > 0 else { return nil }
        return L("stats.codexEstimate", fallback.threadCount, formatTokenCount(fallback.tokens))
    }
}

/// Small gray label over a value; three of these share the row equally.
struct StatColumn: View {
    let label: String
    let value: String

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(label)
                .font(Theme.caption)
                .foregroundColor(.secondary)
            Text(value)
                .font(Theme.stat)
                .monospacedDigit()
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
    }
}

/// Plain text choices; the selected one is simply darker and heavier.
struct TextChoices<Value: Hashable>: View {
    let options: [(value: Value, title: String)]
    @Binding var selection: Value

    init(options: [(Value, String)], selection: Binding<Value>) {
        self.options = options.map { (value: $0.0, title: $0.1) }
        _selection = selection
    }

    var body: some View {
        HStack(spacing: 10) {
            ForEach(options, id: \.value) { option in
                TextChoice(title: option.title, isSelected: selection == option.value) {
                    selection = option.value
                }
            }
        }
    }
}

private struct TextChoice: View {
    let title: String
    let isSelected: Bool
    let action: () -> Void
    @State private var isHovered = false

    var body: some View {
        Button(action: action) {
            // The hidden bold copy reserves the width, so selecting never shifts the row.
            ZStack {
                Text(title).fontWeight(.semibold).hidden()
                Text(title).fontWeight(isSelected ? .semibold : .regular)
            }
            .font(Theme.caption)
            .foregroundColor(isSelected || isHovered ? .primary : .secondary)
            // Larger target than the text, without changing the layout.
            .contentShape(Rectangle().inset(by: -5))
        }
        .buttonStyle(.plain)
        .onHover { isHovered = $0 }
        .accessibilityLabel(title)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }
}

struct SourceFilter: View {
    @Binding var selection: UsageSourceFilter

    var body: some View {
        TextChoices(options: UsageSourceFilter.allCases.map { ($0, $0.title) }, selection: $selection)
    }
}

// MARK: - Limits tab

/// One group per agent: its plan in the header, then what is left of each window.
struct LimitsContentView: View {
    @ObservedObject var viewModel: UsageViewModel
    @ObservedObject var bridge: ClaudeBridgeController

    var body: some View {
        let claude = viewModel.claudeRateLimitStatus
        let codex = viewModel.codexRateLimitStatus
        let claudePlan = viewModel.claudePlan?.displayName
        let codexPlan = codex?.planName
        let showsClaude = claude?.hasLimits == true || claudePlan != nil || bridge.isAvailable
        let showsCodex = codex?.hasLimits == true || codexPlan != nil

        VStack(alignment: .leading, spacing: Theme.rowSpacing) {
            if showsClaude {
                AgentLimitsGroup(name: L("source.claude"), plan: claudePlan, capturedAt: claude?.capturedAt) {
                    if let claude, claude.hasLimits {
                        if let window = claude.fiveHour {
                            LimitRow(name: limitWindowTitle(minutes: window.windowMinutes), window: window)
                        }
                        if let window = claude.sevenDay {
                            LimitRow(name: limitWindowTitle(minutes: window.windowMinutes), window: window)
                        }
                        if let spend = claude.spendLimit {
                            SpendLimitRow(spendLimit: spend)
                        }
                    } else if let plan = viewModel.claudePlan?.planWithoutLimits {
                        Text(L("limits.notOnPlan", plan))
                            .font(Theme.caption)
                            .foregroundColor(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    } else if bridge.isInstalled {
                        Text(L("settings.claudeBridge.waiting"))
                            .font(Theme.caption)
                            .foregroundColor(.secondary)
                    } else if bridge.isAvailable {
                        HStack {
                            Text(L("limits.connect"))
                                .font(Theme.body)
                                .foregroundColor(.secondary)
                            Spacer()
                            Button(L("claudeLimit.hintAction")) { bridge.setEnabled(true) }
                                .font(Theme.caption)
                                .controlSize(.small)
                        }
                        .help(L("claudeLimit.hintHelp"))
                    }
                }
            }

            if showsCodex {
                AgentLimitsGroup(
                    name: L("source.codex"),
                    plan: codexPlan,
                    capturedAt: codex?.hasLimits == true ? codex?.capturedAt : nil
                ) {
                    if let window = codex?.primary {
                        LimitRow(name: limitWindowTitle(minutes: window.windowMinutes), window: window)
                    }
                    if let window = codex?.secondary {
                        LimitRow(name: limitWindowTitle(minutes: window.windowMinutes), window: window)
                    }
                }
            }

            if !showsClaude && !showsCodex {
                Text(L("limits.empty"))
                    .font(Theme.body)
                    .foregroundColor(.secondary)
                    .frame(maxWidth: .infinity, minHeight: 120)
            }
        }
        .onAppear { bridge.viewDidAppear() }
    }
}

struct AgentLimitsGroup<Content: View>: View {
    let name: String
    let plan: String?
    /// When the limits were reported. Shown only once they are old enough to mislead.
    let capturedAt: Date?
    @ViewBuilder let content: () -> Content

    var body: some View {
        TimelineView(.periodic(from: .now, by: 60)) { context in
            SectionGroup {
                HStack(alignment: .firstTextBaseline) {
                    Text(name)
                        .font(Theme.title)
                    Spacer()
                    if let plan {
                        Text(plan)
                            .font(Theme.caption)
                            .foregroundColor(.secondary)
                    }
                }
                content()
                if let capturedAt, context.date.timeIntervalSince(capturedAt) > 3600 {
                    Text(L("limit.asOf", limitDateString(capturedAt)))
                        .font(Theme.caption)
                        .foregroundColor(.secondary)
                }
            }
        }
    }
}

/// Window and time until its reset on the left, how much of it is used on the right.
struct LimitRow: View {
    let name: String
    let window: RateLimitWindow

    var body: some View {
        // Re-evaluate once a minute so an elapsed window reads as reset.
        TimelineView(.periodic(from: .now, by: 60)) { context in
            let percent = window.effectiveUsedPercent(at: context.date)
            LimitRowLayout(
                name: name,
                fraction: percent / 100,
                percentText: percentString(percent),
                caption: window.hasReset(at: context.date)
                    ? L("limit.resetDone")
                    : resetCaption(window.resetsAt, now: context.date)
            )
            .help(limitDateString(window.resetsAt))
        }
    }
}

struct SpendLimitRow: View {
    let spendLimit: SpendLimitStatus

    var body: some View {
        TimelineView(.periodic(from: .now, by: 60)) { context in
            LimitRowLayout(
                name: L("spendLimit.title", periodTitle),
                fraction: spendLimit.usedPercent / 100,
                percentText: percentString(spendLimit.usedPercent),
                caption: caption(now: context.date)
            )
            .help(limitDateString(spendLimit.resetsAt))
        }
    }

    private var periodTitle: String {
        switch spendLimit.period {
        case "daily": return L("limit.period.daily")
        case "weekly": return L("limit.period.weekly")
        case "monthly": return L("limit.period.monthly")
        default: return L("limit.period.unknown")
        }
    }

    private func caption(now: Date) -> String {
        if let used = spendLimit.usedUSD, let limit = spendLimit.limitUSD {
            return String(format: "$%.0f / $%.0f", used, limit)
        }
        return resetCaption(spendLimit.resetsAt, now: now)
    }
}

struct LimitRowLayout: View {
    let name: String
    let fraction: Double
    let percentText: String
    let caption: String

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text(name)
                    .font(Theme.body)
                Text(caption)
                    .font(Theme.caption)
                    .foregroundColor(.secondary)
                Spacer(minLength: 8)
                Text(L("limit.used", percentText))
                    .font(Theme.number)
                    .monospacedDigit()
            }
            .lineLimit(1)

            UsageBar(fraction: fraction)
        }
        .accessibilityElement(children: .combine)
    }
}

/// "resets in 1h 52m", with at most two units.
func resetCaption(_ date: Date, now: Date) -> String {
    var calendar = Calendar.current
    calendar.locale = LocalizationManager.shared.locale
    let formatter = DateComponentsFormatter()
    formatter.calendar = calendar
    formatter.allowedUnits = [.day, .hour, .minute]
    formatter.unitsStyle = .abbreviated
    formatter.maximumUnitCount = 2
    // Never "in 0m" during the last minute.
    let remaining = max(date.timeIntervalSince(now), 60)
    return L("limit.resetsIn", formatter.string(from: remaining) ?? limitDateString(date))
}

func percentString(_ percent: Double) -> String {
    "\(Int(percent.rounded()))%"
}

/// "5h", "7d", … derived from the window length.
func limitWindowTitle(minutes: Int) -> String {
    if minutes > 0, minutes % 1440 == 0 {
        return L("limit.windowDays", minutes / 1440)
    }
    if minutes > 0, minutes % 60 == 0 {
        return L("limit.windowHours", minutes / 60)
    }
    return L("limit.windowMinutes", minutes)
}

func limitDateString(_ date: Date) -> String {
    let formatter = DateFormatter()
    formatter.locale = LocalizationManager.shared.locale
    formatter.setLocalizedDateFormatFromTemplate("M d HH:mm")
    return formatter.string(from: date)
}

// MARK: - Bar chart

struct BarChartView: View {
    let data: [(label: String, value: Int, detail: String)]
    @State private var hoveredIndex: Int? = nil

    private var maxValue: Int {
        data.map(\.value).max() ?? 1
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .bottom, spacing: 4) {
                ForEach(Array(data.enumerated()), id: \.offset) { index, item in
                    VStack(spacing: 4) {
                        RoundedRectangle(cornerRadius: 3)
                            .fill(barColor(index: index, value: item.value))
                            .frame(height: barHeight(item.value))

                        Text(item.label)
                            .font(Theme.axis)
                            .foregroundColor(.secondary)
                            .lineLimit(1)
                    }
                    .frame(maxWidth: .infinity)
                    .contentShape(Rectangle())
                    .onHover { hovering in
                        hoveredIndex = hovering ? index : nil
                    }
                    .accessibilityElement()
                    .accessibilityLabel("\(item.detail) · \(formatTokenCount(item.value))")
                }
            }
            .frame(height: 124, alignment: .bottom)

            // Same place and wording as the line under the heatmap: the hovered
            // bar, or the latest one.
            if let index = hoveredIndex ?? data.indices.last, index < data.count {
                Text("\(data[index].detail) · \(formatTokenCount(data[index].value))")
                    .font(Theme.caption)
                    .foregroundColor(.secondary)
                    .lineLimit(1)
                    .padding(.top, 2)
            }
        }
    }

    private func barColor(index: Int, value: Int) -> Color {
        if value == 0 { return Theme.track }
        if let hoveredIndex, hoveredIndex != index { return Theme.accent.opacity(0.35) }
        return Theme.accent
    }

    private func barHeight(_ value: Int) -> CGFloat {
        guard maxValue > 0 else { return 3 }
        return max(3, CGFloat(value) / CGFloat(maxValue) * 104)
    }
}

// MARK: - Loading and empty states

struct LoadingStateView: View {
    var body: some View {
        VStack(spacing: 10) {
            ProgressView()
                .controlSize(.small)
            Text(L("loading.message"))
                .font(Theme.caption)
                .foregroundColor(.secondary)
        }
        .frame(maxWidth: .infinity, minHeight: 180)
    }
}

struct EmptyStateView: View {
    @ObservedObject var folderAccess: FolderAccessManager

    var body: some View {
        VStack(spacing: 14) {
            VStack(spacing: 5) {
                Text(L("empty.title"))
                    .font(Theme.stat)
                Text(L("empty.message"))
                    .font(Theme.caption)
                    .foregroundColor(.secondary)
            }
            .multilineTextAlignment(.center)

            Button(L("empty.action")) { folderAccess.requestFolderAccess() }
                .controlSize(.regular)
        }
        .frame(maxWidth: .infinity, minHeight: 160)
    }
}
