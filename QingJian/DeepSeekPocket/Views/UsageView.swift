import SwiftUI

// Daily use as a grid of weeks, darker on busier days, like the Claude Code and Codex stats.
@MainActor
struct UsageCalendarView: View {
    let ledger: UsageLedger
    var showsDetailLink: Bool = true
    @State private var selected = Date()
    @State private var revealed = false
    @Environment(\.accessibilityReduceMotion) private var reduced
    private let calendar: Calendar = {
        var value = Calendar(identifier: .gregorian)
        value.firstWeekday = 2
        return value
    }()
    private let cell: CGFloat = 13, gap: CGFloat = 3, labelWidth: CGFloat = 16

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 0) {
                stat("今天", ledger.day(Date(), calendar: calendar))
                Rectangle().fill(Ink.line).frame(width: 0.5, height: 34).padding(.horizontal, 14)
                stat("本月", ledger.month(containing: Date(), calendar: calendar))
            }
            GeometryReader { proxy in
                grid(weeks: max(8, min(26, Int((proxy.size.width - labelWidth) / (cell + gap)))))
            }
            .frame(height: 16 + 7 * cell + 6 * gap)
            .opacity(revealed ? 1 : 0)
            .onAppear { withAnimation(reduced ? Motion.fade : Motion.Appearance.calendar) { revealed = true } }
            HStack(spacing: 3) {
                Spacer()
                Text("少")
                ForEach(0..<5, id: \.self) { shade($0).frame(width: 10, height: 10).clipShape(RoundedRectangle(cornerRadius: 2)) }
                Text("多")
            }.font(TypeScale.ui(10)).foregroundStyle(Ink.ink3)
            let day = ledger.day(selected, calendar: calendar)
            HStack(spacing: Space.s) {
                Text(selected.formatted(.dateTime.month().day().weekday(.abbreviated))).fontWeight(.semibold)
                if day.cost > 0 {
                    Text("\(day.tokens.formatted()) tokens · \(Pricing.label(day.cost)) · \(day.requests) 次").foregroundStyle(Ink.ink2)
                } else {
                    Text("\(day.tokens.formatted()) tokens · \(day.requests) 次").foregroundStyle(Ink.ink2)
                }
            }
            .font(TypeScale.caption).monospacedDigit()
            .contentTransition(reduced ? .opacity : .numericText())
            .animation(reduced ? Motion.fade : Motion.snappy, value: selected)
            .padding(.top, 10).overlay(alignment: .top) { InkRule() }
            .accessibilityIdentifier("usage-selected-day")
            HStack(alignment: .top) {
                fact("连续使用", "\(ledger.streak(endingAt: Date(), calendar: calendar)) 天")
                Spacer()
                fact("最多的一天", ledger.busiestDay.map(shortDay) ?? "—")
                Spacer()
                fact("常用模型", ledger.favouriteModel?.title ?? "—")
            }
            if showsDetailLink {
                NavigationLink {
                    UsageDetailsView(ledger: ledger)
                } label: {
                    Label("查看明细与导出", systemImage: "list.bullet.rectangle")
                        .font(TypeScale.ui(14, weight: .semibold))
                }
                .padding(.top, Space.xs)
            }
        }
        .padding(.vertical, 6)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("usage-calendar")
    }

    private func grid(weeks: Int) -> some View {
        let today = calendar.startOfDay(for: Date())
        let thisWeek = calendar.dateInterval(of: .weekOfYear, for: today)?.start ?? today
        let starts = (0..<weeks).compactMap { calendar.date(byAdding: .day, value: -7 * (weeks - 1 - $0), to: thisWeek) }
        let peak = starts.flatMap { start in (0..<7).compactMap { calendar.date(byAdding: .day, value: $0, to: start) } }
            .map { ledger.day($0, calendar: calendar).tokens }.max() ?? 0
        return VStack(alignment: .leading, spacing: Space.xs) {
            HStack(spacing: gap) {
                Color.clear.frame(width: labelWidth - gap, height: 12)
                ForEach(Array(starts.enumerated()), id: \.offset) { index, start in
                    let month = calendar.component(.month, from: start)
                    let previous = index > 0 ? calendar.component(.month, from: starts[index - 1]) : nil
                    Text(previous != month ? "\(month)月" : "").font(TypeScale.serif(9)).foregroundStyle(Ink.ink3)
                        .fixedSize().frame(width: cell, height: 12, alignment: .leading)
                }
            }
            HStack(alignment: .top, spacing: gap) {
                VStack(alignment: .leading, spacing: gap) {
                    ForEach(Array(["一", "", "三", "", "五", "", "日"].enumerated()), id: \.offset) { _, label in
                        Text(label).font(TypeScale.serif(9)).foregroundStyle(Ink.ink3).frame(height: cell)
                    }
                }.frame(width: labelWidth - gap, alignment: .leading)
                ForEach(starts, id: \.self) { start in
                    VStack(spacing: gap) {
                        ForEach(0..<7, id: \.self) { offset in
                            let date = calendar.date(byAdding: .day, value: offset, to: start) ?? start
                            if date > today {
                                Color.clear.frame(width: cell, height: cell)
                            } else {
                                let tokens = ledger.day(date, calendar: calendar).tokens
                                shade(UsageLedger.level(tokens, peak: peak))
                                    .frame(width: cell, height: cell)
                                    .clipShape(RoundedRectangle(cornerRadius: 3))
                                    .overlay {
                                        if calendar.isDate(date, inSameDayAs: selected) {
                                            RoundedRectangle(cornerRadius: 3).stroke(Ink.ink, lineWidth: 1.5).padding(-1.5)
                                        }
                                    }
                                    .onTapGesture { if !calendar.isDate(selected, inSameDayAs: date) { Haptic.select() }; withAnimation(reduced ? Motion.fade : Motion.snappy) { selected = date } }
                                    .accessibilityLabel("\(date.formatted(date: .abbreviated, time: .omitted))，\(tokens) tokens")
                            }
                        }
                    }
                }
            }
        }
    }

    private func shade(_ level: Int) -> Color {
        switch level {
        case 0: return Ink.ink.opacity(0.07)
        case 1: return Ink.seal.opacity(0.25)
        case 2: return Ink.seal.opacity(0.48)
        case 3: return Ink.seal.opacity(0.72)
        default: return Ink.seal
        }
    }

    private func stat(_ title: String, _ usage: DayUsage) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(title).font(TypeScale.tiny).foregroundStyle(Ink.ink3)
            HStack(alignment: .firstTextBaseline, spacing: 5) {
                Text(compact(revealed ? usage.tokens : 0)).modifier(SourceCountMotion(count: revealed ? usage.tokens : 0)).font(TypeScale.ui(20, weight: .semibold)).monospacedDigit()
                if usage.cost > 0 {
                    Text(Pricing.label(usage.cost)).font(TypeScale.tiny).foregroundStyle(Ink.ink3).monospacedDigit()
                }
            }
        }
    }

    private func fact(_ title: String, _ value: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title).font(TypeScale.tiny).foregroundStyle(Ink.ink3)
            Text(value).font(TypeScale.ui(13, weight: .semibold))
        }
    }

    private func compact(_ tokens: Int) -> String {
        if tokens >= 1_000_000 { return String(format: "%.2fM", Double(tokens) / 1_000_000) }
        if tokens >= 1_000 { return String(format: "%.1fK", Double(tokens) / 1_000) }
        return "\(tokens)"
    }

    private func shortDay(_ key: String) -> String {
        let parts = key.split(separator: "-")
        guard parts.count == 3, let month = Int(parts[1]), let day = Int(parts[2]) else { return key }
        return "\(month) 月 \(day) 日"
    }
}

// Direct top-level Usage screen combining the activity calendar and full DeepSeek + ChatGPT breakdown.
@MainActor
struct UsageDashboardView: View {
    @EnvironmentObject private var store: AppStore
    var body: some View {
        let ledger = store.enrichedUsageLedger
        List {
            Group {
                Section {
                    UsageCalendarView(ledger: ledger)
                } header: { Text("活跃日历") } footer: {
                    Text("按天记录所有请求：回答、猜你回复、思考翻译和项目记忆。删除对话不会改变这里的记录。")
                }
            }.claudeCardRow()
        }
        .claudeGroupedListStyle()
        .navigationTitle("用量明细")
        .navigationBarTitleDisplayMode(.inline)
    }
}

// A local view of the existing daily ledger; exporting never sends a request.
@MainActor
struct UsageDetailsView: View {
    let ledger: UsageLedger
    @Environment(\.accessibilityReduceMotion) private var reduced
    @State private var period = UsagePeriod.week
    @State private var now = Date()
    @State private var exportURL: URL?
    @State private var showingExport = false
    @State private var exportError: String?

    private enum UsagePeriod: String, CaseIterable, Identifiable {
        case week = "近7天", month = "本月", recent = "近30天", all = "全部"
        var id: String { rawValue }
    }

    private struct Record: Identifiable {
        let key: String
        let usage: DayUsage
        var id: String { key }
    }

    private var calendar: Calendar {
        var value = Calendar(identifier: .gregorian)
        value.timeZone = .autoupdatingCurrent
        return value
    }

    private var records: [Record] {
        let today = calendar.startOfDay(for: now)
        let start: Date?
        switch period {
        case .week: start = calendar.date(byAdding: .day, value: -6, to: today)
        case .month: start = calendar.dateInterval(of: .month, for: today)?.start
        case .recent: start = calendar.date(byAdding: .day, value: -29, to: today)
        case .all: start = nil
        }
        return ledger.days.compactMap { key, usage -> Record? in
            let parts = key.split(separator: "-")
            guard parts.count == 3, let year = Int(parts[0]), let month = Int(parts[1]), let day = Int(parts[2]),
                  let date = calendar.date(from: DateComponents(year: year, month: month, day: day)),
                  UsageLedger.key(for: date, calendar: calendar) == key,
                  date <= today, start.map({ date >= $0 }) ?? true else { return nil }
            return Record(key: key, usage: usage)
        }.sorted { $0.key > $1.key }
    }

    private var total: DayUsage { records.map(\.usage).reduce(DayUsage(), +) }

    var body: some View {
        List {
            Group {
            Section {
                UsageCalendarView(ledger: ledger, showsDetailLink: false)
            } header: {
                Text("每日活跃日历（点击方格查看当天用量）")
            }

            Section {
                Picker("日期范围", selection: $period.selectionFeedback()) {
                    ForEach(UsagePeriod.allCases) { Text($0.rawValue).tag($0) }
                }
                .pickerStyle(.segmented)
                .accessibilityIdentifier("usage-period")
            }

            Section {
                let gptReq = total.chatGPTRequests ?? 0
                let gptFresh = total.chatGPTInputTokens ?? 0
                let gptCached = total.chatGPTCachedTokens ?? 0
                let gptOutput = total.chatGPTOutputTokens ?? 0
                LabeledContent("订阅对话次数", value: "\(gptReq.formatted()) 次")
                LabeledContent("新输入（未命中缓存）", value: "\(gptFresh.formatted()) tokens")
                LabeledContent("缓存命中") {
                    if let rate = total.chatGPTCacheHitRate {
                        Text("\(gptCached.formatted()) tokens · \(Int(round(rate * 100)))%")
                            .foregroundStyle(Ink.ink2)
                    } else {
                        Text("\(gptCached.formatted()) tokens")
                            .foregroundStyle(Ink.ink2)
                    }
                }
                LabeledContent("实际输出（含思考）", value: "\(gptOutput.formatted()) tokens")
                LabeledContent("折算等效输出参考", value: "\(total.chatGPTEquivalentOutputTokens.formatted()) tokens")
                Link("去 ChatGPT 官网查看实时周额度", destination: URL(string: "https://chatgpt.com/settings/usage")!)
                    .font(TypeScale.note)
            } header: { Text("ChatGPT 订阅（\(period.rawValue)）") } footer: {
                Text("缓存命中的算力开销通常只有普通输入的约 1 折，实际最吃额度的是输出与深度思考。「折算等效输出参考」按缓存 0.1×、新输入 0.25×、输出 1× 粗略折算，方便你直观感受聊天在周额度里占多少分量；精确剩余百分比请以官网为准。")
            }
            .monospacedDigit()
            .contentTransition(reduced ? .opacity : .numericText())
            .animation(reduced ? Motion.fade : Motion.snappy, value: period)

            Section("\(period.rawValue)全平台合计") {
                LabeledContent("总用量", value: "\(total.tokens.formatted()) tokens")
                LabeledContent("总请求数", value: "\(total.requests.formatted()) 次")
                LabeledContent("DeepSeek 估算花费", value: Pricing.label(total.cost))
                LabeledContent("有记录的日期", value: "\(records.count) 天")
            }
            .monospacedDigit()
            .contentTransition(reduced ? .opacity : .numericText())
            .animation(reduced ? Motion.fade : Motion.snappy, value: period)

            Section {
                LabeledContent("DeepSeek Flash", value: "\(total.flashTokens.formatted()) tokens")
                LabeledContent("DeepSeek Pro", value: "\(total.proTokens.formatted()) tokens")
                if total.chatGPTTotalTokens > 0 {
                    LabeledContent("ChatGPT 订阅", value: "\(total.chatGPTTotalTokens.formatted()) tokens")
                }
                if let tokens = total.colabTokens, tokens > 0 {
                    LabeledContent("Colab · 免费", value: "\(tokens.formatted()) tokens")
                }
                if let compat = total.compatibleTokens, compat > 0 {
                    LabeledContent("其他模型（兼容端点）", value: "\(compat.formatted()) tokens")
                }
                let other = unclassified(total)
                if other > 0 {
                    LabeledContent("其他 / 搜索 / 旧记录", value: "\(other.formatted()) tokens")
                }
            } header: { Text("按模型分布") } footer: {
                Text("花费仅统计 DeepSeek 按量付费的估算人民币金额，实际扣费以服务商账单为准。")
            }
            .monospacedDigit()
            .contentTransition(reduced ? .opacity : .numericText())
            .animation(reduced ? Motion.fade : Motion.snappy, value: period)

            Section {
                if records.isEmpty {
                    ContentUnavailableView("这段时间还没有记录", systemImage: "calendar", description: Text("可以切换到「全部」查看更早的用量。"))
                } else {
                    ForEach(records) { record in
                        VStack(alignment: .leading, spacing: 5) {
                            HStack {
                                Text(record.key).fontWeight(.semibold)
                                Spacer()
                                if record.usage.cost > 0 {
                                    Text(Pricing.label(record.usage.cost)).foregroundStyle(Ink.ink2)
                                } else if (record.usage.chatGPTRequests ?? 0) > 0 {
                                    Text("订阅额度").font(TypeScale.tiny).foregroundStyle(Ink.ink3)
                                }
                            }
                            Text("\(record.usage.tokens.formatted()) tokens · \(record.usage.requests.formatted()) 次请求")
                                .font(TypeScale.caption).foregroundStyle(Ink.ink3)
                            if (record.usage.chatGPTRequests ?? 0) > 0 {
                                let hitText = record.usage.chatGPTCacheHitRate.map { " · 缓存 \(Int(round($0 * 100)))%" } ?? ""
                                Text("GPT：新入 \((record.usage.chatGPTInputTokens ?? 0).formatted()) · 缓存 \((record.usage.chatGPTCachedTokens ?? 0).formatted())\(hitText) · 输出 \((record.usage.chatGPTOutputTokens ?? 0).formatted())")
                                    .font(TypeScale.tiny).foregroundStyle(Ink.ink3)
                            }
                        }
                        .monospacedDigit()
                        .contentTransition(reduced ? .opacity : .numericText())
                        .animation(reduced ? Motion.fade : Motion.snappy, value: period)
                        .padding(.vertical, 3)
                    }
                }
            } header: { Text("逐日明细") } footer: {
                Text("按记录时的本地日期统计，仅显示已有记录。导出当前范围的逐日汇总，不含聊天正文、API Key 或登录信息。")
            }
            Section {
                Button(action: exportCSV) { Label("导出当前范围 CSV", systemImage: "square.and.arrow.up") }
                    .disabled(records.isEmpty)
                    .accessibilityIdentifier("usage-export-csv")
            }
            }.claudeCardRow()
        }
        .claudeGroupedListStyle()
        .navigationTitle("用量明细")
        .navigationBarTitleDisplayMode(.inline)
        .onAppear { now = Date() }
        .sheet(isPresented: $showingExport) {
            if let url = exportURL { ShareSheet(items: [url]) }
        }
        .alert("暂时无法导出", isPresented: Binding(get: { exportError != nil }, set: { if !$0 { exportError = nil } })) {
            Button("知道了") { exportError = nil }
        } message: { Text(exportError ?? "") }
    }

    private func unclassified(_ usage: DayUsage) -> Int {
        max(0, usage.tokens - usage.flashTokens - usage.proTokens - (usage.colabTokens ?? 0) - (usage.compatibleTokens ?? 0) - usage.chatGPTTotalTokens)
    }

    private func exportCSV() {
        let rows = records
        guard !rows.isEmpty else { return }
        let aggregate = rows.map(\.usage).reduce(DayUsage(), +)
        var lines = ["日期,总 tokens,请求数,估算花费（CNY）,Flash tokens,Pro tokens,ChatGPT 新输入,ChatGPT 缓存命中,ChatGPT 输出,其他 tokens,Colab tokens"]
        lines += rows.reversed().map { csvLine($0.key, usage: $0.usage) }
        lines.append(csvLine("合计", usage: aggregate))
        do {
            let folder = FileManager.default.temporaryDirectory.appendingPathComponent("Sermo-usage-\(UUID().uuidString)", isDirectory: true)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            let day = UsageLedger.key(for: now, calendar: calendar)
            let url = folder.appendingPathComponent("Sermo-用量-\(period.rawValue)-\(day).csv")
            // BOM lets Excel recognize Chinese headers; CRLF keeps each day on one row.
            try ("\u{FEFF}" + lines.joined(separator: "\r\n") + "\r\n").write(to: url, atomically: true, encoding: .utf8)
            exportURL = url
            showingExport = true
        } catch {
            exportError = "未能生成用量文件：\(error.localizedDescription)"
        }
    }

    private func csvLine(_ label: String, usage: DayUsage) -> String {
        let cost = String(format: "%.6f", locale: Locale(identifier: "en_US_POSIX"), usage.cost)
        return "\(label),\(usage.tokens),\(usage.requests),\(cost),\(usage.flashTokens),\(usage.proTokens),\(usage.chatGPTInputTokens ?? 0),\(usage.chatGPTCachedTokens ?? 0),\(usage.chatGPTOutputTokens ?? 0),\(unclassified(usage)),\(usage.colabTokens ?? 0)"
    }
}
