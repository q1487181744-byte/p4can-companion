import SwiftUI

/// 四轮胎压（baicyber v3.29.3-tpms2 起）。
///
/// `GET /api/feifan/gauge` → `{tpms:[{bar, temp, ageMs, src} ×4], src, ageMs, spec:{front, rear}, counts, …}`，
/// 顺序左前 / 右前 / 左后 / 右后；固件只读解码 CAN B 上的 0x31F / 0x219。
/// 旧固件这个接口固定回 503（gauge-decode-pending），状态页就不显示这张卡。
struct TPMSCard: View {
    @EnvironmentObject private var environment: AppEnvironment

    private var gauge: [String: P4JSON] { environment.endpointValue(P4Route.feifanGauge)?.objectValue ?? [:] }
    private var wheels: [[String: P4JSON]] { gauge["tpms"]?.arrayValue?.map { $0.objectValue ?? [:] } ?? [] }
    private var spec: (front: Double?, rear: Double?) {
        let s = gauge["spec"]?.objectValue ?? [:]
        return (s["front"]?.doubleValue, s["rear"]?.doubleValue)
    }

    private static let names: [(zh: String, en: String)] = [("左前", "FL"), ("右前", "FR"), ("左后", "RL"), ("右后", "RR")]

    var body: some View {
        VStack(alignment: .leading, spacing: Theme.spacing(1.5)) {
            HStack {
                Label(L10n.t("胎压", "Tyre pressure"), systemImage: "tirepressure")
                    .font(.headline)
                Spacer()
                Text(sourceText)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Grid(horizontalSpacing: Theme.spacing(1.5), verticalSpacing: Theme.spacing(1.5)) {
                GridRow { cell(0); cell(1) }
                GridRow { cell(2); cell(3) }
            }
            if let note = lowNote {
                Label(note, systemImage: "exclamationmark.triangle.fill")
                    .font(.caption)
                    .foregroundStyle(.p4Warn)
            }
        }
        .padding(Theme.spacing(2))
        .frame(maxWidth: .infinity, alignment: .leading)
        .p4CardSurface()
        .accessibilityElement(children: .combine)
    }

    private func cell(_ index: Int) -> some View {
        let w = index < wheels.count ? wheels[index] : [:]
        let bar = w["bar"]?.doubleValue
        let low = isLow(index: index, bar: bar)
        return VStack(alignment: .leading, spacing: 2) {
            Text(L10n.t(Self.names[index].zh, Self.names[index].en))
                .font(.caption)
                .foregroundStyle(.secondary)
            HStack(alignment: .firstTextBaseline, spacing: 2) {
                Text(bar.map { String(format: "%.2f", $0) } ?? "—")
                    .font(.system(.title3, design: .rounded).weight(.semibold))
                    .monospacedDigit()
                    .foregroundStyle(low ? Color.p4Warn : Color.primary)
                if bar != nil {
                    Text("bar").font(.caption2).foregroundStyle(.secondary)
                }
            }
            Text(w["temp"]?.doubleValue.map { String(format: "%.0f °C", $0) } ?? " ")
                .font(.caption2)
                .foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(Theme.spacing(1.25))
        .background(Color.p4Background.opacity(0.6), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
    }

    /// 比车机标定值低 0.3 bar 以上算偏低（车机自己的胎压报警阈值约低 25%，这里提前提示）。
    private func isLow(index: Int, bar: Double?) -> Bool {
        guard let bar else { return false }
        let target = index < 2 ? spec.front : spec.rear
        guard let target, target > 0 else { return false }
        return bar < target - 0.3
    }

    private var lowNote: String? {
        let low = (0..<4).filter { isLow(index: $0, bar: $0 < wheels.count ? wheels[$0]["bar"]?.doubleValue : nil) }
        guard !low.isEmpty else { return nil }
        let names = low.map { L10n.t(Self.names[$0].zh, Self.names[$0].en) }.joined(separator: L10n.t("、", ", "))
        return L10n.t("\(names) 胎压偏低，比车机标定值低 0.3 bar 以上", "\(names) below the placard by more than 0.3 bar")
    }

    private var sourceText: String {
        guard let age = gauge["ageMs"]?.intValue, gauge["src"]?.stringValue != nil else {
            return L10n.t("等待 0x31F / 0x219", "Waiting for 0x31F / 0x219")
        }
        return L10n.t("\(age / 1000) 秒前", "\(age / 1000) s ago")
    }
}

extension TPMSCard {
    /// 状态页里是否显示：接口存在（不是旧固件的 503）就显示。
    static func isAvailable(_ environment: AppEnvironment) -> Bool {
        environment.endpointValue(P4Route.feifanGauge)?.objectValue?["tpms"] != nil
    }
}
