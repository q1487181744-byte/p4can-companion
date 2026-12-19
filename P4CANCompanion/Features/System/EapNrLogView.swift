import SwiftUI

/// TLSSC 免重启 · 动作日志（baicyber v3.29.3-tpms2 起，只读）。
///
/// `GET /api/eap-nr/stats` → `{nowMs, eapNr:{…}, logCap, log:[[ms, code, a, b, c], …]}`，最新在前，最多 64 条。
/// 事件码与固件 feifan_eap_norestart.h / 内嵌网页同步，这里只做翻译。
struct EapNrLogView: View {
    @EnvironmentObject private var environment: AppEnvironment

    private var root: [String: P4JSON] { environment.endpointValue(P4Route.eapNrStats)?.objectValue ?? [:] }
    private var o: [String: P4JSON] { root["eapNr"]?.objectValue ?? [:] }
    private var log: [[Int]] {
        (root["log"]?.arrayValue ?? []).compactMap { entry in
            entry.arrayValue?.map { Int($0.intValue ?? 0) }
        }
    }

    var body: some View {
        List {
            Section(L10n.t("状态", "Status")) {
                LabeledContent(L10n.t("状态", "State"), value: stateText)
                LabeledContent(L10n.t("前提", "Prerequisites"), value: prereqText)
                LabeledContent(L10n.t("缓存", "Cache"), value: cacheText)
                LabeledContent(L10n.t("补发窗口", "Replay window"), value: windowText)
                LabeledContent(L10n.t("补发", "Replay"), value: replayText)
                LabeledContent(L10n.t("回显", "Echo"), value: echoText)
                LabeledContent(L10n.t("本次启动", "This boot"), value: bootText)
            }
            .font(.subheadline)

            Section {
                if log.isEmpty {
                    Text(L10n.t("暂无动作记录", "No events yet")).foregroundStyle(.secondary)
                } else {
                    ForEach(Array(log.prefix(64).enumerated()), id: \.offset) { _, e in
                        HStack(alignment: .firstTextBaseline, spacing: 10) {
                            Text(Self.clock(e.first ?? 0))
                                .font(.caption.monospacedDigit())
                                .foregroundStyle(.secondary)
                            Text(Self.describe(e))
                                .font(.subheadline)
                        }
                    }
                }
            } header: {
                Text(L10n.t("动作日志（最新在前）", "Event log (newest first)"))
            } footer: {
                Text(L10n.t("记录保存在 P4 内存里，最多 64 条；P4 自己重启会清空。车机是否重启仍需结合现场现象判断。",
                            "Up to 64 events kept in P4 RAM and cleared when P4 restarts. Whether the head unit restarted still depends on what you saw in the car."))
            }
        }
        .listStyle(.insetGrouped)
        .p4ListStyle()
        .scrollContentBackground(.hidden)
        .background(Color.p4Background.ignoresSafeArea())
        .navigationTitle(L10n.t("免重启动作日志", "No-reboot log"))
        .navigationBarTitleDisplayMode(.inline)
        .task {
            while !Task.isCancelled {
                if !environment.isPollingPaused { await environment.refreshEndpoint(P4Route.eapNrStats) }
                try? await Task.sleep(for: .seconds(2))
            }
        }
    }

    // MARK: 状态

    private func b(_ k: String) -> Bool { o[k]?.boolValue ?? false }
    private func i(_ k: String) -> Int { Int(o[k]?.intValue ?? 0) }

    private var stateText: String {
        var t: String
        if !b("enabled") { t = L10n.t("关闭 · 上电后仍需手动重启一次车机", "Off · one restart still needed after power-up") }
        else if !b("prereq") { t = L10n.t("已开启 · 缺前提", "On · prerequisites missing") }
        else if b("windowActive") { t = L10n.t("补发窗口中", "Replay window active") }
        else if b("asleep") { t = L10n.t("待命 · 等总线上电或唤醒后开窗", "Standby · waiting for bus wake") }
        else if b("cacheValid") { t = L10n.t("待命 · 车端 0x331 正常，回显跟随中", "Standby · 0x331 healthy, echo following") }
        else { t = L10n.t("已开启 · 尚无缓存帧", "On · no cached frame yet") }
        if i("echoMissStreak") > 0 { t += L10n.t(" · 回显漏拍 \(i("echoMissStreak"))", " · echo miss \(i("echoMissStreak"))") }
        return t
    }

    private var prereqText: String {
        let mark = { (v: Bool) in v ? "✓" : "✕" }
        return L10n.t("被封车辆 \(mark(b("banned"))) · TLSSC 恢复 \(mark(b("restore"))) · 3/Y \(mark(b("prereq")))",
                      "Banned \(mark(b("banned"))) · TLSSC restore \(mark(b("restore"))) · 3/Y \(mark(b("prereq")))")
    }

    private var cacheText: String {
        guard b("cacheValid") else { return L10n.t("无有效缓存", "No valid cache") }
        var t = L10n.t("\(i("cacheLen")) 字节", "\(i("cacheLen")) B") + " · " + (o["cacheHex"]?.stringValue ?? "")
        t += b("persisted") ? L10n.t(" · 已存 NVS", " · persisted") : L10n.t(" · 待存", " · pending")
        if i("stockRx") > 0 { t += L10n.t(" · 车端已收 \(i("stockRx")) 帧", " · stock RX \(i("stockRx"))") }
        return t
    }

    private var windowText: String {
        if b("windowActive") {
            return L10n.t("进行中 · \(Self.arm(o["armReason"])) · 已发 \(i("burst")) 帧", "Active · \(Self.arm(o["armReason"])) · \(i("burst")) sent")
        }
        var t = L10n.t("未开窗", "Idle")
        if i("windows") > 0 {
            t += L10n.t(" · 最近结束：\(Self.end(o["endReason"])) · 累计 \(i("windows")) 次 · 休眠重开 \(i("wakeRearms")) 次",
                        " · last end: \(Self.end(o["endReason"])) · \(i("windows")) total · \(i("wakeRearms")) wake re-arms")
        }
        if b("asleep") { t += L10n.t(" · 休眠中", " · asleep") }
        return t
    }

    private var replayText: String {
        let first = i("firstReplayMs") > 0 ? String(format: "%.1f s", Double(i("firstReplayMs")) / 1000) : "—"
        return L10n.t("成功 \(i("replayOk")) / 失败 \(i("replayFail")) / 锁忙 \(i("replayBusy")) / 屏障 \(i("gateReject")) / 让位 \(i("yielded")) · 首帧 \(first)",
                      "ok \(i("replayOk")) / fail \(i("replayFail")) / busy \(i("replayBusy")) / gate \(i("gateReject")) / yield \(i("yielded")) · first \(first)")
    }

    private var echoText: String {
        let age = i("echoAgeMs")
        let last = (o["echoAgeMs"] != nil && age < 4_294_967_295 && age >= 0) ? String(format: "%.1f s", Double(age) / 1000) : "—"
        return L10n.t("成功 \(i("echoOk")) / 漏拍 \(i("echoMissStreak")) / 让位原车 \(i("echoStockSkip")) · 最近 \(last)",
                      "ok \(i("echoOk")) / miss \(i("echoMissStreak")) / stock-skip \(i("echoStockSkip")) · last \(last)")
    }

    private var bootText: String {
        let kind = b("powerOnBoot") ? L10n.t("冷启动", "cold boot") : L10n.t("热复位", "warm reset")
        return "\(Self.reset(i("resetReason"))) · \(kind) · " + L10n.t("任务启动 \(i("taskStartMs")) ms", "task start \(i("taskStartMs")) ms")
    }

    // MARK: 翻译表（与固件网页一致）

    static func clock(_ ms: Int) -> String {
        let s = Double(ms) / 1000
        let m = Int(s / 60)
        return String(format: "%02d:%04.1f", m, s - Double(m * 60))
    }

    private static func arm(_ v: P4JSON?) -> String {
        let key = v?.stringValue ?? v?.intValue.map(String.init) ?? ""
        let map = ["poweron": ("上电", "power-on"), "1": ("上电", "power-on"), "wake": ("唤醒", "wake"), "2": ("唤醒", "wake"),
                   "rearm": ("重开窗", "re-arm"), "3": ("重开窗", "re-arm"), "user": ("手动开启", "manual"), "4": ("手动开启", "manual")]
        return map[key].map { L10n.t($0.0, $0.1) } ?? "—"
    }

    private static func end(_ v: P4JSON?) -> String {
        let key = v?.stringValue ?? v?.intValue.map(String.init) ?? ""
        let map = ["timeout": ("60 s 到时", "60 s timeout"), "2": ("60 s 到时", "60 s timeout"),
                   "max-frames": ("600 帧上限", "600-frame cap"), "3": ("600 帧上限", "600-frame cap"),
                   "disabled": ("开关关闭", "switched off"), "4": ("开关关闭", "switched off"),
                   "bus-quiet": ("总线静默", "bus quiet"), "5": ("总线静默", "bus quiet")]
        return map[key].map { L10n.t($0.0, $0.1) } ?? "—"
    }

    private static func reset(_ n: Int) -> String {
        let map: [Int: (String, String)] = [1: ("上电", "power-on"), 3: ("软件复位", "sw reset"), 4: ("看门狗", "watchdog"),
                                           5: ("深睡唤醒", "deep-sleep"), 7: ("看门狗", "watchdog"), 8: ("任务看门狗", "task watchdog"),
                                           11: ("欠压 / 掉电", "brownout"), 12: ("软复位", "sw reset"), 13: ("USB/UART", "USB/UART"),
                                           16: ("电源毛刺", "power glitch"), 17: ("CPU 锁死", "CPU lockup")]
        return map[n].map { L10n.t($0.0, $0.1) } ?? L10n.t("复位原因 \(n)", "reset \(n)")
    }

    private static func block(_ k: Int) -> String {
        let map: [Int: (String, String)] = [1: ("TX 锁被占", "TX lock busy"), 2: ("屏障未放行", "gate closed"), 3: ("发送队列满", "queue full"),
                                           4: ("已进入行驶", "driving"), 5: ("换挡动作让位", "gear-stalk yield"),
                                           6: ("车端回显正常，让位", "echo healthy, yielding"), 7: ("无缓存帧", "no cached frame"),
                                           8: ("总线未就绪", "bus not ready"), 9: ("发送失败", "send failed")]
        if k == 0 { return L10n.t("正常", "ok") }
        return map[k].map { L10n.t($0.0, $0.1) } ?? L10n.t("受阻 \(k)", "block \(k)")
    }

    private static func hex(_ n: Int) -> String { String(format: "%02X", n & 0xFF) }

    private static func gear(_ a: Int) -> String {
        switch a { case 1: return "N"; case 2: return "R"; case 3: return "P"; case 4: return "D"; default: return L10n.t("未知码 \(a)", "code \(a)") }
    }

    static func describe(_ e: [Int]) -> String {
        let c = e.count > 1 ? e[1] : 0, a = e.count > 2 ? e[2] : 0, b = e.count > 3 ? e[3] : 0, d = e.count > 4 ? e[4] : 0
        switch c {
        case 1:
            return L10n.t("启动 · \(reset(a))", "Boot · \(reset(a))")
                + (b != 0 ? L10n.t(" · 冷启动 / 掉电", " · power-on / brownout") : L10n.t(" · 软复位 / OTA", " · soft reset / OTA"))
                + (d != 0 ? L10n.t(" · 已有缓存", " · cache present") : L10n.t(" · 无缓存", " · no cache"))
        case 2:
            if a == 0 { return L10n.t("读取缓存 · 无记录", "Cache load · none") }
            if b == 0 { return L10n.t("读取缓存 · 有记录但无效", "Cache load · invalid") }
            return L10n.t("读取缓存 · 有效 \(b) 字节", "Cache load · valid \(b) B") + (d != 0 ? L10n.t(" · 已存", " · persisted") : L10n.t(" · 待存", " · pending"))
        case 3: return L10n.t("缓存更新 · \(a) 字节 · 首字节 0x\(hex(b))", "Cache update · \(a) B · byte0 0x\(hex(b))")
        case 4: return L10n.t("缓存存入 NVS · \(a) 字节 · ", "Cache saved · \(a) B · ") + (b != 0 ? L10n.t("成功", "ok") : L10n.t("失败", "failed"))
        case 5: return L10n.t("CAN B 任务启动", "CAN B task started")
        case 6: return L10n.t("总线唤醒 · 第 \(a) 次 · 累计开窗 \(b) 次", "Bus wake · #\(a) · windows \(b)")
        case 7: return L10n.t("总线静默 ≥10 s · 视为车休眠", "Bus quiet ≥10 s · asleep")
        case 8: return L10n.t("开窗 · \(arm(.int(Int64(a))))", "Window armed · \(arm(.int(Int64(a))))") + (b != 0 ? L10n.t(" · 累计 \(b) 次", " · total \(b)") : "")
        case 9: return L10n.t("关窗 · \(end(.int(Int64(a)))) · 发 \(b) 帧 · 成功 \(d)", "Window closed · \(end(.int(Int64(a)))) · \(b) sent · \(d) ok")
        case 10: return L10n.t("首帧补发成功 · \(a) 字节 · 第 \(b) 帧", "First replay OK · \(a) B · frame #\(b)")
        case 11:
            var t = (a == 6 ? L10n.t("补发让位 · ", "Replay yielded · ") : L10n.t("补发受阻 · ", "Replay held · ")) + block(a)
            if a == 9, d != 0 { t += d == 3 ? L10n.t(" CAN B 未就绪 (0x103)", " CAN B not ready (0x103)") : " (0x\(hex(d)))" }
            return t + L10n.t(" · 已发 \(b) 帧", " · \(b) sent")
        case 12: return L10n.t("恢复补发 · 之前：\(block(a)) · 已发 \(b) 帧", "Replay resumed · was \(block(a)) · \(b) sent")
        case 13:
            return L10n.t("发送失败 · ", "Send failed · ")
                + (a == 3 ? L10n.t("CAN B 未就绪 (0x103)", "CAN B not ready (0x103)") : "err 0x\(hex(a))")
                + L10n.t(" · 已发 \(b) 帧", " · \(b) sent")
        case 14: return L10n.t("回显失败 · 连续漏拍 \(a) · 已发 \(b) 帧", "Echo failed · miss streak \(a) · \(b) sent")
        case 15: return L10n.t("回显恢复 · 累计成功 \(a)", "Echo recovered · ok \(a)")
        case 16: return L10n.t("换挡让位 8 s · \(gear(a)) · 已发 \(b) 帧", "Gear-stalk yield 8 s · \(gear(a)) · \(b) sent")
        case 17: return L10n.t("进入 R/D · 本轮补发停发", "Drive seen (R/D) · replay paused")
        case 18: return L10n.t("回到 P 挡 · 清除行驶标记", "Back to P · drive flag cleared")
        case 19: return L10n.t("开关 · ", "Switch · ") + (a != 0 ? L10n.t("开启", "on") : L10n.t("关闭", "off"))
        case 20: return L10n.t("CAN B 维护 / 暂停 · 解除让路", "CAN B quiesce · hold cleared")
        default: return L10n.t("事件 \(c)", "Event \(c)")
        }
    }
}
