import SwiftUI
import UIKit

// iOS 16 兼容层：把工程里用到的 iOS 17+ SwiftUI 接口包成同一套名字。
// 17+ 走系统原接口，16 走回退实现；新系统上的行为保持不变。

// MARK: - 触感反馈（对应 .sensoryFeedback）

enum P4Haptic {
    case soft
    case solid(intensity: Double)
    case selection
    case success
    case error

    @available(iOS 17.0, *)
    var sensory: SensoryFeedback {
        switch self {
        case .soft: return .impact(flexibility: .soft)
        case .solid(let intensity): return .impact(flexibility: .solid, intensity: intensity)
        case .selection: return .selection
        case .success: return .success
        case .error: return .error
        }
    }

    @MainActor
    func play() {
        switch self {
        case .soft:
            UIImpactFeedbackGenerator(style: .soft).impactOccurred()
        case .solid(let intensity):
            UIImpactFeedbackGenerator(style: .rigid).impactOccurred(intensity: CGFloat(intensity))
        case .selection:
            UISelectionFeedbackGenerator().selectionChanged()
        case .success:
            UINotificationFeedbackGenerator().notificationOccurred(.success)
        case .error:
            UINotificationFeedbackGenerator().notificationOccurred(.error)
        }
    }
}

extension View {
    /// iOS 17+ 走系统 `.sensoryFeedback`；iOS 16 在 trigger 变化且 condition 成立时用 UIKit generator 补一次。
    func p4SensoryFeedback<T: Equatable>(
        _ feedback: P4Haptic,
        trigger: T,
        condition: @escaping (T, T) -> Bool = { _, _ in true }
    ) -> some View {
        modifier(P4SensoryFeedbackModifier(feedback: feedback, trigger: trigger, condition: condition))
    }
}

private struct P4SensoryFeedbackModifier<T: Equatable>: ViewModifier {
    let feedback: P4Haptic
    let trigger: T
    let condition: (T, T) -> Bool
    @State private var previous: T?

    @ViewBuilder
    func body(content: Content) -> some View {
        if #available(iOS 17.0, *) {
            content.sensoryFeedback(feedback.sensory, trigger: trigger) { old, new in
                condition(old, new)
            }
        } else {
            content
                .onChange(of: trigger) { new in
                    let old = previous
                    previous = new
                    if let old, condition(old, new) {
                        feedback.play()
                    }
                }
                .onAppear { previous = trigger }
        }
    }
}

// MARK: - 滚动内容边距（对应 contentMargins(_:_:for: .scrollContent)）

extension View {
    @ViewBuilder
    func p4ContentMargins(_ edges: Edge.Set, _ length: CGFloat) -> some View {
        if #available(iOS 17.0, *) {
            contentMargins(edges, length, for: .scrollContent)
        } else {
            padding(edges, length)
        }
    }
}

// MARK: - 宽度随容器封顶（对应 containerRelativeFrame(.horizontal)）

extension View {
    /// 宽度 = min(容器宽, cap)，并居中。
    @ViewBuilder
    func p4ContentWidthCap(_ cap: CGFloat) -> some View {
        if #available(iOS 17.0, *) {
            containerRelativeFrame(.horizontal) { length, _ in min(length, cap) }
        } else {
            // 外层把可用宽度限制到 cap，内层贪婪撑满，等价于取 min 并居中。
            frame(maxWidth: .infinity).frame(maxWidth: cap)
        }
    }
}

// MARK: - 尺寸变化回调（对应 onGeometryChange(for: CGSize.self)）

private struct P4SizePreferenceKey: PreferenceKey {
    static let defaultValue: CGSize = .zero
    static func reduce(value: inout CGSize, nextValue: () -> CGSize) {
        value = nextValue()
    }
}

extension View {
    @ViewBuilder
    func p4OnSizeChange(_ action: @escaping (CGSize) -> Void) -> some View {
        if #available(iOS 17.0, *) {
            onGeometryChange(for: CGSize.self, of: { $0.size }, action: action)
        } else {
            background(
                GeometryReader { proxy in
                    Color.clear.preference(key: P4SizePreferenceKey.self, value: proxy.size)
                }
            )
            .onPreferenceChange(P4SizePreferenceKey.self) { size in
                action(size)
            }
        }
    }
}

// MARK: - 模糊替换转场（对应 .blurReplace）

extension AnyTransition {
    static func p4BlurReplace(downUp: Bool = false) -> AnyTransition {
        if #available(iOS 17.0, *) {
            return p4BlurReplace17(downUp: downUp)
        }
        return .opacity
    }
}

@available(iOS 17.0, *)
private func p4BlurReplace17(downUp: Bool) -> AnyTransition {
    downUp ? AnyTransition(.blurReplace(.downUp)) : AnyTransition(.blurReplace)
}

// MARK: - 导航栏紧凑大标题（对应 toolbarTitleDisplayMode(.inlineLarge)）

extension View {
    @ViewBuilder
    func p4CompactLargeTitle() -> some View {
        if #available(iOS 17.0, *) {
            toolbarTitleDisplayMode(.inlineLarge)
        } else {
            navigationBarTitleDisplayMode(.inline)
        }
    }
}


// MARK: - iOS 17 Spring(duration:bounce:) 的 iOS 16 等价实现

/// iOS 17 的 `Spring(duration:bounce:)` 在 iOS 16 不可用；这里用 `response` / `dampingFraction` 表达同一组参数。
struct P4SpringSpec {
    var duration: Double
    var bounce: Double
}

extension Animation {
    static func p4Spring(duration: Double, bounce: Double) -> Animation {
        let damping = max(0.05, min(1.0, 1.0 - bounce))
        return .spring(response: max(0.05, duration), dampingFraction: damping, blendDuration: 0)
    }

    static func p4Spring(_ spec: P4SpringSpec) -> Animation {
        p4Spring(duration: spec.duration, bounce: spec.bounce)
    }

    /// 带初速度的弹簧（对应 iOS 17 的 interpolatingSpring(Spring, initialVelocity:)）。
    static func p4Spring(_ spec: P4SpringSpec, initialVelocity: Double) -> Animation {
        let omega = 2 * Double.pi / max(0.05, spec.duration)
        let dampingRatio = max(0.05, min(1.0, 1.0 - spec.bounce))
        return .interpolatingSpring(
            mass: 1,
            stiffness: omega * omega,
            damping: 2 * dampingRatio * omega,
            initialVelocity: initialVelocity
        )
    }
}
