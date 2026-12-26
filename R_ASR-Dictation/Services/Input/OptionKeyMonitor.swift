import AppKit
import Carbon
import Foundation
import Combine

@MainActor
final class OptionKeyMonitor: ObservableObject {
    @Published var isMonitoring = true // Satisfy ObservableObject
    
    private var globalMonitor: Any?
    private var localMonitor: Any?
    
    private var triggerKey: SmartModifierKey = .optionAny

    private var lastTriggerKeyUpTime: TimeInterval = 0
    private var isPotentialHold = false
    private var holdTimer: Timer?
    private var isPushToTalkActive = false

    // 操作冷却：start/stop 动作后忽略后续按键，防止三连击等场景引发状态混乱
    private var lastActionTime: TimeInterval = 0

    // Constants
    private let doubleTapThreshold: TimeInterval = 0.3
    private let holdThreshold: TimeInterval = 0.35
    private let actionCooldown: TimeInterval = 0.3 // 与 doubleTapThreshold 一致

    // State
    private var isRecording: Bool = false
    
    init() {
        startMonitoring()
    }

    func setTriggerKey(_ key: SmartModifierKey) {
        // 调用方监听的是任意 UserDefaults 变化（窗口状态、AppStorage 等都会触发）；
        // 键没变就不能重置状态机，否则按住说话中途被清掉 isPushToTalkActive，松手不再停止
        guard key != triggerKey else { return }
        triggerKey = key
        lastTriggerKeyUpTime = 0
        isPotentialHold = false
        isPushToTalkActive = false
        holdTimer?.invalidate()
        holdTimer = nil
    }
    
    // Cleanup must be called explicitly before deallocation if Timer is running
    func cleanup() {
        stopMonitoring()
    }
    
    func updateRecordingState(_ isRecording: Bool) {
        self.isRecording = isRecording
        // 录音状态变化时清理中间检测状态
        // 注意：不清理 isPushToTalkActive，它只在按键释放时通过 triggerPushToTalkStop() 清除
        isPotentialHold = false
        lastTriggerKeyUpTime = 0
        holdTimer?.invalidate()
        holdTimer = nil
    }
    
    private func startMonitoring() {
        // 全局监控 (应用在后台时)
        // NSEvent.addGlobalMonitorForEvents handler executes on a background thread usually?
        // But we wrap it in Task { @MainActor } to be safe.
        globalMonitor = NSEvent.addGlobalMonitorForEvents(matching: .flagsChanged) { [weak self] event in
            Task { @MainActor in
                self?.handleFlagsChanged(event)
            }
        }
        
        // 本地监控 (应用在前台时)
        // Local monitor expects return event
        localMonitor = NSEvent.addLocalMonitorForEvents(matching: .flagsChanged) { [weak self] event in
            self?.handleFlagsChanged(event)
            return event
        }
    }
    
    private func stopMonitoring() {
        if let globalMonitor {
            NSEvent.removeMonitor(globalMonitor)
        }
        if let localMonitor {
            NSEvent.removeMonitor(localMonitor)
        }
        globalMonitor = nil
        localMonitor = nil
        holdTimer?.invalidate()
        holdTimer = nil
    }
    
    private func handleFlagsChanged(_ event: NSEvent) {
        let keyCode = UInt16(event.keyCode)
        guard triggerKey.keyCodes.contains(keyCode) else { return }

        let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        // 只检查功能性修饰位（cmd/ctrl/option/shift）：CapsLock、fn 等
        // 锁定/无关位不应让触发键判断失效（否则开着 CapsLock 时双击/长按完全失灵）
        let otherFunctionalModifiers = flags
            .intersection([.command, .control, .option, .shift])
            .subtracting(triggerKey.modifierFlag)
        let isOnlyTrigger = otherFunctionalModifiers.isEmpty
        let isTriggerDown = flags.contains(triggerKey.modifierFlag)

        if isTriggerDown {
            if isOnlyTrigger {
                handleTriggerKeyDown()
            }
        } else {
            if isPotentialHold || isPushToTalkActive {
                handleTriggerKeyUp()
            }
        }
    }

    private func handleTriggerKeyDown() {
        guard !isPotentialHold && !isPushToTalkActive else { return }
        guard Date().timeIntervalSince1970 - lastActionTime > actionCooldown else { return }

        isPotentialHold = true
        
        // 如果当前是空闲状态，启动长按计时器
        if !isRecording {
            holdTimer?.invalidate()
            holdTimer = Timer.scheduledTimer(withTimeInterval: holdThreshold, repeats: false) { [weak self] _ in
                Task { @MainActor in
                    self?.triggerPushToTalkStart()
                }
            }
        }
    }

    private func handleTriggerKeyUp() {
        // 长按模式（PTT）不受冷却期限制：释放按键必须立即停止
        if !isPushToTalkActive {
            guard Date().timeIntervalSince1970 - lastActionTime > actionCooldown else {
                // 冷却期内：清理可能残留的 hold 状态，避免 Timer 泄漏
                holdTimer?.invalidate()
                holdTimer = nil
                isPotentialHold = false
                return
            }
        }

        holdTimer?.invalidate()
        holdTimer = nil
        isPotentialHold = false
        
        let now = Date().timeIntervalSince1970
        
        if isPushToTalkActive {
            // 长按结束 -> 结束
            triggerPushToTalkStop()
        } else {
            // 短按
            if isRecording {
                // 录音中单击 -> 结束
                postNotification(.smartOptionKeyStop)
            } else {
                // 空闲中单击 -> 检查双击
                if now - lastTriggerKeyUpTime < doubleTapThreshold {
                    // 双击 -> 开始
                    postNotification(.smartOptionKeyStart)
                    lastTriggerKeyUpTime = 0
                } else {
                    lastTriggerKeyUpTime = now
                }
            }
        }
    }
    
    private func triggerPushToTalkStart() {
        isPushToTalkActive = true
        isPotentialHold = false // 状态转移为 PTT
        postNotification(.smartOptionKeyStart)
    }
    
    private func triggerPushToTalkStop() {
        isPushToTalkActive = false
        postNotification(.smartOptionKeyStop)
    }
    
    private func postNotification(_ name: Notification.Name) {
        lastActionTime = Date().timeIntervalSince1970
        NotificationCenter.default.post(name: name, object: nil)
    }
}
