import SwiftUI
import UIKit

/// 可选的 App 图标；rawValue 与 Assets.xcassets 里的 appiconset 同名。
enum AppIconChoice: String, CaseIterable, Identifiable {
    case aurora = "AppIcon"
    case racing = "AppIcon-Racing"
    case signal = "AppIcon-Signal"
    case ember = "AppIcon-Ember"
    case stealth = "AppIcon-Stealth"
    case daylight = "AppIcon-Daylight"

    var id: String { rawValue }

    /// 系统用 nil 表示默认图标
    var alternateName: String? { self == .aurora ? nil : rawValue }
    var previewAsset: String { rawValue + "-Preview" }

    @MainActor var title: String {
        switch self {
        case .aurora: return L10n.t("极光", "Aurora")
        case .racing: return L10n.t("赛道", "Racing")
        case .signal: return L10n.t("信号", "Signal")
        case .ember: return L10n.t("余烬", "Ember")
        case .stealth: return L10n.t("暗夜", "Stealth")
        case .daylight: return L10n.t("日光", "Daylight")
        }
    }

    @MainActor var detail: String {
        switch self {
        case .aurora: return L10n.t("默认", "Default")
        case .racing: return L10n.t("蓝白红", "Blue, white, red")
        case .signal: return L10n.t("蓝绿橙", "Blue, green, orange")
        case .ember: return L10n.t("红橙黄", "Red, orange, yellow")
        case .stealth: return L10n.t("白灰红", "White, grey, red")
        case .daylight: return L10n.t("白底", "Light background")
        }
    }

    @MainActor static var current: AppIconChoice {
        UIApplication.shared.alternateIconName.flatMap(AppIconChoice.init(rawValue:)) ?? .aurora
    }
}

/// 系统 → App 图标：选择主屏幕图标。
struct AppIconView: View {
    @EnvironmentObject private var environment: AppEnvironment
    @State private var selected = AppIconChoice.current
    @State private var isChanging = false

    var body: some View {
        Form {
            Section {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 92), spacing: 12)], spacing: 20) {
                    ForEach(AppIconChoice.allCases) { choice in
                        cell(choice)
                    }
                }
                .padding(.vertical, 12)
            } footer: {
                Text(L10n.t("更换后系统会弹出提示。主屏幕设为深色或着色图标时，颜色由系统外观决定。",
                            "iOS shows a confirmation after the change. With dark or tinted Home Screen icons, the system appearance decides the colors."))
            }
        }
        .navigationTitle(L10n.t("App 图标", "App Icon"))
        .navigationBarTitleDisplayMode(.inline)
    }

    private func cell(_ choice: AppIconChoice) -> some View {
        let isSelected = choice == selected
        return Button {
            Task { await apply(choice) }
        } label: {
            VStack(spacing: 8) {
                Image(choice.previewAsset)
                    .resizable()
                    .frame(width: 72, height: 72)
                    .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
                    .overlay {
                        RoundedRectangle(cornerRadius: 16, style: .continuous)
                            .strokeBorder(.primary.opacity(0.12), lineWidth: 0.5)
                    }
                    .padding(5)
                    .overlay {
                        RoundedRectangle(cornerRadius: 21, style: .continuous)
                            .strokeBorder(isSelected ? P4Palette.blue : .clear, lineWidth: 2.5)
                    }
                VStack(spacing: 2) {
                    Text(choice.title)
                        .font(.subheadline.weight(isSelected ? .semibold : .regular))
                        .foregroundStyle(.primary)
                    Text(choice.detail)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                }
            }
            .frame(maxWidth: .infinity, alignment: .top)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(choice.title)，\(choice.detail)")
        .accessibilityAddTraits(isSelected ? [.isButton, .isSelected] : .isButton)
    }

    private func apply(_ choice: AppIconChoice) async {
        guard choice != selected, !isChanging else { return }
        isChanging = true
        selected = choice
        defer { isChanging = false }
        do {
            try await UIApplication.shared.setAlternateIconName(choice.alternateName)
        } catch {
            environment.toast = P4Toast(
                message: L10n.t("图标更换失败：\(error.localizedDescription)", "Could not change the icon: \(error.localizedDescription)"),
                style: .failure
            )
        }
        selected = AppIconChoice.current
    }
}
