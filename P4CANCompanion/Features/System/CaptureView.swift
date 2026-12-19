import SwiftUI

/// baicyber 固件的独立抓包（`/api/capture/*`）：只记录设备收到的帧，绝不发送，不会影响车辆。
///
/// - `status` → `{on, cap, total, seq, busMask, idFilter, psram, startMs, uptimeMs}`
/// - `start?bus=ABC&id=0x3C2`（id 可省略）、`stop`、`clear`
/// - `frames?limit=30` → 最近 N 行 `{seq, ms, bus, id, dlc, hex}`
/// - `export.csv` → 整段环形缓冲（PSRAM 下最多 16384 行）
struct CaptureView: View {
    @EnvironmentObject private var environment: AppEnvironment
    @State private var buses: Set<String> = ["A", "B", "C"]
    @State private var idFilter = ""
    @State private var busy = false
    @State private var shareURL: URL?

    private var status: [String: P4JSON] { environment.endpointValue(P4Route.captureStatus)?.objectValue ?? [:] }
    private var rows: [P4JSON] { environment.endpointValue(P4Route.captureFrames)?.objectValue?["rows"]?.arrayValue ?? [] }
    private var running: Bool { status["on"]?.boolValue ?? false }

    var body: some View {
        List {
            Section {
                HStack {
                    Text(L10n.t("总线", "Buses"))
                    Spacer()
                    ForEach(["A", "B", "C"], id: \.self) { bus in
                        let on = buses.contains(bus)
                        Button(bus) {
                            if on { buses.remove(bus) } else { buses.insert(bus) }
                        }
                        .buttonStyle(.bordered)
                        .tint(on ? .accentColor : .secondary)
                        .accessibilityAddTraits(on ? .isSelected : [])
                    }
                }
                .disabled(running || busy)

                TextField(L10n.t("只抓某个 ID（如 0x3C2，可留空）", "Only one ID (e.g. 0x3C2, optional)"), text: $idFilter)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .font(.body.monospaced())
                    .disabled(running || busy)

                if running {
                    Button(L10n.t("停止抓包", "Stop capture"), role: .destructive) { Task { await command(P4Route.captureStop) } }
                        .disabled(busy)
                } else {
                    Button(L10n.t("开始抓包", "Start capture")) { Task { await start() } }
                        .disabled(busy || buses.isEmpty)
                }
                Button(L10n.t("导出 CSV", "Export CSV")) { Task { await export() } }
                    .disabled(busy || total == 0)
                Button(L10n.t("清空", "Clear"), role: .destructive) { Task { await command(P4Route.captureClear) } }
                    .disabled(busy || running || total == 0)
            } header: {
                Text(L10n.t("抓包", "Capture"))
            } footer: {
                Text(L10n.t("只读：只记录设备收到的帧，不发送任何东西，这一页的操作不会影响车。缓冲满了会覆盖最早的帧。",
                            "Read-only: records frames the device receives and transmits nothing, so nothing here can touch the car. When the buffer fills, the oldest frames are overwritten."))
            }

            Section(L10n.t("状态", "Status")) {
                LabeledContent(L10n.t("状态", "State"), value: running ? L10n.t("抓包中", "Capturing") : L10n.t("已停止", "Stopped"))
                LabeledContent(L10n.t("已记录 / 容量", "Recorded / capacity"), value: "\(total) / \(int(status["cap"]))")
                LabeledContent(L10n.t("总线 · 过滤", "Buses · filter"), value: filterText)
                if running, let start = status["startMs"]?.intValue, let now = status["uptimeMs"]?.intValue, now >= start {
                    LabeledContent(L10n.t("已运行", "Running for"), value: "\((now - start) / 1000) s")
                }
            }
            .font(.subheadline)

            if !rows.isEmpty {
                Section(L10n.t("最近 30 帧", "Latest 30 frames")) {
                    ForEach(Array(rows.reversed().enumerated()), id: \.offset) { _, row in
                        frameRow(row.objectValue ?? [:])
                    }
                }
            }
        }
        .listStyle(.insetGrouped)
        .p4ListStyle()
        .scrollContentBackground(.hidden)
        .background(Color.p4Background.ignoresSafeArea())
        .navigationTitle(L10n.t("抓包", "Packet Capture"))
        .navigationBarTitleDisplayMode(.inline)
        .overlay(alignment: .bottom) { ToastOverlay() }
        .sheet(item: Binding(get: { shareURL.map(CaptureExport.init) }, set: { if $0 == nil { shareURL = nil } })) { item in
            P4ShareSheet(items: [item.url])
        }
        .task { await poll() }
    }

    private var total: Int { int(status["total"]) }

    private var filterText: String {
        let mask = int(status["busMask"])
        let names = [(1, "A"), (2, "B"), (4, "C")].filter { mask & $0.0 != 0 }.map(\.1).joined()
        let id = int(status["idFilter"])
        return (names.isEmpty ? "—" : names) + " · " + (id == 0 ? L10n.t("全部 ID", "All IDs") : String(format: "0x%03X", id))
    }

    private func frameRow(_ row: [String: P4JSON]) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Text(row["bus"]?.stringValue ?? "?")
                .foregroundStyle(.secondary)
            Text(String(format: "%03X", int(row["id"])))
                .fontWeight(.semibold)
            Text(row["hex"]?.stringValue ?? "")
                .lineLimit(1)
                .minimumScaleFactor(0.7)
            Spacer(minLength: 0)
            Text("\(int(row["ms"]) % 100_000)")
                .foregroundStyle(.tertiary)
        }
        .font(.caption.monospaced())
    }

    private func start() async {
        var query = [P4Param("bus", ["A", "B", "C"].filter(buses.contains).joined())]
        let id = idFilter.trimmingCharacters(in: .whitespaces)
        if !id.isEmpty {
            let hex = id.lowercased().hasPrefix("0x") ? String(id.dropFirst(2)) : id
            guard (1...3).contains(hex.count), UInt16(hex, radix: 16).map({ $0 <= 0x7FF }) == true else {
                environment.toast = P4Toast(message: L10n.t("ID 要写成 11 位十六进制，比如 0x3C2", "Use an 11-bit hex ID such as 0x3C2"),
                                            style: .failure)
                return
            }
            query.append(P4Param("id", "0x" + hex.uppercased()))
        }
        await command(P4Route.captureStart, query)
    }

    private func command(_ path: String, _ query: [P4Param] = []) async {
        busy = true
        defer { busy = false }
        do {
            let reply = try await environment.api.post(path, query: query)
            environment.storeEndpoint(P4Route.captureStatus, reply)
            if let frames = try? await environment.api.get(P4Route.captureFrames, query: [P4Param("limit", "30")]) {
                environment.storeEndpoint(P4Route.captureFrames, frames)
            }
            Haptics.impact()
        } catch {
            environment.toast = P4Toast(message: AppEnvironment.friendly(error), style: .failure)
        }
    }

    private func export() async {
        busy = true
        defer { busy = false }
        do {
            let data = try await environment.api.downloadData(P4Route.captureCSV)
            let stamp = Int(Date().timeIntervalSince1970)
            let url = FileManager.default.temporaryDirectory.appendingPathComponent("P4-CAN_capture_\(stamp).csv")
            try data.write(to: url, options: .atomic)
            shareURL = url
        } catch {
            environment.toast = P4Toast(message: AppEnvironment.friendly(error), style: .failure)
        }
    }

    private func poll() async {
        while !Task.isCancelled {
            if !environment.isPollingPaused {
                await environment.refreshEndpoint(P4Route.captureStatus)
                // 抓包时才拉帧列表；停着的时候只在页面打开时拉一次。
                if running || environment.endpointValue(P4Route.captureFrames) == nil,
                   let frames = try? await environment.api.get(P4Route.captureFrames, query: [P4Param("limit", "30")]) {
                    environment.storeEndpoint(P4Route.captureFrames, frames)
                }
            }
            try? await Task.sleep(for: .seconds(1))
        }
    }

    private func int(_ value: P4JSON?) -> Int { Int(value?.intValue ?? 0) }
}

private struct CaptureExport: Identifiable {
    let url: URL
    var id: String { url.absoluteString }
}
