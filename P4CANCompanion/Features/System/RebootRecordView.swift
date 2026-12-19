import SwiftUI

/// baicyber lockfix1「重启记录」：P4 复位原因、复位历史，以及每秒一条的挡位 / 三路 CAN 采样。
///
/// - `GET /api/system/reboot-record` → `{bootCount, system:{lastResetReasonName, resetHistory:[{name, uptimeSec}]}, samples:[…], more, before}`
///   `more == true` 时用 `?before=<before>` 继续往前翻页（固件网页最多再翻 3 页）。
/// - `GET / POST /api/system/boot-diagnostics[?enabled=0|1]` → `{enabled, samples}`，开关下次上电生效。
struct RebootRecordView: View {
    @EnvironmentObject private var environment: AppEnvironment
    @State private var record: [String: P4JSON]?
    @State private var samples: [[String: P4JSON]] = []
    @State private var warning: String?
    @State private var loading = false
    @State private var failed = false
    @State private var bootDiag: [String: P4JSON]?
    @State private var shareURL: URL?

    private var system: [String: P4JSON] { record?["system"]?.objectValue ?? [:] }
    private var history: [[String: P4JSON]] { system["resetHistory"]?.arrayValue?.compactMap(\.objectValue) ?? [] }

    var body: some View {
        List {
            Section {
                if loading {
                    HStack { ProgressView(); Text(L10n.t("正在读取…", "Loading…")).foregroundStyle(.secondary) }
                } else if failed {
                    Label(L10n.t("读取失败，确认 P4 在线后刷新。", "Could not load. Make sure P4 is online, then refresh."),
                          systemImage: "exclamationmark.triangle").foregroundStyle(.p4Warn)
                } else if record != nil {
                    Text(analysis).font(.subheadline)
                }
            } header: {
                Text(L10n.t("分析", "Summary"))
            } footer: {
                Text(L10n.t("仅凭这些数据无法确认车机是否重启。采样保存在 P4 内存里，P4 模块自己重启会清空。",
                            "This data alone cannot confirm a head-unit restart. Samples live in P4 RAM and are cleared when the P4 module itself restarts."))
            }

            if !history.isEmpty {
                Section(L10n.t("P4 复位历史", "P4 reset history")) {
                    ForEach(Array(history.enumerated()), id: \.offset) { _, item in
                        LabeledContent(item["name"]?.stringValue ?? "—",
                                       value: L10n.t("前次运行 \(Int(item["uptimeSec"]?.intValue ?? 0)) 秒",
                                                     "Previous run \(Int(item["uptimeSec"]?.intValue ?? 0)) s"))
                    }
                }
                .font(.subheadline)
            }

            if !samples.isEmpty {
                Section(L10n.t("CAN 与挡位采样（每秒）", "CAN and gear samples (per second)")) {
                    ForEach(Array(samples.suffix(60).reversed().enumerated()), id: \.offset) { _, sample in
                        sampleRow(sample)
                    }
                }
            }

            if let bootDiag {
                Section {
                    Toggle(L10n.t("启动诊断采样", "Boot diagnostics"),
                           isOn: Binding(get: { bootDiag["enabled"]?.boolValue ?? false },
                                         set: { v in Task { await setBootDiag(v) } }))
                } footer: {
                    Text(L10n.t("本次已记录 \(Int(bootDiag["samples"]?.intValue ?? 0)) 条。开关下次上电生效。",
                                "\(Int(bootDiag["samples"]?.intValue ?? 0)) recorded this boot. Takes effect at next power-up."))
                }
            }
        }
        .listStyle(.insetGrouped)
        .p4ListStyle()
        .scrollContentBackground(.hidden)
        .background(Color.p4Background.ignoresSafeArea())
        .navigationTitle(L10n.t("重启记录", "Reboot Record"))
        .navigationBarTitleDisplayMode(.inline)
        .overlay(alignment: .bottom) { ToastOverlay() }
        .toolbar {
            ToolbarItemGroup(placement: .topBarTrailing) {
                Button { Task { await load() } } label: { Image(systemName: "arrow.clockwise") }
                    .disabled(loading)
                    .accessibilityLabel(L10n.t("刷新", "Refresh"))
                Button { export() } label: { Image(systemName: "square.and.arrow.up") }
                    .disabled(record == nil)
                    .accessibilityLabel(L10n.t("导出 JSON", "Export JSON"))
            }
        }
        .sheet(item: Binding(get: { shareURL.map(RebootExport.init) }, set: { if $0 == nil { shareURL = nil } })) { item in
            P4ShareSheet(items: [item.url])
        }
        // 绑定 isOnline：刚连上或连接密码刚登录时再读一遍，避免停在「读取失败」。
        .task(id: environment.isOnline) {
            guard record == nil || failed else { return }
            await load()
            bootDiag = try? await environment.api.get(P4Route.bootDiagnostics).objectValue
        }
    }

    private func sampleRow(_ s: [String: P4JSON]) -> some View {
        let t = Double(s["uptimeMs"]?.intValue ?? 0) / 1000
        let buses = (1...3).map { n -> String in
            let p = "can\(n)"
            return "\(n): RX \(int(s[p + "Rx"])) 拒\(int(s[p + "Rejected"])) BO\(int(s[p + "BusOff"])) 恢\(int(s[p + "Recoveries"]))"
        }
        return VStack(alignment: .leading, spacing: 2) {
            Text(String(format: "%.1fs · ", t) + (s["gear"]?.stringValue ?? "—"))
                .font(.caption.weight(.semibold).monospacedDigit())
            Text(buses.joined(separator: "  "))
                .font(.caption2.monospaced())
                .foregroundStyle(.secondary)
                .lineLimit(2)
        }
    }

    /// 和固件网页同一套结论：只看三路 CAN 的拒绝 / BUS OFF / 恢复计数是否在采样期间增长。
    private var analysis: String {
        let boots = int(record?["bootCount"])
        let reason = system["lastResetReasonName"]?.stringValue ?? L10n.t("未知", "unknown")
        var changes: [String] = []
        for bus in 1...3 {
            for (field, zh, en) in [("Rejected", "发送拒绝", "TX rejected"), ("BusOff", "BUS OFF", "BUS OFF"), ("Recoveries", "恢复", "recoveries")] {
                let key = "can\(bus)\(field)"
                let grew = zip(samples, samples.dropFirst()).contains { int($1[key]) > int($0[key]) }
                if grew { changes.append(L10n.t("CAN \(bus) \(zh)", "CAN \(bus) \(en)")) }
            }
        }
        let head = (warning ?? "") + L10n.t("P4 启动计数 \(boots)，最近复位原因 \(reason)。", "P4 boot count \(boots), last reset reason \(reason). ")
        if changes.isEmpty {
            return head + L10n.t("采样期间没有发送拒绝、BUS OFF 或恢复计数增加。", "No TX rejections, BUS OFF or recoveries increased during sampling.")
        }
        return head + L10n.t("采样期间计数增加：", "Counters increased: ") + changes.joined(separator: L10n.t("、", ", ")) + L10n.t("。", ".")
    }

    private func load() async {
        loading = true
        failed = false
        warning = nil
        defer { loading = false }
        guard let first = try? await environment.api.get(P4Route.rebootRecord).objectValue else {
            failed = true
            return
        }
        var all = first["samples"]?.arrayValue?.compactMap(\.objectValue) ?? []
        var page = first
        var pages = 0
        while page["more"]?.boolValue == true, pages < 3, let before = page["before"] {
            let cursor = before.stringValue ?? before.intValue.map(String.init) ?? ""
            guard let next = try? await environment.api.get(P4Route.rebootRecord, query: [P4Param("before", cursor)]).objectValue,
                  int(next["bootCount"]) == int(first["bootCount"]),
                  let older = next["samples"]?.arrayValue?.compactMap(\.objectValue) else {
                warning = L10n.t("较早采样未取全。", "Older samples are incomplete. ")
                break
            }
            all.insert(contentsOf: older, at: 0)
            page = next
            pages += 1
        }
        if page["more"]?.boolValue == true, warning == nil { warning = L10n.t("较早采样未取全。", "Older samples are incomplete. ") }
        record = first
        samples = all
    }

    private func setBootDiag(_ enabled: Bool) async {
        do {
            bootDiag = try await environment.api.post(P4Route.bootDiagnostics, query: [P4Param("enabled", enabled ? "1" : "0")]).objectValue
            Haptics.impact()
        } catch {
            environment.toast = P4Toast(message: AppEnvironment.friendly(error), style: .failure)
        }
    }

    private func export() {
        guard var report = record else { return }
        report["samples"] = .array(samples.map(P4JSON.object))
        report["exportedAt"] = .string(ISO8601DateFormatter().string(from: Date()))
        report["analysis"] = .string(analysis)
        do {
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            let data = try encoder.encode(P4JSON.object(report))
            let url = FileManager.default.temporaryDirectory.appendingPathComponent("P4-CAN-reboot-record.json")
            try data.write(to: url, options: .atomic)
            shareURL = url
        } catch {
            environment.toast = P4Toast(message: AppEnvironment.friendly(error), style: .failure)
        }
    }

    private func int(_ value: P4JSON?) -> Int { Int(value?.intValue ?? 0) }
}

private struct RebootExport: Identifiable {
    let url: URL
    var id: String { url.absoluteString }
}

/// 系统页一行：模块总开关（P 挡停用 / 恢复车控，蓝牙与诊断仍可用）。
struct ModuleSwitchRow: View {
    @EnvironmentObject private var environment: AppEnvironment
    @State private var enabled: Bool?
    @State private var busy = false
    @State private var confirming = false
    @State private var error: String?

    var body: some View {
        Button { confirming = enabled != nil } label: {
            IconRow(title: L10n.t("模块总开关", "Module switch"), subtitle: subtitle,
                    systemImage: "power", tint: enabled == false ? P4Palette.red : P4Palette.green)
        }
        .buttonStyle(.plain)
        .disabled(busy || enabled == nil)
        .task(id: environment.isOnline) { if enabled == nil { await refresh(nil) } }
        .confirmationDialog(enabled == true ? L10n.t("在 P 挡停用模块车控？", "Disable vehicle control in Park?")
                                            : L10n.t("在 P 挡恢复模块车控？", "Re-enable vehicle control in Park?"),
                            isPresented: $confirming, titleVisibility: .visible) {
            Button(enabled == true ? L10n.t("停用", "Disable") : L10n.t("启用", "Enable"),
                   role: enabled == true ? .destructive : nil) {
                Task { await refresh(!(enabled ?? true)) }
            }
            Button(L10n.t("取消", "Cancel"), role: .cancel) {}
        } message: {
            Text(L10n.t("停用后模块不再发任何车控帧，蓝牙和诊断照常可用。需要在 P 挡操作。",
                        "When disabled the module sends no vehicle-control frames; Bluetooth and diagnostics keep working. Requires Park."))
        }
    }

    private var subtitle: String {
        if let error { return error }
        switch enabled {
        case true?: return L10n.t("已启用 · 点按可在 P 挡停用", "Enabled · tap to disable in Park")
        case false?: return L10n.t("已停用 · 蓝牙与诊断仍可用", "Disabled · Bluetooth and diagnostics still work")
        case nil: return L10n.t("读取中…", "Loading…")
        }
    }

    private func refresh(_ want: Bool?) async {
        busy = true
        defer { busy = false }
        do {
            let result: P4JSON
            if let want {
                result = try await environment.api.post(P4Route.moduleSwitch, query: [P4Param("enabled", want ? "1" : "0")])
            } else {
                result = try await environment.api.get(P4Route.moduleSwitch)
            }
            guard let value = result.objectValue?["enabled"]?.boolValue else {
                error = L10n.t("没有读到模块状态", "Could not read module state")
                return
            }
            enabled = value
            error = nil
            if want != nil { Haptics.success() }
        } catch {
            self.error = AppEnvironment.friendly(error)
        }
    }
}
