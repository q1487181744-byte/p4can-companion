import SwiftUI

// baicyber/P4can-No-Reboot（v3.29.3 分支）专有功能：座椅调节 / 记忆、无限距离召唤。
//
// 状态都在 `/api/feifan/status` 里（`seat`、`sru` 两个对象），写开关走
// `/api/feifan/config?id=…&value=0|1`，座椅动作走 `/api/seat/action`。
// 字段名取自固件 OTA 包内嵌网页与字符串表（v3.29.3-ble9）。

/// 写 `/api/feifan/config`：`id` + `value`，固件回 `effect: applied` 才算真的生效。
@MainActor
func feifanSet(_ environment: AppEnvironment, id: String, on: Bool) async -> Bool {
    do {
        let reply = try await environment.api.post(P4Route.feifanConfig,
                                                   query: [P4Param("id", id), P4Param("value", on ? "1" : "0")])
        await environment.refreshEndpoint(P4Route.feifanStatus)
        let effect = reply.objectValue?["effect"]?.stringValue
        if effect != nil, effect != "applied" {
            environment.toast = P4Toast(message: L10n.t("已保存，但固件未应用（\(effect ?? "")）",
                                                        "Saved but not applied (\(effect ?? ""))"),
                                        style: .info)
        }
        Haptics.impact()
        return true
    } catch {
        environment.toast = P4Toast(message: AppEnvironment.friendly(error), style: .failure)
        return false
    }
}

// MARK: - 座椅调节 / 记忆

struct SeatControlView: View {
    @EnvironmentObject private var environment: AppEnvironment
    @State private var side: Side = .passenger
    @State private var holding: Axis?
    @State private var busy = false
    @State private var hint: String?

    enum Side: String, CaseIterable, Identifiable {
        case passenger, driver
        var id: String { rawValue }
        /// `/api/seat/action` 的 side 参数
        var param: String { self == .driver ? "L" : "R" }
        /// 状态 JSON 的键
        var key: String { self == .driver ? "left" : "right" }
        var title: String { self == .driver ? L10n.t("主驾", "Driver") : L10n.t("副驾", "Passenger") }
    }

    /// 0x4F3 里左右各占 8 个位：主驾 2/3/6/7 + 10/11/14/15，副驾 0/1/4/5 + 8/9/12/13（与固件网页一致）。
    enum Axis: String, CaseIterable, Identifiable {
        case trackF, trackB, backF, backB, liftUp, liftDown, tiltUp, tiltDown
        // 腰托（baicyber exp1）：0x4F3 byte2，按 uint32 bit16..23 传给固件，同样走 action=move
        case lumbarUp, lumbarDown, lumbarOut, lumbarIn
        var id: String { rawValue }

        static let seatAxes: [Axis] = [.trackF, .trackB, .backF, .backB, .liftUp, .liftDown, .tiltUp, .tiltDown]
        static let lumbarAxes: [Axis] = [.lumbarUp, .lumbarDown, .lumbarOut, .lumbarIn]

        func mask(_ side: Side) -> Int {
            switch (self, side) {
            case (.trackF, .driver): return 0x04
            case (.trackB, .driver): return 0x08
            case (.backF, .driver): return 0x80
            case (.backB, .driver): return 0x40
            case (.tiltUp, .driver): return 0x400
            case (.tiltDown, .driver): return 0x800
            case (.liftUp, .driver): return 0x4000
            case (.liftDown, .driver): return 0x8000
            case (.trackF, .passenger): return 0x01
            case (.trackB, .passenger): return 0x02
            case (.backF, .passenger): return 0x20
            case (.backB, .passenger): return 0x10
            case (.tiltUp, .passenger): return 0x100
            case (.tiltDown, .passenger): return 0x200
            case (.liftUp, .passenger): return 0x1000
            case (.liftDown, .passenger): return 0x2000
            // 主驾 up 0x01 / down 0x02 / in 0x10 / out 0x20（<<16），副驾整体再 <<2
            case (.lumbarUp, .driver): return 0x10000
            case (.lumbarDown, .driver): return 0x20000
            case (.lumbarIn, .driver): return 0x100000
            case (.lumbarOut, .driver): return 0x200000
            case (.lumbarUp, .passenger): return 0x40000
            case (.lumbarDown, .passenger): return 0x80000
            case (.lumbarIn, .passenger): return 0x400000
            case (.lumbarOut, .passenger): return 0x800000
            }
        }

        var title: String {
            switch self {
            case .trackF: return L10n.t("向前", "Forward")
            case .trackB: return L10n.t("向后", "Back")
            case .backF: return L10n.t("靠背直立", "Upright")
            case .backB: return L10n.t("靠背后仰", "Recline")
            case .liftUp: return L10n.t("升高", "Up")
            case .liftDown: return L10n.t("降低", "Down")
            case .tiltUp: return L10n.t("坐垫上翘", "Tilt up")
            case .tiltDown: return L10n.t("坐垫下压", "Tilt down")
            case .lumbarUp: return L10n.t("腰托上", "Lumbar up")
            case .lumbarDown: return L10n.t("腰托下", "Lumbar down")
            case .lumbarOut: return L10n.t("顶出", "Lumbar out")
            case .lumbarIn: return L10n.t("收回", "Lumbar in")
            }
        }

        var icon: String {
            switch self {
            case .trackF: return "arrow.up"
            case .trackB: return "arrow.down"
            case .backF: return "arrow.up.left"
            case .backB: return "arrow.down.right"
            case .liftUp: return "arrow.up.to.line"
            case .liftDown: return "arrow.down.to.line"
            case .tiltUp: return "arrow.uturn.up"
            case .tiltDown: return "arrow.uturn.down"
            case .lumbarUp: return "chevron.up"
            case .lumbarDown: return "chevron.down"
            case .lumbarOut: return "plus.circle"
            case .lumbarIn: return "minus.circle"
            }
        }
    }

    private var seat: [String: P4JSON] {
        environment.endpointValue(P4Route.feifanStatus)?.objectValue?["seat"]?.objectValue ?? [:]
    }
    private var current: [String: P4JSON] { seat[side.key]?.objectValue ?? [:] }
    private var supported: Bool { seat["supported"]?.boolValue ?? false }
    private var autoRecall: Bool { seat["autoEnabled"]?.boolValue ?? false }
    private var returnUnoccupied: Bool { seat["returnUnoccupied"]?.boolValue ?? false }

    var body: some View {
        List {
            if seat.isEmpty {
                Section {
                    Label(L10n.t("等待固件上报座椅状态…", "Waiting for seat status…"), systemImage: "hourglass")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
            } else if !supported {
                Section {
                    Label(L10n.t("当前车型只能观测，不能控制座椅（Model Y L 不支持）。",
                                 "This profile can only observe seats (not supported on Model Y L)."),
                          systemImage: "eye")
                        .font(.footnote)
                        .foregroundStyle(.p4Warn)
                }
            }

            Section {
                Picker(L10n.t("座椅", "Seat"), selection: $side) {
                    ForEach(Side.allCases) { Text($0.title).tag($0) }
                }
                .pickerStyle(.segmented)

                LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())], spacing: 10) {
                    ForEach(Axis.seatAxes) { axis in
                        holdButton(axis)
                    }
                }
                .padding(.vertical, 4)
            } header: {
                Text(L10n.t("调节", "Adjust"))
            } footer: {
                Text(hint ?? L10n.t("按住方向键移动，松手即停。没反应先看下方 0x4F3 帧数。一按座椅上的实体按钮，固件就会让位。",
                                    "Press and hold to move; release to stop. If nothing moves, check the 0x4F3 frame count below. Pressing a physical seat button makes the firmware yield."))
            }

            if current["lumbarMask"] != nil {
                Section {
                    LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())], spacing: 10) {
                        ForEach(Axis.lumbarAxes) { axis in holdButton(axis) }
                    }
                    .padding(.vertical, 4)
                } header: {
                    Text(L10n.t("腰托", "Lumbar"))
                } footer: {
                    Text(L10n.t("按住调节，松手即停。", "Press and hold; release to stop."))
                }

                Section {
                    ForEach(Self.massageModes, id: \.mode) { item in
                        Button {
                            Task { await massage(item.mode) }
                        } label: {
                            HStack {
                                Text(L10n.t(item.zh, item.en))
                                Spacer()
                                if massageMode == item.mode {
                                    Image(systemName: "waveform").foregroundStyle(Color.accentColor)
                                }
                            }
                        }
                    }
                    if massageMode != 0 {
                        Button(L10n.t("停止按摩", "Stop massage"), role: .destructive) { Task { await massage(0) } }
                    }
                } header: {
                    Text(L10n.t("按摩", "Massage"))
                } footer: {
                    Text(massageFooter)
                }
                .disabled(busy || !supported)
            }

            Section {
                Button(L10n.t("保存「有人」位置", "Save occupied position")) { Task { await act("save", slot: "occ") } }
                Button(L10n.t("保存「无人」位置", "Save unoccupied position")) { Task { await act("save", slot: "unocc") } }
                Button(L10n.t("回到「有人」位置", "Recall occupied position")) { Task { await act("recall", slot: "occ") } }
                Button(L10n.t("回到「无人」位置", "Recall unoccupied position")) { Task { await act("recall", slot: "unocc") } }
                Button(L10n.t("停止座椅", "Stop seat"), role: .destructive) { Task { await act("stop", slot: nil) } }
            } header: {
                Text(L10n.t("记忆位", "Memory"))
            }
            .disabled(busy || !supported)

            Section {
                Toggle(L10n.t("有人上车自动回位", "Auto recall when occupied"),
                       isOn: Binding(get: { autoRecall }, set: { value in
                           Task { busy = true; _ = await feifanSet(environment, id: "seatAuto", on: value); busy = false }
                       }))
                Toggle(L10n.t("下车后退回「无人」位", "Return when unoccupied"),
                       isOn: Binding(get: { returnUnoccupied }, set: { value in
                           Task { busy = true; _ = await feifanSet(environment, id: "seatRet", on: value); busy = false }
                       }))
            } header: {
                Text(L10n.t("自动", "Automatic"))
            } footer: {
                Text(L10n.t("只对副驾、只在 P 档。自动回位要同时检测到有人和系上安全带；退回要解开安全带且座位空 1.5 秒。每次最多动 25 秒。",
                            "Passenger seat and Park only. Recall needs occupancy and a fastened belt together; return needs the belt released and the seat empty for 1.5 s. Each move is capped at 25 s."))
            }
            .disabled(busy || !supported)

            Section(L10n.t("状态", "Status")) {
                LabeledContent(L10n.t("位置 主 / 副", "Position L / R"),
                               value: "\(axes(seat["left"]?.objectValue?["pos"])) · \(axes(seat["right"]?.objectValue?["pos"]))")
                LabeledContent(L10n.t("0x4F3 / 0x4E2 / 0x4E3", "0x4F3 / 0x4E2 / 0x4E3"),
                               value: "\(int(seat["rx4f3"])) / \(int(seat["rxStatusL"])) / \(int(seat["rxStatusR"]))")
                LabeledContent(L10n.t("模板", "Template"),
                               value: seat["tmplSeen"]?.boolValue == true
                                   ? "\(int(seat["tmplAgeMs"])) ms" : L10n.t("未见", "Not seen"))
                LabeledContent(L10n.t("副驾占位 / 安全带", "Occupancy / belt"), value: restraintText)
                LabeledContent(L10n.t("动作 · 结果", "Action · result"), value: actionText)
                LabeledContent(L10n.t("发送 成功 / 失败 / 让位", "TX ok / fail / yield"),
                               value: "\(int(current["txOk"])) / \(int(current["txFail"])) / \(int(current["yields"]))")
                LabeledContent(L10n.t("已存位置", "Saved slots"), value: slotText)
                if let mask = current["lumbarMask"]?.intValue {
                    LabeledContent(L10n.t("腰托掩码", "Lumbar mask"), value: String(format: "0x%02X", Int(mask)))
                }
            }
            .font(.subheadline)
        }
        .listStyle(.insetGrouped)
        .p4ListStyle()
        .p4ContentMargins(.bottom, 28)
        .scrollContentBackground(.hidden)
        .background(Color.p4Background.ignoresSafeArea())
        .navigationTitle(L10n.t("座椅调节", "Seat Control"))
        .navigationBarTitleDisplayMode(.inline)
        .overlay(alignment: .bottom) { ToastOverlay() }
        .task { await poll() }
        .task(id: holding) { await keepMoving() }
        .onDisappear { if holding != nil { holding = nil; Task { await stop() } } }
    }

    private func holdButton(_ axis: Axis) -> some View {
        let active = holding == axis
        return Label(axis.title, systemImage: axis.icon)
            .font(.subheadline.weight(.semibold))
            .frame(maxWidth: .infinity, minHeight: 44)
            .foregroundStyle(active ? Color.white : Color.accentColor)
            .background(active ? Color.accentColor : Color.accentColor.opacity(0.12),
                        in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            .opacity(supported ? 1 : 0.4)
            .contentShape(Rectangle())
            // 按住期间由 keepMoving 每 400 ms 续一次租约（固件 750 ms 过期），松手立即 stop。
            .gesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { _ in
                        guard supported, holding == nil else { return }
                        holding = axis
                        Haptics.impact()
                    }
                    .onEnded { _ in
                        guard holding != nil else { return }
                        holding = nil
                        Task { await stop() }
                    }
            )
            .accessibilityElement()
            .accessibilityLabel(axis.title)
            .accessibilityHint(L10n.t("按住移动座椅", "Hold to move the seat"))
            .accessibilityAddTraits(.isButton)
    }

    private func keepMoving() async {
        guard let axis = holding else { return }
        let query = [P4Param("action", "move"), P4Param("side", side.param), P4Param("mask", String(axis.mask(side)))]
        while !Task.isCancelled, holding == axis {
            do {
                let reply = try await environment.api.post(P4Route.seatAction, query: query)
                store(reply)
                if reply.objectValue?["ok"]?.boolValue == false {
                    hint = L10n.t("未下发：", "Rejected: ") + resultText(reply.objectValue?["result"]?.stringValue)
                    holding = nil
                    return
                }
            } catch {
                hint = AppEnvironment.friendly(error)
                holding = nil
                return
            }
            try? await Task.sleep(for: .milliseconds(400))
        }
    }

    static let massageModes: [(mode: Int, zh: String, en: String)] = [
        (1, "前后深压", "Deep press"), (2, "上下波浪", "Wave"), (3, "十字揉捏", "Cross knead"),
        (4, "定点脉动", "Pulse"), (5, "对角揉捏", "Diagonal knead"),
    ]

    private var massageMode: Int { Int(current["massage"]?.intValue ?? 0) }

    private var massageFooter: String {
        guard massageMode != 0, let name = Self.massageModes.first(where: { $0.mode == massageMode }) else {
            return L10n.t("选一个模式开始。按方向键或座椅上的实体腰托键会立刻让位。",
                          "Pick a mode to start. Pressing a direction key or the physical lumbar key takes over immediately.")
        }
        let step = Int(current["massageStep"]?.intValue ?? 0) + 1
        let cycles = Int(current["massageCycles"]?.intValue ?? 0)
        return L10n.t("正在按摩：\(name.zh) · 第 \(step) 步 · 已循环 \(cycles) 次",
                      "Massaging: \(name.en) · step \(step) · \(cycles) cycles")
    }

    private func massage(_ mode: Int) async {
        busy = true
        defer { busy = false }
        do {
            let reply = try await environment.api.post(P4Route.seatAction, query: [
                P4Param("action", "massage"), P4Param("side", side.param), P4Param("mode", String(mode)),
            ])
            store(reply)
            if reply.objectValue?["ok"]?.boolValue == false {
                hint = L10n.t("失败：", "Failed: ") + resultText(reply.objectValue?["result"]?.stringValue)
            } else {
                Haptics.impact()
            }
        } catch {
            environment.toast = P4Toast(message: AppEnvironment.friendly(error), style: .failure)
        }
    }

    private func stop() async {
        if let reply = try? await environment.api.post(P4Route.seatAction, query: [P4Param("action", "stop")]) {
            store(reply)
        }
    }

    private func act(_ action: String, slot: String?) async {
        busy = true
        defer { busy = false }
        var query = [P4Param("action", action), P4Param("side", side.param)]
        if let slot { query.append(P4Param("slot", slot)) }
        do {
            let reply = try await environment.api.post(P4Route.seatAction, query: query)
            store(reply)
            let ok = reply.objectValue?["ok"]?.boolValue == true
            hint = ok ? L10n.t("已下发", "Sent") : L10n.t("失败：", "Failed: ") + resultText(reply.objectValue?["result"]?.stringValue)
            ok ? Haptics.success() : Haptics.impact()
        } catch {
            environment.toast = P4Toast(message: AppEnvironment.friendly(error), style: .failure)
        }
    }

    /// 动作回复里带最新的 `seat` 对象：直接并进 feifan/status 缓存，不用再等下一轮轮询。
    private func store(_ reply: P4JSON) {
        guard let fresh = reply.objectValue?["seat"],
              var status = environment.endpointValue(P4Route.feifanStatus)?.objectValue else { return }
        status["seat"] = fresh
        environment.storeEndpoint(P4Route.feifanStatus, .object(status))
    }

    private func poll() async {
        while !Task.isCancelled {
            await environment.refreshEndpoint(P4Route.feifanStatus)
            try? await Task.sleep(for: .milliseconds(1500))
        }
    }

    private func int(_ value: P4JSON?) -> Int { Int(value?.intValue ?? 0) }

    private func axes(_ pos: P4JSON?) -> String {
        guard let p = pos?.objectValue, p["valid"]?.boolValue == true else { return "—" }
        return "\(int(p["track"]))/\(int(p["back"]))/\(int(p["lift"]))/\(int(p["tilt"]))"
    }

    private var restraintText: String {
        guard seat["restraintFresh"]?.boolValue == true else { return L10n.t("无占位帧", "No occupancy frames") }
        let occ = seat["occupied"]?.boolValue == true ? L10n.t("有人", "Occupied") : L10n.t("无人", "Empty")
        let belt = seat["buckled"]?.boolValue == true ? L10n.t("已系带", "Belted") : L10n.t("未系带", "Unbelted")
        return "\(occ) · \(belt)"
    }

    private var actionText: String {
        let action: String
        switch int(current["action"]) {
        case 1: action = L10n.t("回位 · 有人位", "Recall occupied")
        case 2: action = L10n.t("回位 · 无人位", "Recall unoccupied")
        case 3: action = L10n.t("手动", "Manual")
        default: action = L10n.t("空闲", "Idle")
        }
        let results = [1: L10n.t("到位", "Reached"), 2: L10n.t("已在位", "Already there"), 3: L10n.t("让位", "Yielded"),
                       4: L10n.t("超时", "Timeout"), 5: L10n.t("已取消", "Cancelled"), 6: L10n.t("CAN 未就绪", "CAN not ready"),
                       7: L10n.t("未保存", "No slot")]
        if let r = results[int(current["result"])] { return "\(action) · \(r)" }
        return action
    }

    private var slotText: String {
        let occ = current["occSlot"]?.objectValue?["valid"]?.boolValue == true
        let unocc = current["unoccSlot"]?.objectValue?["valid"]?.boolValue == true
        return (occ ? L10n.t("有人位 已存", "Occupied saved") : L10n.t("有人位 空", "Occupied empty"))
            + " · " + (unocc ? L10n.t("无人位 已存", "Unoccupied saved") : L10n.t("无人位 空", "Unoccupied empty"))
    }

    private func resultText(_ code: String?) -> String {
        switch code {
        case "position-unavailable": return L10n.t("没有位置反馈，先看 0x4E2/0x4E3 帧数", "No position feedback yet")
        case "no-slot": return L10n.t("这个位置还没保存过", "That slot is empty")
        case "already-there": return L10n.t("已经在位", "Already there")
        case "body-tx-unsupported": return L10n.t("当前车型不能发送", "This profile cannot transmit")
        case "nvs-write": return L10n.t("保存失败", "Could not save")
        case "bad-mask": return L10n.t("方向无效", "Invalid direction")
        case "bad-mode": return L10n.t("按摩模式无效", "Invalid massage mode")
        case let code?: return code
        case nil: return "—"
        }
    }
}

// MARK: - 无限距离召唤

struct UnlimitedSummonView: View {
    @EnvironmentObject private var environment: AppEnvironment
    @State private var busy = false
    @State private var confirming = false

    private var sru: [String: P4JSON] {
        environment.endpointValue(P4Route.feifanStatus)?.objectValue?["sru"]?.objectValue ?? [:]
    }
    private var enabled: Bool { sru["enabled"]?.boolValue ?? false }

    var body: some View {
        List {
            Section {
                Toggle(L10n.t("无限距离召唤", "Unlimited Summon"),
                       isOn: Binding(get: { enabled }, set: { value in
                           if value { confirming = true } else { Task { await set(false) } }
                       }))
                    .disabled(busy || sru.isEmpty)
            } footer: {
                Text(L10n.t("每 100 ms 把车收到的手机坐标（0x3DB）换成车自己的坐标（0x309），原厂距离限制就不会触发。大约 35 米断一次，重新点召唤可以继续。松手照样会停。",
                            "Every 100 ms the phone position the car receives (0x3DB) is replaced with the car's own position (0x309), so the factory range limit never trips. It drops about every 35 m; tap Summon again to continue. Releasing the button still stops the car."))
            }

            Section {
                Label(L10n.t("车会以为手机就在旁边，可能开出你的视线。请一直看着车，随时松手。",
                             "The car believes the phone is right next to it and may drive out of sight. Keep watching and be ready to release."),
                      systemImage: "exclamationmark.triangle.fill")
                    .font(.footnote)
                    .foregroundStyle(.p4Warn)
            }

            Section(L10n.t("状态", "Status")) {
                LabeledContent(L10n.t("状态", "State"), value: stateText)
                LabeledContent(L10n.t("目标点距离", "Distance to goal"), value: meters(sru["goalM"]))
                LabeledContent(L10n.t("原厂计算距离", "Stock distance"), value: meters(sru["stockM"]))
                LabeledContent(L10n.t("0x309 / 0x3DB / 0x3DC", "0x309 / 0x3DB / 0x3DC"),
                               value: "\(int(sru["rx309"])) / \(int(sru["rx3db"])) / \(int(sru["rx3dc"]))")
                LabeledContent(L10n.t("已改写 / 跳过", "Rewritten / skipped"),
                               value: "\(int(sru["modified"])) / \(int(sru["skipped"]))")
                LabeledContent(L10n.t("心跳", "Heartbeat"), value: "\(int(sru["hb"]))")
            }
            .font(.subheadline)
        }
        .listStyle(.insetGrouped)
        .p4ListStyle()
        .scrollContentBackground(.hidden)
        .background(Color.p4Background.ignoresSafeArea())
        .navigationTitle(L10n.t("无限距离召唤", "Unlimited Summon"))
        .navigationBarTitleDisplayMode(.inline)
        .overlay(alignment: .bottom) { ToastOverlay() }
        .confirmationDialog(L10n.t("打开无限距离召唤？", "Turn on Unlimited Summon?"),
                            isPresented: $confirming, titleVisibility: .visible) {
            Button(L10n.t("我会全程看着车，打开", "I will watch the car. Turn on"), role: .destructive) {
                Task { await set(true) }
            }
            Button(L10n.t("取消", "Cancel"), role: .cancel) {}
        } message: {
            Text(L10n.t("召唤时车认为手机就在旁边，可能开出视线范围。设置保存在设备里，断电不丢。",
                        "During Summon the car believes the phone is right beside it. The setting is stored on the device and survives power loss."))
        }
        .task {
            while !Task.isCancelled {
                await environment.refreshEndpoint(P4Route.feifanStatus)
                try? await Task.sleep(for: .seconds(2))
            }
        }
    }

    private func set(_ on: Bool) async {
        busy = true
        defer { busy = false }
        _ = await feifanSet(environment, id: "sru", on: on)
    }

    private var stateText: String {
        if sru.isEmpty { return L10n.t("等待固件上报", "Waiting for firmware") }
        if !enabled { return L10n.t("关闭", "Off") }
        if sru["supported"]?.boolValue == false {
            return L10n.t("已开启 · 当前总线不是 Chassis，无法改写", "On · CAN B is not Chassis")
        }
        if sru["carValid"]?.boolValue != true { return L10n.t("已开启 · 等 0x309 车坐标", "On · waiting for 0x309") }
        return L10n.t("工作中 · 车坐标 \(int(sru["carAgeMs"])) ms 前", "Active · car position \(int(sru["carAgeMs"])) ms ago")
    }

    private func int(_ value: P4JSON?) -> Int { Int(value?.intValue ?? 0) }

    private func meters(_ value: P4JSON?) -> String {
        guard let m = value?.doubleValue, m >= 0 else { return "—" }
        return String(format: "%.1f m", m)
    }
}
