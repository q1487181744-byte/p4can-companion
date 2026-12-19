import SwiftUI

// baicyber v3.29.3-exp1 / lockfix1「控制 → 实验功能」：开门自动双闪、分座位安全带提醒、
// FSD 界面 / 权益等级、方向盘加热、D 挡性能模式。
//
// 写接口与固件网页一致用 form body：door-hazard / belt-mute / fsd-hide 的网页就是这样发的，
// wheel-heat 网页用 query，固件两种都读（Arduino WebServer 的 hasArg 同时看 query 和 form）。

@MainActor
private func expWrite(_ environment: AppEnvironment, _ path: String, _ form: [P4Param], refresh: String) async {
    do {
        _ = try await environment.api.postForm(path, form: form)
        Haptics.impact()
    } catch {
        environment.toast = P4Toast(message: AppEnvironment.friendly(error), style: .failure)
    }
    await environment.refreshEndpoint(refresh)
}

private func expInt(_ value: P4JSON?) -> Int { Int(value?.intValue ?? 0) }

// MARK: - 开门自动双闪

struct DoorHazardView: View {
    @EnvironmentObject private var environment: AppEnvironment
    @State private var busy = false

    private var s: [String: P4JSON] { environment.endpointValue(P4Route.doorHazardStats)?.objectValue ?? [:] }
    private var doors: Int { s["doors"].map { expInt($0) } ?? 0xF }
    private static let doorBits: [(bit: Int, zh: String, en: String)] = [
        (1, "左前门", "Front left"), (2, "右前门", "Front right"), (4, "左后门", "Rear left"), (8, "右后门", "Rear right"),
    ]
    /// `hold` 取值：0 关门即灭 / 秒数 / forever 一直闪
    private static let holds: [(value: String, zh: String, en: String)] = [
        ("0", "关门即灭", "Off when closed"), ("2", "2 秒", "2 s"), ("5", "5 秒", "5 s"),
        ("10", "10 秒", "10 s"), ("30", "30 秒", "30 s"), ("forever", "一直闪", "Until turned off"),
    ]
    private var holdValue: String { s["holdForever"]?.boolValue == true ? "forever" : String(expInt(s["holdSec"])) }

    var body: some View {
        List {
            Section {
                Toggle(L10n.t("开门自动开双闪", "Hazards when a door opens"),
                       isOn: Binding(get: { s["enabled"]?.boolValue ?? false },
                                     set: { v in Task { await set([P4Param("enabled", v ? "1" : "0")]) } }))
                ForEach(Self.doorBits, id: \.bit) { door in
                    Toggle(L10n.t(door.zh, door.en), isOn: Binding(
                        get: { doors & door.bit != 0 },
                        set: { on in Task { await set([P4Param("doors", String(on ? doors | door.bit : doors & ~door.bit))]) } }
                    ))
                }
                Picker(L10n.t("点亮时长", "Duration"), selection: Binding(
                    get: { holdValue },
                    set: { v in Task { await set([P4Param("hold", v)]) } }
                )) {
                    ForEach(Self.holds, id: \.value) { Text(L10n.t($0.zh, $0.en)).tag($0.value) }
                }
            } footer: {
                Text(L10n.t("所选车门任一打开就按一下双闪键，全部关上再按一下关掉。默认关闭。「一直闪」最多 10 分钟兜底。",
                            "When any selected door opens the hazard button is pressed once; when all close it is pressed again. Off by default. \"Until turned off\" has a 10-minute safety stop."))
            }
            .disabled(busy || s.isEmpty)

            Section(L10n.t("状态", "Status")) {
                LabeledContent(L10n.t("门 · 双闪", "Doors · hazards"),
                               value: (s["anyOpen"]?.boolValue == true ? L10n.t("有门开着", "Door open") : L10n.t("全关", "All closed"))
                                   + " · " + (s["hazardOn"]?.boolValue == true ? "ON" : "OFF")
                                   + (s["lightFresh"]?.boolValue == false ? L10n.t("（无 0x3F5）", " (no 0x3F5)") : ""))
                LabeledContent(L10n.t("剩余", "Remaining"),
                               value: s["owned"]?.boolValue == true ? "\(expInt(s["holdRemainMs"]) / 1000) s" : "—")
                LabeledContent(L10n.t("0x3C2 模板", "0x3C2 template"),
                               value: s["tplSeen"]?.boolValue == true ? "\(expInt(s["tplAgeMs"])) ms" : L10n.t("无", "None"))
                LabeledContent(L10n.t("发送 成功 / 失败 / 重试", "TX ok / fail / retry"),
                               value: "\(expInt(s["txOk"])) / \(expInt(s["txFail"])) / \(expInt(s["retries"]))")
                LabeledContent(L10n.t("触发 / 车主让位", "Triggers / user yields"),
                               value: "\(expInt(s["triggers"])) / \(expInt(s["userBlocks"]))")
            }
            .font(.subheadline)
        }
        .expPage(L10n.t("开门自动双闪", "Door Hazards"), path: P4Route.doorHazardStats)
    }

    private func set(_ form: [P4Param]) async {
        busy = true; defer { busy = false }
        await expWrite(environment, P4Route.doorHazardUpdate, form, refresh: P4Route.doorHazardStats)
    }
}

// MARK: - 分座位安全带提醒

struct BeltMuteView: View {
    @EnvironmentObject private var environment: AppEnvironment
    @State private var busy = false

    private var s: [String: P4JSON] { environment.endpointValue(P4Route.beltMuteStats)?.objectValue ?? [:] }
    /// 读出字段名与写入参数名不同：读 muteDriverBelt，写 driver。
    private static let seats: [(read: String, write: String, zh: String, en: String)] = [
        ("muteDriverBelt", "driver", "主驾", "Driver"), ("mutePassBelt", "passenger", "副驾", "Passenger"),
        ("muteRearBelt", "rear", "后排", "Rear"),
    ]

    var body: some View {
        List {
            Section {
                ForEach(Self.seats, id: \.write) { seat in
                    Toggle(L10n.t("关闭\(seat.zh)提醒", "Mute \(seat.en.lowercased()) reminder"),
                           isOn: Binding(get: { s[seat.read]?.boolValue ?? false }, set: { on in
                               Task {
                                   busy = true; defer { busy = false }
                                   await expWrite(environment, P4Route.beltMuteUpdate, [P4Param(seat.write, on ? "1" : "0")],
                                                  refresh: P4Route.beltMuteStats)
                               }
                           }))
                }
            } footer: {
                Text(L10n.t("只在 P 挡低速时生效，挂出 P 挡会拦住。默认关闭。安全带提醒是车辆安全功能，请只在需要时打开。",
                            "Works only in Park at low speed; shifting out of Park blocks it. Off by default. The belt reminder is a safety feature; enable only when needed."))
            }
            .disabled(busy || s.isEmpty)

            Section(L10n.t("状态", "Status")) {
                LabeledContent(L10n.t("发送 成功 / 失败 / 拦截 / 丢弃", "TX ok / fail / blocked / dropped"),
                               value: "\(expInt(s["txOk"])) / \(expInt(s["txFail"])) / \(expInt(s["blocked"])) / \(expInt(s["echoDropped"]))")
                LabeledContent(L10n.t("换挡拦截 / 挡位", "Shift blocks / gear"),
                               value: "\(expInt(s["shiftBlocks"])) / " + (s["parked"]?.boolValue == true ? "P" : "—"))
            }
            .font(.subheadline)
        }
        .expPage(L10n.t("安全带提醒", "Seat Belt Reminder"), path: P4Route.beltMuteStats)
    }
}

// MARK: - FSD 界面 / 权益等级

struct FsdHideView: View {
    @EnvironmentObject private var environment: AppEnvironment
    @State private var busy = false

    private var s: [String: P4JSON] { environment.endpointValue(P4Route.fsdHideStats)?.objectValue ?? [:] }

    var body: some View {
        List {
            Section {
                Toggle(L10n.t("隐藏 FSD 界面", "Hide FSD UI"),
                       isOn: Binding(get: { s["enabled"]?.boolValue ?? false },
                                     set: { v in Task { await set("enabled", v ? "1" : "0") } }))
                Toggle(L10n.t("改写权益等级", "Rewrite entitlement"),
                       isOn: Binding(get: { s["rewriteGrade"]?.boolValue ?? false },
                                     set: { v in Task { await set("rewriteGrade", v ? "1" : "0") } }))
                Picker(L10n.t("权益等级", "Entitlement"), selection: Binding(
                    get: { s["grade"].map { expInt($0) } ?? 3 },
                    set: { v in Task { await set("grade", String(v)) } }
                )) {
                    Text("3 · FSD (0x1B)").tag(3)
                    Text("2 · EAP (0x12)").tag(2)
                }
            } footer: {
                Text(L10n.t("只在确认 P 挡且车速为 0 时改写。召唤准备 / 进行中会立即停发并冷却 30 秒。等级 3 对应 tier 3，等级 2 对应 tier 2。",
                            "Rewrites only when Park and zero speed are confirmed. Summon READY / ACTIVE stops it immediately with a 30 s cooldown. Grade 3 maps to tier 3, grade 2 to tier 2."))
            }
            .disabled(busy || s.isEmpty)

            Section(L10n.t("状态", "Status")) {
                LabeledContent(L10n.t("发送 A / B / 失败", "TX A / B / fail"),
                               value: "\(expInt(s["txA"])) / \(expInt(s["txB"])) / \(expInt(s["txFail"]))")
                LabeledContent(L10n.t("跳过 召唤 / 条件 / 队列", "Skip summon / context / queue"),
                               value: "\(expInt(s["skipSummon"])) / \(expInt(s["skipContext"])) / \(expInt(s["skipQueue"]))")
                LabeledContent(L10n.t("tier / 原始值 / 冷却", "Tier / raw / cooldown"),
                               value: "\(expInt(s["targetTier"])) / " + String(format: "0x%X", expInt(s["gradeRaw"]))
                                   + " / \(expInt(s["cooldownRemainingMs"])) ms")
            }
            .font(.subheadline)
        }
        .expPage(L10n.t("FSD 界面 / 权益", "FSD UI / Entitlement"), path: P4Route.fsdHideStats)
    }

    private func set(_ key: String, _ value: String) async {
        busy = true; defer { busy = false }
        await expWrite(environment, P4Route.fsdHideUpdate, [P4Param(key, value)], refresh: P4Route.fsdHideStats)
    }
}

// MARK: - 方向盘加热

struct WheelHeatView: View {
    @EnvironmentObject private var environment: AppEnvironment
    @State private var busy = false

    private var s: [String: P4JSON] { environment.endpointValue(P4Route.wheelHeatStats)?.objectValue ?? [:] }

    private static func modeName(_ v: Int) -> String {
        switch v {
        case 0: return L10n.t("关闭", "Off")
        case 1: return L10n.t("自动", "Auto")
        case 2: return L10n.t("2 档", "Level 2")
        case 3: return L10n.t("1 档", "Level 1")
        default: return "—"
        }
    }

    var body: some View {
        List {
            Section {
                Toggle(L10n.t("接管方向盘加热", "Take over wheel heat"),
                       isOn: Binding(get: { s["enabled"]?.boolValue ?? false },
                                     set: { v in Task { await set("enabled", v ? "1" : "0") } }))
                Picker(L10n.t("目标档位", "Target"), selection: Binding(
                    get: { expInt(s["mode"]) },
                    set: { v in Task { await set("mode", String(v)) } }
                )) {
                    ForEach(0..<4) { Text(Self.modeName($0)).tag($0) }
                }
                .disabled(s["enabled"]?.boolValue != true)
            } footer: {
                Text(L10n.t("跟随原厂 0x294 帧改写加热档位。关闭接管后恢复跟随车机。",
                            "Follows the stock 0x294 frame and rewrites the heat level. Turning take-over off returns control to the car."))
            }
            .disabled(busy || s.isEmpty)

            Section(L10n.t("状态", "Status")) {
                LabeledContent(L10n.t("状态", "State"), value: stateText)
                LabeledContent(L10n.t("车机当前", "Car's current"),
                               value: s["stockSeen"]?.boolValue == true ? Self.modeName(expInt(s["stockMode"])) : L10n.t("没收到 0x294", "No 0x294"))
                LabeledContent(L10n.t("发送 成功 / 失败", "TX ok / fail"), value: "\(expInt(s["txOk"])) / \(expInt(s["txFail"]))")
            }
            .font(.subheadline)
        }
        .expPage(L10n.t("方向盘加热", "Wheel Heat"), path: P4Route.wheelHeatStats)
    }

    private var stateText: String {
        guard s["enabled"]?.boolValue == true else { return L10n.t("未接管 · 跟随车机", "Following the car") }
        let tx = s["txSupported"]?.boolValue == false ? L10n.t(" · 本车型不支持发送", " · not supported on this profile") : ""
        return L10n.t("接管中 · ", "Active · ") + Self.modeName(expInt(s["mode"])) + tx
    }

    private func set(_ key: String, _ value: String) async {
        busy = true; defer { busy = false }
        await expWrite(environment, P4Route.wheelHeatConfig, [P4Param(key, value)], refresh: P4Route.wheelHeatStats)
    }
}

// MARK: - 实验功能入口

struct ExperimentalFeaturesView: View {
    @EnvironmentObject private var environment: AppEnvironment
    @State private var busy = false
    @State private var loaded = false

    /// D 挡性能模式没有独立接口，开关在 feifan 设置 `d4a`，真值在 feifan/status 的 nativeConfig。
    private var d4a: Bool? {
        let status = environment.endpointValue(P4Route.feifanStatus)?.objectValue
        let raw = status?["nativeConfig"]?.objectValue?["d4a"] ?? status?["config"]?.objectValue?["d4a"]
        guard let raw else { return nil }
        if let b = raw.boolValue { return b }
        if let s = raw.stringValue { return s == "1" || s == "true" }
        return raw.intValue.map { $0 != 0 }
    }

    var body: some View {
        List {
            Section {
                if environment.doorHazardSupported == true || environment.endpointValue(P4Route.doorHazardStats) != nil {
                    NavigationLink { DoorHazardView() } label: {
                        IconRow(title: L10n.t("开门自动双闪", "Door hazards"),
                                subtitle: L10n.t("开门按一下双闪，关门再按一下", "Hazards on when a door opens"),
                                systemImage: "exclamationmark.triangle.fill", tint: P4Palette.orange)
                    }
                }
                if environment.beltMuteSupported == true || environment.endpointValue(P4Route.beltMuteStats) != nil {
                    NavigationLink { BeltMuteView() } label: {
                        IconRow(title: L10n.t("分座位安全带提醒", "Seat belt reminder"),
                                subtitle: L10n.t("按座位关闭提醒 · 只在 P 挡", "Mute per seat · Park only"),
                                systemImage: "figure.seated.seatbelt", tint: P4Palette.red)
                    }
                }
                if environment.fsdHideSupported == true || environment.endpointValue(P4Route.fsdHideStats) != nil {
                    NavigationLink { FsdHideView() } label: {
                        IconRow(title: L10n.t("FSD 界面 / 权益等级", "FSD UI / entitlement"),
                                subtitle: L10n.t("隐藏 FSD 界面、改写权益 · 只在 P 挡", "Hide FSD UI, rewrite tier · Park only"),
                                systemImage: "eye.slash", tint: P4Palette.indigo)
                    }
                }
                if environment.wheelHeatSupported == true || environment.endpointValue(P4Route.wheelHeatStats) != nil {
                    NavigationLink { WheelHeatView() } label: {
                        IconRow(title: L10n.t("方向盘加热", "Wheel heat"),
                                subtitle: L10n.t("关闭 / 自动 / 2 档 / 1 档", "Off / auto / level 2 / level 1"),
                                systemImage: "flame", tint: P4Palette.orange)
                    }
                }
            } footer: {
                Text(L10n.t("这些是固件实验区功能，作者标注为小范围实车测试，请自行评估风险。",
                            "These are experimental firmware features with limited real-car testing. Use at your own risk."))
            }

            if let d4a {
                Section {
                    Toggle(isOn: Binding(get: { d4a }, set: { v in
                        Task { busy = true; _ = await feifanSet(environment, id: "d4a", on: v); busy = false }
                    })) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(L10n.t("D 挡自动性能模式", "Auto Performance on D"))
                            Text(L10n.t("进入 D 挡自动切 PERFORMANCE，每程一次；AP / 召唤期间不干预",
                                        "Switches to PERFORMANCE on entering D, once per drive; not during AP / Summon"))
                                .font(.caption).foregroundStyle(.secondary)
                        }
                    }
                    .disabled(busy)
                }
            }
        }
        .listStyle(.insetGrouped)
        .p4ListStyle()
        .scrollContentBackground(.hidden)
        .background(Color.p4Background.ignoresSafeArea())
        .navigationTitle(L10n.t("实验功能", "Experimental"))
        .navigationBarTitleDisplayMode(.inline)
        .overlay(alignment: .bottom) { ToastOverlay() }
        // 不等全局能力探测：进页面时自己读，固件有哪个接口就显示哪一行。
        // 绑定 isOnline：刚连上、或连接密码刚登录成功时会再读一遍。
        .task(id: environment.isOnline) {
            async let a: P4JSON? = environment.refreshEndpoint(P4Route.doorHazardStats)
            async let b: P4JSON? = environment.refreshEndpoint(P4Route.beltMuteStats)
            async let c: P4JSON? = environment.refreshEndpoint(P4Route.fsdHideStats)
            async let d: P4JSON? = environment.refreshEndpoint(P4Route.wheelHeatStats)
            async let e: P4JSON? = environment.refreshEndpoint(P4Route.feifanStatus)
            _ = await (a, b, c, d, e)
            loaded = true
        }
        .overlay {
            if !loaded { ProgressView() }
        }
    }
}

private extension View {
    /// 实验子页共用外观与 1.5 s 轮询。
    func expPage(_ title: String, path: String) -> some View {
        modifier(ExpPage(title: title, path: path))
    }
}

private struct ExpPage: ViewModifier {
    @EnvironmentObject private var environment: AppEnvironment
    let title: String
    let path: String

    func body(content: Content) -> some View {
        content
            .listStyle(.insetGrouped)
            .p4ListStyle()
            .scrollContentBackground(.hidden)
            .background(Color.p4Background.ignoresSafeArea())
            .navigationTitle(title)
            .navigationBarTitleDisplayMode(.inline)
            .overlay(alignment: .bottom) { ToastOverlay() }
            .task {
                while !Task.isCancelled {
                    if !environment.isPollingPaused { await environment.refreshEndpoint(path) }
                    try? await Task.sleep(for: .milliseconds(1500))
                }
            }
    }
}
