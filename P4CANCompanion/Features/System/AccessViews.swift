import SwiftUI

/// 连接密码登录：板子设了密码、钥匙串里的 token / 密码又续不上会话时弹出。
struct AccessLoginSheet: View {
    @EnvironmentObject private var environment: AppEnvironment
    @Environment(\.dismiss) private var dismiss
    @State private var password = ""
    @State private var remember = true
    @State private var busy = false
    @State private var error: String?
    @FocusState private var focused: Bool

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    SecureField(L10n.t("连接密码", "Connection password"), text: $password)
                        .textContentType(.password)
                        .focused($focused)
                        .submitLabel(.go)
                        .onSubmit { Task { await submit() } }
                    Toggle(L10n.t("记住密码（存在钥匙串）", "Remember (stored in Keychain)"), isOn: $remember)
                } footer: {
                    if let error {
                        Text(error).foregroundStyle(.p4Err)
                    } else {
                        Text(L10n.t("这台 P4-CAN 设了连接密码，输入后才能读取和控制。会话 12 小时内有效，到期 App 会自动续上。",
                                    "This P4-CAN has a connection password. The session lasts 12 hours and the app renews it automatically."))
                    }
                }
            }
            .navigationTitle(L10n.t("需要连接密码", "Password required"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(L10n.t("稍后", "Later")) {
                        environment.needsAccessLogin = false
                        dismiss()
                    }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button(L10n.t("解锁", "Unlock")) { Task { await submit() } }
                        .disabled(busy || password.isEmpty)
                }
            }
            .onAppear { focused = true }
        }
        .interactiveDismissDisabled(busy)
    }

    private func submit() async {
        guard !password.isEmpty, !busy else { return }
        busy = true
        defer { busy = false }
        do {
            try await environment.login(password: password, remember: remember)
            password = ""
            dismiss()
        } catch {
            password = ""
            self.error = AppEnvironment.friendly(error)
            focused = true
        }
    }
}

extension View {
    /// 挂在一个常驻页面上：`needsAccessLogin` 置位时弹登录。全 App 只挂一处，避免重复弹窗。
    func p4AccessGate(_ environment: AppEnvironment) -> some View {
        // iOS 16 没有 @Bindable：直接构造 Binding，外层页面通过 @EnvironmentObject 订阅变化。
        sheet(isPresented: Binding(
            get: { environment.needsAccessLogin },
            set: { environment.needsAccessLogin = $0 }
        )) {
            AccessLoginSheet()
                .environmentObject(environment)
        }
    }
}

/// 系统页：连接密码设置。
struct AccessSettingsView: View {
    @EnvironmentObject private var environment: AppEnvironment
    @State private var current = ""
    @State private var newPassword = ""
    @State private var confirm = ""
    @State private var busy = false
    @State private var confirmsClear = false

    private var status: P4AccessStatus? { environment.accessStatus }
    private var configured: Bool { status?.configured ?? false }

    var body: some View {
        Form {
            Section {
                LabeledContent(L10n.t("状态", "State"), value: stateText)
                if let board = status?.board, !board.isEmpty {
                    LabeledContent(L10n.t("板子", "Board"), value: board)
                        .font(.subheadline.monospaced())
                }
            } footer: {
                Text(L10n.t("设了连接密码后，其他连到 P4 热点或中继网络的设备都要先输密码才能控制。密码只存在本机钥匙串里。",
                            "With a connection password, any other device on the P4 hotspot or relay network must enter it before it can control the car. The password is stored only in this phone's Keychain."))
            }

            Section {
                if configured {
                    SecureField(L10n.t("当前密码", "Current password"), text: $current)
                        .textContentType(.password)
                }
                SecureField(L10n.t("新密码（至少 8 位）", "New password (8+ characters)"), text: $newPassword)
                    .textContentType(.newPassword)
                SecureField(L10n.t("再输一次", "Confirm"), text: $confirm)
                    .textContentType(.newPassword)
                Button(configured ? L10n.t("修改密码", "Change password") : L10n.t("设置密码", "Set password")) {
                    Task { await change(to: newPassword) }
                }
                .disabled(busy || !canSave)
            } header: {
                Text(configured ? L10n.t("修改密码", "Change") : L10n.t("设置密码", "Set"))
            } footer: {
                if !newPassword.isEmpty, newPassword.count < 8 {
                    Text(L10n.t("至少 8 位", "At least 8 characters")).foregroundStyle(.p4Warn)
                } else if !confirm.isEmpty, confirm != newPassword {
                    Text(L10n.t("两次输入不一致", "Passwords don't match")).foregroundStyle(.p4Warn)
                }
            }

            if configured {
                Section {
                    Button(L10n.t("清空密码", "Remove password"), role: .destructive) { confirmsClear = true }
                        .disabled(busy || current.isEmpty)
                } footer: {
                    Text(L10n.t("清空后任何能连到板子的设备都可直接访问。清空需要连在板子自己的热点上，并先在上方填当前密码。",
                                "After removal, any device that can reach the board has full access. Removal requires the board's own hotspot and the current password above."))
                }
            }
        }
        .navigationTitle(L10n.t("连接密码", "Connection password"))
        .navigationBarTitleDisplayMode(.inline)
        .overlay(alignment: .bottom) { ToastOverlay() }
        .task { await environment.refreshAccessStatus() }
        .confirmationDialog(L10n.t("清空连接密码？", "Remove the connection password?"),
                            isPresented: $confirmsClear, titleVisibility: .visible) {
            Button(L10n.t("清空", "Remove"), role: .destructive) { Task { await change(to: "") } }
            Button(L10n.t("取消", "Cancel"), role: .cancel) {}
        }
    }

    private var stateText: String {
        guard let status else { return "—" }
        if !status.configured { return L10n.t("未设置 · 任何人连上即可控制", "Not set · anyone connected has access") }
        return status.authorized ? L10n.t("已设置 · 本机已登录", "Set · this phone is signed in")
                                 : L10n.t("已设置 · 未登录", "Set · not signed in")
    }

    private var canSave: Bool {
        newPassword.count >= 8 && newPassword.count <= 64 && newPassword == confirm && (!configured || !current.isEmpty)
    }

    private func change(to password: String) async {
        busy = true
        defer { busy = false }
        do {
            try await environment.changeAccessPassword(current: current, newPassword: password)
            current = ""; newPassword = ""; confirm = ""
            environment.toast = P4Toast(message: password.isEmpty ? L10n.t("已清空连接密码", "Password removed")
                                                                  : L10n.t("已保存连接密码", "Password saved"),
                                        style: .success)
            Haptics.success()
        } catch {
            environment.toast = P4Toast(message: AppEnvironment.friendly(error), style: .failure)
        }
    }
}
