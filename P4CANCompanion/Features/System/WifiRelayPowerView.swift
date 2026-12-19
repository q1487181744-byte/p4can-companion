import SwiftUI

/// baicyber 固件的 Wi-Fi 中继（P4 连家里 Wi-Fi，手机经 P4 上网）与 Wi-Fi 电源策略。
///
/// - `GET /api/wifi/uplink` → `{uplink:{enabled, connected, ssid, ip, rssi, napt, error}}`；
///   `POST ?ssid=&password=` 连接，`POST ?off=1` 关闭中继。
/// - `GET /api/wifi/power` → `{radio:{on, pending, offInSec, bootOn, sleepEn, sleepMin, sleepLeftSec, …}}`；
///   `POST ?off=1` 30 秒后关闭射频（可撤销），`?cancel=1` 撤销，
///   `?save=1&bootOn=&sleepEn=&sleepMin=` 保存自动电源策略。
struct WifiRelayPowerSections: View {
    @EnvironmentObject private var environment: AppEnvironment

    @State private var relaySSID = ""
    @State private var relayPassword = ""
    @State private var relayLoaded = false
    @State private var busy = false
    @State private var confirmsRadioOff = false

    // 电源策略草稿：用户改动后不被 3 秒轮询覆盖，保存后再同步。
    @State private var bootOn = true
    @State private var sleepEn = false
    @State private var sleepMin = 5
    @State private var policyDirty = false

    private var uplink: [String: P4JSON] {
        environment.endpointValue(P4Route.wifiUplink)?.objectValue?["uplink"]?.objectValue ?? [:]
    }
    private var radio: [String: P4JSON] {
        environment.endpointValue(P4Route.wifiPower)?.objectValue?["radio"]?.objectValue ?? [:]
    }

    var body: some View {
        Group {
            relaySection
            if !radio.isEmpty { powerSection }
        }
        .task { await poll() }
        .confirmationDialog(L10n.t("关闭 Wi-Fi 射频？", "Turn off the Wi-Fi radio?"),
                            isPresented: $confirmsRadioOff, titleVisibility: .visible) {
            Button(L10n.t("30 秒后关闭", "Turn off in 30 s"), role: .destructive) {
                Task { await post(P4Route.wifiPower, [P4Param("off", "1")], store: P4Route.wifiPower) }
            }
            Button(L10n.t("取消", "Cancel"), role: .cancel) {}
        } message: {
            Text(L10n.t("关闭后 App 会断开，需要给 P4-CAN 重新上电才能恢复热点（除非打开了「上电自动恢复」）。30 秒内可以撤销。",
                        "The app will disconnect. Power-cycle P4-CAN to bring the hotspot back (unless Restore on power-up is on). You can cancel within 30 s."))
        }
    }

    // MARK: 中继

    private var relaySection: some View {
        Section {
            LabeledContent(L10n.t("状态", "State"), value: relayStateText)
                .font(.subheadline)
            TextField(L10n.t("家里 Wi-Fi 名称", "Home Wi-Fi name"), text: $relaySSID)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
            SecureField(L10n.t("密码（不改可留空）", "Password (blank keeps saved)"), text: $relayPassword)
            Button(L10n.t("连接", "Connect")) { Task { await joinRelay() } }
                .disabled(busy || relaySSID.trimmingCharacters(in: .whitespaces).isEmpty)
            if uplink["enabled"]?.boolValue == true {
                Button(L10n.t("关闭中继", "Turn off relay"), role: .destructive) {
                    Task { await post(P4Route.wifiUplink, [P4Param("off", "1")], store: P4Route.wifiUplink) }
                }
                .disabled(busy)
            }
        } header: {
            Text(L10n.t("Wi-Fi 中继", "Wi-Fi relay"))
        } footer: {
            Text(L10n.t("让 P4-CAN 连上家里或手机热点的 Wi-Fi，连着 P4 热点的手机也能上网。热点本身照常工作。",
                        "P4-CAN joins your home or phone-hotspot Wi-Fi so devices on the P4 hotspot get internet. The hotspot keeps working."))
        }
    }

    private var relayStateText: String {
        guard !uplink.isEmpty else { return "—" }
        if uplink["enabled"]?.boolValue != true {
            return L10n.t("关闭 · 只能访问 192.168.4.1", "Off · only 192.168.4.1 reachable")
        }
        let ssid = uplink["ssid"]?.stringValue ?? ""
        if uplink["connected"]?.boolValue == true {
            let ip = uplink["ip"]?.stringValue ?? ""
            let rssi = uplink["rssi"]?.intValue ?? 0
            let nat = uplink["napt"]?.boolValue == true ? L10n.t("转发已开", "NAT on") : L10n.t("转发未开", "NAT off")
            return "\(ssid) · \(ip) · \(nat) · \(rssi) dBm"
        }
        if let err = uplink["error"]?.stringValue, !err.isEmpty {
            return L10n.t("正在连接 \(ssid) · \(err)", "Joining \(ssid) · \(err)")
        }
        return L10n.t("正在连接 \(ssid)…", "Joining \(ssid)…")
    }

    private func joinRelay() async {
        let ssid = relaySSID.trimmingCharacters(in: .whitespaces)
        guard (1...32).contains(ssid.count), relayPassword.count <= 63 else {
            environment.toast = P4Toast(message: L10n.t("名称 1–32 个字符，密码最多 63 个", "Name 1–32 chars, password up to 63"),
                                        style: .failure)
            return
        }
        await post(P4Route.wifiUplink, [P4Param("ssid", ssid), P4Param("password", relayPassword)],
                   store: P4Route.wifiUplink)
        relayPassword = ""
    }

    // MARK: 电源

    private var powerSection: some View {
        Section {
            LabeledContent(L10n.t("射频", "Radio"), value: radioStateText)
                .font(.subheadline)
            if radio["pending"]?.boolValue == true {
                Button(L10n.t("撤销关闭", "Cancel shutdown")) {
                    Task { await post(P4Route.wifiPower, [P4Param("cancel", "1")], store: P4Route.wifiPower) }
                }
                .disabled(busy)
            } else if radio["on"]?.boolValue == true {
                Button(L10n.t("关闭 Wi-Fi 射频", "Turn off Wi-Fi radio"), role: .destructive) { confirmsRadioOff = true }
                    .disabled(busy)
            }

            Toggle(L10n.t("上电自动恢复 Wi-Fi", "Restore Wi-Fi on power-up"),
                   isOn: Binding(get: { bootOn }, set: { bootOn = $0; policyDirty = true }))
            Toggle(L10n.t("无人连接时自动休眠", "Sleep when nobody connects"),
                   isOn: Binding(get: { sleepEn }, set: { sleepEn = $0; policyDirty = true }))
            if sleepEn {
                Stepper(value: Binding(get: { sleepMin }, set: { sleepMin = $0; policyDirty = true }), in: 1...120) {
                    Text(L10n.t("开机后 \(sleepMin) 分钟", "After \(sleepMin) min"))
                }
            }
            Button(policyDirty ? L10n.t("保存电源设置", "Save power settings") : L10n.t("已保存", "Saved")) {
                Task { await savePolicy() }
            }
            .disabled(busy || !policyDirty)
        } header: {
            Text(L10n.t("Wi-Fi 电源", "Wi-Fi power"))
        } footer: {
            Text(sleepFooter)
        }
    }

    private var radioStateText: String {
        if radio["pending"]?.boolValue == true {
            return L10n.t("即将关闭 · \(radio["offInSec"]?.intValue ?? 0) 秒", "Off in \(radio["offInSec"]?.intValue ?? 0) s")
        }
        return radio["on"]?.boolValue == true ? L10n.t("开启", "On") : L10n.t("已关闭", "Off")
    }

    private var sleepFooter: String {
        if policyDirty { return L10n.t("未保存，点「保存电源设置」生效。", "Unsaved. Tap Save power settings.") }
        if radio["sleepEn"]?.boolValue != true {
            return L10n.t("自动休眠关闭。上电自动恢复打开时，不管上次怎么关的，下次上电都会重新开热点。",
                          "Auto sleep is off. With Restore on power-up, the hotspot always comes back at the next power-up.")
        }
        if radio["sleepEverConnected"]?.boolValue == true {
            return L10n.t("本次开机已有设备连过，不会休眠。", "A device connected this boot, so it will not sleep.")
        }
        if radio["sleepSuppressed"]?.boolValue == true {
            return L10n.t("本次开机已取消自动休眠。", "Auto sleep is cancelled for this boot.")
        }
        let left = radio["sleepLeftSec"]?.intValue ?? 0
        return L10n.t("开机后 \(radio["sleepMin"]?.intValue ?? 5) 分钟内没人连就关热点 · 剩余 \(left) 秒。",
                      "Turns the hotspot off if nobody connects within \(radio["sleepMin"]?.intValue ?? 5) min · \(left) s left.")
    }

    private func savePolicy() async {
        await post(P4Route.wifiPower, [P4Param("save", "1"), P4Param("bootOn", bootOn ? "1" : "0"),
                                       P4Param("sleepEn", sleepEn ? "1" : "0"), P4Param("sleepMin", String(sleepMin))],
                   store: nil)
        policyDirty = false
        await environment.refreshEndpoint(P4Route.wifiPower)
        syncPolicy()
    }

    // MARK: 共用

    private func post(_ path: String, _ query: [P4Param], store: String?) async {
        busy = true
        defer { busy = false }
        do {
            let reply = try await environment.api.post(path, query: query)
            if let store { environment.storeEndpoint(store, reply) }
            Haptics.impact()
        } catch {
            environment.toast = P4Toast(message: AppEnvironment.friendly(error), style: .failure)
        }
        try? await Task.sleep(for: .milliseconds(800))
        await environment.refreshEndpoint(path)
    }

    private func syncPolicy() {
        guard !policyDirty, !radio.isEmpty else { return }
        bootOn = radio["bootOn"]?.boolValue ?? true
        sleepEn = radio["sleepEn"]?.boolValue ?? false
        sleepMin = Int(radio["sleepMin"]?.intValue ?? 5)
    }

    private func poll() async {
        while !Task.isCancelled {
            if !environment.isPollingPaused {
                await environment.refreshEndpoint(P4Route.wifiUplink)
                await environment.refreshEndpoint(P4Route.wifiPower)
                if !relayLoaded, let saved = uplink["ssid"]?.stringValue, !saved.isEmpty {
                    relaySSID = saved
                    relayLoaded = true
                }
                syncPolicy()
            }
            try? await Task.sleep(for: .seconds(3))
        }
    }
}
