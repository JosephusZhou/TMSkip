import AppKit
import CoreServices
import Foundation

// MARK: - 纯决策逻辑（可注入时钟，供单元测试）

/// Stateless decision core for automatic scanning. Every time-dependent rule
/// takes `now` as a parameter instead of reading the clock directly, so the
/// throttle / catch-up / merge behaviour is fully testable.
enum AutoScanLogic {
    /// Whether the interval timer is a trigger source for this mode.
    static func usesTimer(_ mode: ScanTriggerMode) -> Bool {
        mode == .intervalOnly || mode == .intervalAndFSEvents
    }

    /// Whether the FSEvents stream is a trigger source for this mode.
    static func usesFSEvents(_ mode: ScanTriggerMode) -> Bool {
        mode == .fsEventsOnly || mode == .intervalAndFSEvents
    }

    /// Minimum-interval throttle gate (PLAN §2.1 合流节流). High-frequency
    /// `node_modules` writes must not trigger back-to-back scans even after the
    /// FSEvents debounce window.
    static func allowsScan(now: Date, lastScanAt: Date?, minInterval: TimeInterval) -> Bool {
        guard let lastScanAt else { return true }
        return now.timeIntervalSince(lastScanAt) >= minInterval
    }

    /// The minimum gap enforced between any two automatic scans, regardless of
    /// trigger source. The hard 5-minute floor (PLAN §2.1) prevents hammering;
    /// the user-configured interval is the cadence the user actually expects, so
    /// it must also throttle FSEvents-driven scans — otherwise "每天" would
    /// still rescan every few minutes whenever the home directory is active.
    static func effectiveMinInterval(
        minRescanInterval: TimeInterval,
        scanInterval: TimeInterval
    ) -> TimeInterval {
        max(minRescanInterval, scanInterval)
    }

    /// Seconds remaining until the next interval deadline. `0` means "due now"
    /// — covering both the never-scanned launch case and an overdue catch-up.
    static func secondsUntilDeadline(now: Date, lastScanAt: Date?, interval: TimeInterval) -> TimeInterval {
        guard let lastScanAt else { return 0 }
        return max(0, interval - now.timeIntervalSince(lastScanAt))
    }

    /// 本地日历下 `referenceDate` 当天的 `HH:mm:00` 时刻。
    static func dailyTargetDate(
        onSameDayAs referenceDate: Date,
        hour: Int,
        minute: Int,
        calendar: Calendar = .current
    ) -> Date {
        var components = calendar.dateComponents([.year, .month, .day], from: referenceDate)
        components.hour = AppSettings.sanitizedDailyHour(hour)
        components.minute = AppSettings.sanitizedDailyMinute(minute)
        components.second = 0
        return calendar.date(from: components) ?? referenceDate
    }

    /// 判断当日设定的 `HH:mm` 是否已到达且尚未在该时刻之后扫描过（用于启动/唤醒补扫及到点触发）。
    static func isDailyScanDue(
        now: Date,
        lastScanAt: Date?,
        hour: Int,
        minute: Int,
        calendar: Calendar = .current
    ) -> Bool {
        let todayTarget = dailyTargetDate(
            onSameDayAs: now,
            hour: hour,
            minute: minute,
            calendar: calendar
        )
        guard now >= todayTarget else { return false }
        guard let lastScanAt else { return true }
        return lastScanAt < todayTarget
    }

    /// 计算下一次「每天」定时触发时间；当 `allowCatchUp` 为 `true` 且当日时刻已错过时返回 `now`（需立即补扫）。
    static func nextDailyScanDate(
        now: Date,
        lastScanAt: Date?,
        hour: Int,
        minute: Int,
        allowCatchUp: Bool,
        calendar: Calendar = .current
    ) -> Date {
        let todayTarget = dailyTargetDate(
            onSameDayAs: now,
            hour: hour,
            minute: minute,
            calendar: calendar
        )
        if now < todayTarget {
            return todayTarget
        }
        if allowCatchUp, isDailyScanDue(now: now, lastScanAt: lastScanAt, hour: hour, minute: minute, calendar: calendar) {
            return now
        }
        let todayStart = calendar.startOfDay(for: now)
        let tomorrow = calendar.date(byAdding: .day, value: 1, to: todayStart) ?? now.addingTimeInterval(86_400)
        return dailyTargetDate(onSameDayAs: tomorrow, hour: hour, minute: minute, calendar: calendar)
    }

    /// 距下一次「每天」定时触发的剩余秒数；`0` 表示需要立即补扫或已到点。
    static func secondsUntilDailyDeadline(
        now: Date,
        lastScanAt: Date?,
        hour: Int,
        minute: Int,
        allowCatchUp: Bool,
        calendar: Calendar = .current
    ) -> TimeInterval {
        let next = nextDailyScanDate(
            now: now,
            lastScanAt: lastScanAt,
            hour: hour,
            minute: minute,
            allowCatchUp: allowCatchUp,
            calendar: calendar
        )
        return max(0, next.timeIntervalSince(now))
    }

    /// 统一触发门禁：
    /// - 所有来源均受 5 分钟硬底线约束，防止连环扫描。
    /// - 「每天」的定时/补扫以“当日 HH:mm 是否已到期且未扫”为准，不被 FSEvents 的 24 小时冷却推迟。
    /// - 其余情况（含「每天」下的 FSEvents 触发）保持 `effectiveMinInterval` 节流。
    static func allowsTrigger(
        _ trigger: AutoScanCoordinator.Trigger,
        now: Date,
        lastScanAt: Date?,
        scanInterval: ScanInterval,
        dailyHour: Int,
        dailyMinute: Int,
        minRescanInterval: TimeInterval,
        calendar: Calendar = .current
    ) -> Bool {
        guard allowsScan(now: now, lastScanAt: lastScanAt, minInterval: minRescanInterval) else {
            return false
        }
        if scanInterval == .daily, trigger == .interval || trigger == .startup {
            return isDailyScanDue(
                now: now,
                lastScanAt: lastScanAt,
                hour: dailyHour,
                minute: dailyMinute,
                calendar: calendar
            )
        }
        let interval = TimeInterval(scanInterval.rawValue) * 60
        let effectiveMin = effectiveMinInterval(
            minRescanInterval: minRescanInterval,
            scanInterval: interval
        )
        return allowsScan(now: now, lastScanAt: lastScanAt, minInterval: effectiveMin)
    }

    /// 合并手动扫描期间被延后的自动触发源；定时/启动来源优先于 FSEvents，
    /// 避免把纯 FSEvents 触发错当成定时补扫而绕过 24 小时冷却。
    static func mergeDeferredTrigger(
        existing: AutoScanCoordinator.Trigger?,
        incoming: AutoScanCoordinator.Trigger
    ) -> AutoScanCoordinator.Trigger {
        guard let existing else { return incoming }
        if existing == .fsEvents, incoming != .fsEvents {
            return incoming
        }
        return existing
    }

    /// Merge fresh candidates into the pending queue, de-duplicating by path.
    /// Existing entries win: they may already carry a computed size / state.
    static func mergePending(existing: [ScanCandidate], incoming: [ScanCandidate]) -> [ScanCandidate] {
        var merged = existing
        var known = Set(existing.map(\.path))
        known.reserveCapacity(known.count + incoming.count)
        for candidate in incoming where !known.contains(candidate.path) {
            merged.append(candidate)
            known.insert(candidate.path)
        }
        return merged
    }

    /// Hits that already carry the TM exclusion marker on disk.
    static func alreadyExcluded(from hits: [ScanEngine.Hit]) -> [ScanEngine.Hit] {
        hits.filter { $0.alreadyExcluded == true }
    }

    /// Hits that still need an exclusion (not excluded, or state unknown).
    static func fresh(from hits: [ScanEngine.Hit]) -> [ScanEngine.Hit] {
        hits.filter { $0.alreadyExcluded != true }
    }
}

// MARK: - FSEvents 薄壳

/// Thin wrapper around a C `FSEventStream`. The stream is scheduled on a
/// background dispatch queue; every callback hops back to the MainActor via
/// the `@Sendable` onChange closure (PLAN §11: callback is never touched on
/// the stream queue itself).
final class FSEventsWatcher: @unchecked Sendable {
    private var stream: FSEventStreamRef?
    private let queue = DispatchQueue(label: "app.tmskip.fsevents", qos: .utility)
    private var onChange: (@Sendable () -> Void)?
    private(set) var isRunning = false

    func start(paths: [String], latency: CFTimeInterval, onChange: @escaping @Sendable () -> Void) {
        stop()
        self.onChange = onChange

        var context = FSEventStreamContext(
            version: 0,
            info: Unmanaged.passUnretained(self).toOpaque(),
            retain: nil,
            release: nil,
            copyDescription: nil
        )

        guard let stream = FSEventStreamCreate(
            kCFAllocatorDefault,
            { _, info, _, _, _, _ in
                guard let info else { return }
                Unmanaged<FSEventsWatcher>.fromOpaque(info).takeUnretainedValue().fire()
            },
            &context,
            paths as CFArray,
            FSEventStreamEventId(kFSEventStreamEventIdSinceNow),
            latency,
            UInt32(kFSEventStreamCreateFlagNone)
        ) else {
            self.onChange = nil
            return
        }

        self.stream = stream
        FSEventStreamSetDispatchQueue(stream, queue)
        FSEventStreamStart(stream)
        isRunning = true
    }

    func stop() {
        guard let stream else {
            isRunning = false
            return
        }
        FSEventStreamStop(stream)
        FSEventStreamInvalidate(stream)
        FSEventStreamRelease(stream)
        self.stream = nil
        onChange = nil
        isRunning = false
    }

    private func fire() {
        onChange?()
    }

    deinit {
        if let stream {
            FSEventStreamStop(stream)
            FSEventStreamInvalidate(stream)
            FSEventStreamRelease(stream)
        }
    }
}

// MARK: - Coordinator

/// Merges the interval timer and the FSEvents stream into one throttled
/// automatic-scan entry point. Owned by `AppModel`; never touches the manual
/// `scanPhase` state machine.
@MainActor
final class AutoScanCoordinator {
    enum ReconfigureReason {
        case lifecycleOrWake
        case settingsChanged
    }

    enum Trigger: Equatable {
        case startup
        case interval
        case fsEvents
    }

    private weak var model: AppModel?
    private let watcher = FSEventsWatcher()

    private var timerTask: Task<Void, Never>?
    private var scanTask: Task<Void, Never>?
    nonisolated(unsafe) private var wakeObserver: NSObjectProtocol?

    /// Anchor for interval scheduling; persisted copy lives in AppSettings.
    private(set) var lastScanAt: Date?
    /// Set when an automatic trigger arrived while a manual scan was busy;
    /// one catch-up scan runs once the manual task finishes (PRD §6.2).
    private var pendingTriggerAfterManual: Trigger?
    private var isScanning = false

    /// PRD §6.4.1: same wave of filesystem changes is coalesced.
    let fsDebounce: TimeInterval = 30
    /// PLAN §2.1: hard floor between two automatic scans, whatever the source.
    let minRescanInterval: TimeInterval = 300
    /// Short delay before the first launch catch-up so startup stays responsive.
    let startupGrace: TimeInterval = 8

    init(model: AppModel) {
        self.model = model
        self.lastScanAt = model.settings.lastAutoScanAt
    }

    deinit {
        if let observer = wakeObserver {
            NSWorkspace.shared.notificationCenter.removeObserver(observer)
        }
    }

    // MARK: Lifecycle (follows autoScanEnabled + triggerMode + FDA)

    /// (Re)build timer / stream from the current settings and FDA state.
    /// Safe to call on every relevant settings diff — it only restarts what
    /// actually needs restarting.
    func reconfigure(reason: ReconfigureReason = .lifecycleOrWake) {
        guard let model else { return }
        let settings = model.settings
        let active = settings.autoScanEnabled && model.fdaService.isGranted

        guard active else {
            stopTimer()
            watcher.stop()
            removeWakeObserver()
            return
        }

        ensureWakeObserver()

        if AutoScanLogic.usesTimer(settings.triggerMode) {
            startTimer(settings: settings, reason: reason)
        } else {
            stopTimer()
        }

        if AutoScanLogic.usesFSEvents(settings.triggerMode) {
            startWatcher()
        } else {
            watcher.stop()
        }
    }

    func stop() {
        stopTimer()
        watcher.stop()
        removeWakeObserver()
    }

    private func ensureWakeObserver() {
        guard wakeObserver == nil else { return }
        wakeObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didWakeNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.reconfigure(reason: .lifecycleOrWake)
            }
        }
    }

    private func removeWakeObserver() {
        guard let observer = wakeObserver else { return }
        NSWorkspace.shared.notificationCenter.removeObserver(observer)
        wakeObserver = nil
    }

    private enum TimerScheduleKey: Equatable {
        case fixed(minutes: Int)
        case daily(hour: Int, minute: Int)
    }

    private func stopTimer() {
        timerTask?.cancel()
        timerTask = nil
        currentScheduleKey = nil
    }

    private func startTimer(settings: AppSettings, reason: ReconfigureReason) {
        let scheduleKey: TimerScheduleKey = settings.scanInterval == .daily
            ? .daily(hour: settings.dailyScanHour, minute: settings.dailyScanMinute)
            : .fixed(minutes: settings.scanInterval.rawValue)

        // 仅在配置未实质变化且非启动/唤醒重检时复用现有循环；
        // 系统睡眠会挂起 Task.sleep，唤醒时必须强制重建循环以重新对齐真实时钟。
        if reason == .settingsChanged,
           let timerTask,
           !timerTask.isCancelled,
           currentScheduleKey == scheduleKey {
            return
        }
        stopTimer()
        currentScheduleKey = scheduleKey

        timerTask = Task { [weak self] in
            var isFirstIteration = true
            while !Task.isCancelled {
                guard let self else { return }
                let now = Date()
                let allowCatchUp = isFirstIteration ? (reason == .lifecycleOrWake) : true
                var delay: TimeInterval
                switch scheduleKey {
                case .fixed(let minutes):
                    delay = AutoScanLogic.secondsUntilDeadline(
                        now: now,
                        lastScanAt: self.lastScanAt,
                        interval: TimeInterval(minutes) * 60
                    )
                case .daily(let hour, let minute):
                    delay = AutoScanLogic.secondsUntilDailyDeadline(
                        now: now,
                        lastScanAt: self.lastScanAt,
                        hour: hour,
                        minute: minute,
                        allowCatchUp: allowCatchUp
                    )
                }

                // First-iteration overdue / never-scanned launch or wake catch-up:
                // logged as a startup scan, not an interval deadline hit.
                let isStartupCatchUp = isFirstIteration && allowCatchUp && delay <= 0
                if isStartupCatchUp {
                    // Never scanned / overdue: still give launch/wake a brief grace.
                    delay = self.startupGrace
                }
                let firstRun = isFirstIteration
                isFirstIteration = false
                // 目标时刻在未来时加 50ms 裕量避免提前唤醒；已到期且被节流/阻塞时保持 30s 重试底线避免空转。
                let sleepSeconds: TimeInterval = delay > 0
                    ? delay + 0.05
                    : (firstRun ? max(1, delay) : 30)
                let wait = UInt64(sleepSeconds * 1_000_000_000)
                try? await Task.sleep(nanoseconds: wait)
                if Task.isCancelled { return }
                self.requestScan(trigger: isStartupCatchUp ? .startup : .interval)
            }
        }
    }

    private var currentScheduleKey: TimerScheduleKey?

    private func startWatcher() {
        guard !watcher.isRunning else { return }
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        watcher.start(paths: [home], latency: fsDebounce) { [weak self] in
            // Stream callback runs on the watcher's queue — hop to MainActor.
            Task { @MainActor [weak self] in
                self?.requestScan(trigger: .fsEvents)
            }
        }
    }

    // MARK: Unified entry

    func requestScan(trigger: Trigger) {
        guard let model else { return }
        let settings = model.settings
        guard settings.autoScanEnabled, model.fdaService.isGranted else { return }

        // PRD §6.2 manual priority: never preempt a running manual scan/apply.
        if model.isManualScanBusy {
            pendingTriggerAfterManual = AutoScanLogic.mergeDeferredTrigger(
                existing: pendingTriggerAfterManual,
                incoming: trigger
            )
            return
        }

        // 「每天」定时的触发与 FSEvents 的 24 小时冷却在 AutoScanLogic.allowsTrigger 中区分处理。
        guard AutoScanLogic.allowsTrigger(
            trigger,
            now: Date(),
            lastScanAt: lastScanAt,
            scanInterval: settings.scanInterval,
            dailyHour: settings.dailyScanHour,
            dailyMinute: settings.dailyScanMinute,
            minRescanInterval: minRescanInterval
        ) else {
            return
        }

        performScan(trigger: trigger)
    }

    /// Called by AppModel whenever a manual scan/apply leaves its busy state.
    func noteManualScanFinished() {
        guard let trigger = pendingTriggerAfterManual else { return }
        pendingTriggerAfterManual = nil
        requestScan(trigger: trigger)
    }

    private func performScan(trigger: Trigger) {
        guard !isScanning, let model else { return }
        isScanning = true
        model.setAutoScanning(true)
        // Open the auto-scan log session; finished/cancelled is written by
        // AppModel.routeAutoScanResults (or the catch-up path).
        model.beginAutoScanLog(trigger: trigger)

        let startedAt = Date()
        lastScanAt = startedAt
        // Persist the anchor so a relaunch can catch up a missed interval.
        model.setLastAutoScanAt(startedAt)

        scanTask?.cancel()
        scanTask = Task { [weak self] in
            let hits = await model.runBackgroundScan()
            await MainActor.run {
                guard let self else { return }
                self.isScanning = false
                model.setAutoScanning(false)
                self.lastScanAt = model.settings.lastAutoScanAt ?? startedAt
                model.routeAutoScanResults(hits)
            }
        }
    }
}
