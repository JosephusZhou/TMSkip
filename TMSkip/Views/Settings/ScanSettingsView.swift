import AppKit
import SwiftUI

struct ScanSettingsView: View {
    @EnvironmentObject private var app: AppModel
    @State private var newSkip = ""
    /// PRD §6.4.2: choosing autoApply requires an explicit risk confirmation.
    @State private var showAutoApplyConfirm = false
    @State private var newCustomDir = ""
    @State private var newCustomSentinel = ""
    @State private var newCustomName = ""

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                HStack {
                    VStack(alignment: .leading, spacing: 4) {
                        Text("扫描配置")
                            .font(.largeTitle.weight(.bold))
                        Text("自动扫描、应用策略、规则包与跳过目录 · 更改即时保存")
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                }

                card("外观") {
                    pickerRow("UI 模式") {
                        DownwardPicker(selection: uiModeBinding, titleFor: { $0.title })
                            .frame(width: 140)
                    }
                    Text("「跟随系统」时随 macOS 外观自动切换（浅色 / 深色）。")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }

                card("自动扫描") {
                    toggleRow("启用自动扫描", subtitle: "后台按策略发现可排除目录", isOn: autoScanBinding)
                    pickerRow("触发间隔") {
                        DownwardPicker(selection: intervalBinding, titleFor: { $0.title })
                            .frame(width: 140)
                    }
                    if app.settings.scanInterval == .daily {
                        let isFSEventsOnly = app.settings.triggerMode == .fsEventsOnly
                        VStack(alignment: .leading, spacing: 2) {
                            pickerRow("每天扫描时间") {
                                DailyTimePicker(
                                    hour: app.settings.dailyScanHour,
                                    minute: app.settings.dailyScanMinute,
                                    isEnabled: !isFSEventsOnly
                                ) { hour, minute in
                                    app.settingsStore.update {
                                        $0.dailyScanHour = hour
                                        $0.dailyScanMinute = minute
                                    }
                                }
                                .frame(width: 92, height: 26)
                                .background(
                                    RoundedRectangle(cornerRadius: 8)
                                        .fill(Color.primary.opacity(isFSEventsOnly ? 0.025 : 0.04))
                                )
                                .overlay(
                                    RoundedRectangle(cornerRadius: 8)
                                        .stroke(Color.primary.opacity(isFSEventsOnly ? 0.08 : 0.14))
                                )
                                .opacity(isFSEventsOnly ? 0.45 : 1.0)
                                .allowsHitTesting(!isFSEventsOnly)
                                .disabled(isFSEventsOnly)
                                .help(isFSEventsOnly ? "当前触发模式为「仅 FSEvents」，定时不生效" : "24 小时制（HH:mm），支持直接输入或上下箭头调整")
                            }
                            if isFSEventsOnly {
                                Text("当前触发模式为「仅 FSEvents」，定时扫描不会运行；切换为包含定时的模式后生效。")
                                    .font(.footnote)
                                    .foregroundStyle(.secondary)
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                        }
                    }
                    pickerRow("触发模式") {
                        DownwardPicker(selection: triggerBinding, titleFor: { $0.title })
                            .frame(width: 200)
                    }
                    toggleRow("登录时启动", subtitle: loginSubtitle, isOn: loginBinding)
                    if let error = app.loginItemError {
                        Label(error, systemImage: "exclamationmark.triangle.fill")
                            .font(.footnote)
                            .foregroundStyle(.orange)
                            .padding(.leading, 4)
                    }

                    Divider().padding(.top, 2)

                    Text("结果处理")
                        .font(.headline.weight(.semibold))
                    ForEach(ApplyPolicy.allCases) { policy in
                        policyRow(policy)
                    }
                    toggleRow("允许系统通知", subtitle: "关闭后仍保留菜单栏点标", isOn: notifyBinding)
                }
                .alert("启用自动应用？", isPresented: $showAutoApplyConfirm) {
                    Button("保持通知确认", role: .cancel) {}
                    Button("仍要自动应用", role: .destructive) {
                        app.settingsStore.update { $0.applyPolicy = .autoApply }
                    }
                } message: {
                    Text("自动应用会在扫描后立即排除匹配目录。若你不确定，请保持「通知并手动确认」。")
                }

                card("扫描范围") {
                    HStack {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("扫描根目录").font(.headline.weight(.medium))
                        }
                        Spacer()
                        Text(app.homeDisplayPath)
                            .font(.system(.callout, design: .monospaced))
                            .padding(6)
                            .background(Color.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 8))
                    }

                    Text("跳过的目录")
                        .font(.headline.weight(.medium))
                        .padding(.top, 6)

                    FlowSkipList(paths: app.settings.skipPaths) { path in
                        app.removeSkipPath(path)
                    }

                    HStack {
                        TextField("添加跳过路径，如 ~/Movies", text: $newSkip)
                            .textFieldStyle(.roundedBorder)
                        Button {
                            chooseSkipDirectory()
                        } label: {
                            Image(systemName: "folder.badge.plus")
                        }
                        .buttonStyle(.secondary)
                        .help("浏览并选择要跳过的目录…")
                        Button("添加") {
                            app.addSkipPath(newSkip)
                            newSkip = ""
                        }
                        .buttonStyle(.secondary)
                    }
                }

                card("规则（Asimov）") {
                    VStack(alignment: .leading, spacing: 8) {
                        Text("规则默认使用应用内置的 Asimov 兼容规则包（离线可用）。「检查更新」会尝试从 Asimov 开源仓库同步最新规则；失败时继续使用当前规则，不阻断扫描。")
                            .font(.callout)
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)

                        // Three-state status
                        HStack(spacing: 8) {
                            originBadge(app.activeRulePackage.origin)
                            VStack(alignment: .leading, spacing: 2) {
                                Text("当前生效：\(app.activeRulePackage.summaryLine)")
                                    .font(.callout)
                                Text(app.activeRulePackage.source)
                                    .font(.footnote)
                                    .foregroundStyle(.secondary)
                            }
                        }
                        .padding(10)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(Color.primary.opacity(0.04), in: RoundedRectangle(cornerRadius: 8))

                        if let msg = app.settings.lastRuleCheckMessage {
                            Text(msg)
                                .font(.footnote)
                                .foregroundStyle(app.settings.lastRuleCheckSucceeded == true ? Color.green : Color.orange)
                        }

                        HStack(spacing: 8) {
                            Button {
                                app.checkRuleUpdates()
                            } label: {
                                if app.isCheckingRules {
                                    HStack(spacing: 6) {
                                        ProgressView().controlSize(.small)
                                        Text("正在检查…")
                                    }
                                } else {
                                    Text("检查更新")
                                }
                            }
                            .disabled(app.isCheckingRules)
                            .buttonStyle(.prominent)

                            Button("恢复内置兜底") {
                                app.restoreBundledRules()
                            }
                            .buttonStyle(.secondary)
                            .disabled(app.activeRulePackage.origin == .bundled && app.settings.remoteRuleCache == nil)

                            if let cache = app.settings.remoteRuleCache,
                               cache.origin == .remoteCache,
                               app.activeRulePackage.origin == .bundled {
                                Button("使用远程缓存") {
                                    app.activateRemoteRuleCache()
                                }
                                .buttonStyle(.secondary)
                            }
                        }

                        toggleRow("每日自动检查规则更新", subtitle: "启动后及每 24 小时后台同步，失败静默回退", isOn: autoRuleSyncBinding)
                    }

                    ScrollView {
                        LazyVStack(spacing: 6) {
                            ForEach(app.activeRulePackage.rules) { rule in
                                HStack {
                                    VStack(alignment: .leading, spacing: 1) {
                                        Text(rule.name).font(.system(size: 14))
                                        Text("\(rule.group) · excludes: \(rule.excludes.joined(separator: ", ")) · if: \(rule.ifExists.joined(separator: ", "))")
                                            .font(.footnote)
                                            .foregroundStyle(.secondary)
                                    }
                                    Spacer()
                                    Checkbox(isOn: rule.isEnabled) { enabled in
                                        app.setRuleEnabled(id: rule.id, enabled: enabled)
                                    }
                                }
                                .padding(8)
                                .background(Color.primary.opacity(0.03), in: RoundedRectangle(cornerRadius: 8))
                            }
                        }
                        .padding(.vertical, 1)
                    }
                    .frame(maxHeight: 220)
                    .scrollIndicators(.visible)

                    toggleRow("不自动恢复备份（no re-include）", subtitle: "规则不再匹配时，不自动取消排除", isOn: noReincludeBinding)
                }

                card("我的规则") {
                    VStack(alignment: .leading, spacing: 8) {
                        Text("自定义规则叠加在 Asimov 规则之上，仅保存在本机，不会随规则更新被覆盖。哨兵留空时，该目录名在主目录下任何位置出现都会被列为待排除。")
                            .font(.callout)
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)

                        if app.settings.customRules.isEmpty {
                            Text("尚未创建自定义规则。")
                                .font(.callout)
                                .foregroundStyle(.secondary)
                                .padding(.vertical, 4)
                        } else {
                            ScrollView {
                                LazyVStack(spacing: 6) {
                                    ForEach(app.settings.customRules) { rule in
                                        HStack {
                                            VStack(alignment: .leading, spacing: 1) {
                                                Text(rule.name).font(.system(size: 14))
                                                Text("excludes: \(rule.excludes.joined(separator: ", ")) · if: \(rule.ifExists.isEmpty ? "任意位置" : rule.ifExists.joined(separator: ", "))")
                                                    .font(.footnote)
                                                    .foregroundStyle(.secondary)
                                            }
                                            Spacer()
                                            Checkbox(isOn: rule.isEnabled) { enabled in
                                                app.setCustomRuleEnabled(id: rule.id, enabled: enabled)
                                            }
                                            Button {
                                                app.removeCustomRule(id: rule.id)
                                            } label: {
                                                Image(systemName: "trash")
                                                    .font(.caption)
                                                    .foregroundStyle(.secondary)
                                            }
                                            .buttonStyle(.plain)
                                            .help("删除此规则（已排除的历史记录保留）")
                                        }
                                        .padding(8)
                                        .background(Color.primary.opacity(0.03), in: RoundedRectangle(cornerRadius: 8))
                                    }
                                }
                            }
                            .frame(maxHeight: 220)
                            .scrollIndicators(.visible)
                        }

                        Divider().padding(.vertical, 2)

                        VStack(alignment: .leading, spacing: 6) {
                            TextField("要排除的目录名（必填），如 build-cache", text: $newCustomDir)
                                .textFieldStyle(.roundedBorder)
                            TextField("触发哨兵（可空，多个用逗号分隔），如 package.json 或 *.lock", text: $newCustomSentinel)
                                .textFieldStyle(.roundedBorder)
                            TextField("名称（可空，自动生成）", text: $newCustomName)
                                .textFieldStyle(.roundedBorder)
                            HStack {
                                Spacer()
                                Button("添加规则") {
                                    if app.addCustomRule(
                                        name: newCustomName,
                                        excludeDir: newCustomDir,
                                        sentinelText: newCustomSentinel
                                    ) {
                                        newCustomDir = ""
                                        newCustomSentinel = ""
                                        newCustomName = ""
                                    }
                                }
                                .buttonStyle(.prominent)
                            }
                        }
                    }
                }
            }
            .padding(20)
        }
    }


    /// System folder picker; selected paths go through AppModel like typed input.
    private func chooseSkipDirectory() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = true
        panel.canCreateDirectories = false
        panel.directoryURL = FileManager.default.homeDirectoryForCurrentUser
        panel.message = "选择要在扫描时跳过的目录"
        panel.prompt = "添加"

        let addSelection = {
            for url in panel.urls {
                app.addSkipPath(url.path)
            }
        }

        if let window = NSApp.keyWindow {
            panel.beginSheetModal(for: window) { _ in addSelection() }
        } else if panel.runModal() == .OK {
            addSelection()
        }
    }

    private func originBadge(_ origin: RulePackageOrigin) -> some View {
        Text(origin.title)
            .font(.footnote.weight(.bold))
            .padding(.horizontal, 8)
            .padding(.vertical, 3)
            .background(origin == .bundled ? Color.blue.opacity(0.15) : Color.green.opacity(0.15), in: Capsule())
            .foregroundStyle(origin == .bundled ? Color.blue : Color.green)
    }

    private var autoScanBinding: Binding<Bool> {
        Binding(
            get: { app.settings.autoScanEnabled },
            set: { v in app.settingsStore.update { $0.autoScanEnabled = v } }
        )
    }
    private var intervalBinding: Binding<ScanInterval> {
        Binding(
            get: { app.settings.scanInterval },
            set: { v in app.settingsStore.update { $0.scanInterval = v } }
        )
    }
    private var triggerBinding: Binding<ScanTriggerMode> {
        Binding(
            get: { app.settings.triggerMode },
            set: { v in app.settingsStore.update { $0.triggerMode = v } }
        )
    }
    private var loginBinding: Binding<Bool> {
        Binding(
            get: { app.settings.launchAtLogin },
            set: { v in app.settingsStore.update { $0.launchAtLogin = v } }
        )
    }
    private var loginSubtitle: String {
        app.loginItemService.isRegistered
            ? "保证自动扫描在后台存活 · 系统已注册"
            : "保证自动扫描在后台存活"
    }
    private var autoRuleSyncBinding: Binding<Bool> {
        Binding(
            get: { app.settings.autoRuleSync },
            set: { v in app.settingsStore.update { $0.autoRuleSync = v } }
        )
    }
    private var notifyBinding: Binding<Bool> {
        Binding(
            get: { app.settings.notificationsEnabled },
            set: { v in app.settingsStore.update { $0.notificationsEnabled = v } }
        )
    }
    private var noReincludeBinding: Binding<Bool> {
        Binding(
            get: { app.settings.noReinclude },
            set: { v in app.settingsStore.update { $0.noReinclude = v } }
        )
    }
    private var uiModeBinding: Binding<UIMode> {
        Binding(
            get: { app.settings.uiMode },
            set: { v in app.settingsStore.update { $0.uiMode = v } }
        )
    }

    private func card(_ title: String, @ViewBuilder content: () -> some View) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(title).font(.title3)
            content()
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 12).fill(.background))
        .overlay(RoundedRectangle(cornerRadius: 12).stroke(Color.primary.opacity(0.06)))
    }

    private func toggleRow(_ title: String, subtitle: String, isOn: Binding<Bool>) -> some View {
        Button {
            isOn.wrappedValue.toggle()
        } label: {
            HStack(alignment: .top, spacing: 8) {
                Checkbox(state: isOn.wrappedValue ? .on : .off, action: nil)
                VStack(alignment: .leading, spacing: 2) {
                    Text(title).font(.headline.weight(.medium))
                    Text(subtitle).font(.callout).foregroundStyle(.secondary)
                }
                Spacer()
            }
        }
        .buttonStyle(.plain)
        .padding(.vertical, 4)
    }

    private func pickerRow(_ title: String, @ViewBuilder picker: () -> some View) -> some View {
        HStack {
            Text(title).font(.headline.weight(.medium))
            Spacer()
            picker()
        }
        .padding(.vertical, 4)
    }

    private func policyRow(_ policy: ApplyPolicy) -> some View {
        let selected = app.settings.applyPolicy == policy
        return Button {
            // PRD §6.4.2: autoApply needs an explicit risk confirmation.
            if policy == .autoApply, app.settings.applyPolicy != .autoApply {
                showAutoApplyConfirm = true
            } else {
                app.settingsStore.update { $0.applyPolicy = policy }
            }
        } label: {
            HStack(alignment: .top, spacing: 10) {
                Image(systemName: selected ? "largecircle.fill.circle" : "circle")
                    .foregroundStyle(selected ? Color.accentColor : Color.secondary)
                VStack(alignment: .leading, spacing: 2) {
                    Text(policy.title).font(.headline.weight(.medium)).foregroundStyle(.primary)
                    Text(policy.subtitle).font(.callout).foregroundStyle(.secondary)
                }
                Spacer()
            }
            .padding(10)
            .background(
                RoundedRectangle(cornerRadius: 10)
                    .fill(selected ? Color.accentColor.opacity(0.08) : Color.clear)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 10)
                    .stroke(selected ? Color.accentColor.opacity(0.35) : Color.primary.opacity(0.08))
            )
        }
        .buttonStyle(.plain)
    }
}

private struct FlowSkipList: View {
    let paths: [String]
    let onRemove: (String) -> Void

    var body: some View {
        FlexibleTags(paths: paths, onRemove: onRemove)
    }
}

private struct FlexibleTags: View {
    let paths: [String]
    let onRemove: (String) -> Void

    var body: some View {
        // Simple wrapping via LazyVGrid
        LazyVGrid(columns: [GridItem(.adaptive(minimum: 120), spacing: 6)], alignment: .leading, spacing: 6) {
            ForEach(paths, id: \.self) { path in
                HStack(spacing: 4) {
                    Text(path)
                        .font(.system(.footnote, design: .monospaced))
                        .lineLimit(1)
                    Button {
                        onRemove(path)
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    .buttonStyle(.plain)
                }
                .padding(.horizontal, 8)
                .padding(.vertical, 4)
                .background(Color.primary.opacity(0.05), in: Capsule())
            }
        }
    }
}

// MARK: - 向下弹出的 Picker（AppKit 桥接）

/// 子类化 NSPopUpButton，重写 mouseDown 手动弹出菜单，
/// 用屏幕坐标把定位点设在按钮底部下方，强制菜单向下展开，并对齐宽度。
private final class DownwardPopUpButton: NSPopUpButton {
    override func mouseDown(with event: NSEvent) {
        guard let menu = self.menu else {
            super.mouseDown(with: event)
            return
        }
        isHighlighted = true

        // 菜单最小宽度与按钮对齐
        menu.minimumWidth = bounds.width

        // 按钮底部下方 2pt → 屏幕坐标
        let localPoint = NSPoint(x: 0, y: -2)
        let windowPoint = convert(localPoint, to: nil)
        let screenPoint = window?.convertPoint(toScreen: windowPoint) ?? windowPoint
        menu.popUp(positioning: nil, at: screenPoint, in: nil)

        isHighlighted = false
    }
}

/// 用 DownwardPopUpButton 包装，强制菜单向下弹出。
private struct DownwardPicker<Selection: Hashable & CaseIterable>: NSViewRepresentable
where Selection.AllCases: RandomAccessCollection {
    @Binding var selection: Selection
    let titleFor: (Selection) -> String

    func makeNSView(context: Context) -> DownwardPopUpButton {
        let button = DownwardPopUpButton(frame: .zero, pullsDown: false)
        button.target = context.coordinator
        button.action = #selector(Coordinator.itemSelected(_:))
        return button
    }

    func updateNSView(_ nsView: DownwardPopUpButton, context: Context) {
        let items = Array(Selection.allCases)
        nsView.removeAllItems()
        for item in items {
            nsView.addItem(withTitle: titleFor(item))
        }
        if let index = items.firstIndex(where: { $0 == selection }) {
            nsView.selectItem(at: index)
        }
    }

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    final class Coordinator: NSObject {
        var parent: DownwardPicker
        init(_ parent: DownwardPicker) { self.parent = parent }

        @objc func itemSelected(_ sender: NSPopUpButton) {
            let items = Array(Selection.allCases)
            let index = sender.indexOfSelectedItem
            guard index >= 0, index < items.count else { return }
            parent.selection = items[index]
        }
    }
}

// MARK: - 24 小时制每日时间输入框（AppKit NSDatePicker + NSStepper 桥接）

/// 拦截 Return / Enter / Esc 以结束编辑并清除选区高亮，其余按键交由系统处理。
private final class DailyTimeDatePicker: NSDatePicker {
    override func keyDown(with event: NSEvent) {
        if event.keyCode == 36 || event.keyCode == 76 || event.keyCode == 53 {
            window?.makeFirstResponder(nil)
            return
        }
        super.keyDown(with: event)
    }
}

/// 禁用态下拦截命中测试，并在点击控件外部或窗口失焦时主动交还 firstResponder，
/// 确保数字片段的蓝色选中高亮在失焦后立即消失。
private final class DailyTimeContainerView: NSView {
    var isInteractionEnabled = true
    let datePicker = DailyTimeDatePicker()
    let stepper = NSStepper()

    nonisolated(unsafe) private var mouseDownMonitor: Any?
    nonisolated(unsafe) private var resignKeyObserver: NSObjectProtocol?

    deinit {
        if let mouseDownMonitor {
            NSEvent.removeMonitor(mouseDownMonitor)
        }
        if let resignKeyObserver {
            NotificationCenter.default.removeObserver(resignKeyObserver)
        }
    }

    override func hitTest(_ point: NSPoint) -> NSView? {
        isInteractionEnabled ? super.hitTest(point) : nil
    }

    override func viewWillMove(toWindow newWindow: NSWindow?) {
        super.viewWillMove(toWindow: newWindow)
        if newWindow == nil {
            resignFocusIfOwned()
            removeFocusObservers()
        }
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        installFocusObservers()
    }

    func resignFocusIfOwned() {
        guard let window, isFocusOwned(by: window) else { return }
        window.makeFirstResponder(nil)
    }

    private func isFocusOwned(by window: NSWindow) -> Bool {
        guard let responder = window.firstResponder as? NSView else { return false }
        return responder === self || responder.isDescendant(of: self)
    }

    private func installFocusObservers() {
        removeFocusObservers()
        guard let window else { return }

        mouseDownMonitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] event in
            guard let self,
                  let window = self.window,
                  self.isFocusOwned(by: window) else {
                return event
            }
            if event.window !== window {
                window.makeFirstResponder(nil)
                return event
            }
            let localPoint = self.convert(event.locationInWindow, from: nil)
            if !self.bounds.contains(localPoint) {
                window.makeFirstResponder(nil)
            }
            return event
        }

        resignKeyObserver = NotificationCenter.default.addObserver(
            forName: NSWindow.didResignKeyNotification,
            object: window,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.resignFocusIfOwned()
            }
        }
    }

    private func removeFocusObservers() {
        if let mouseDownMonitor {
            NSEvent.removeMonitor(mouseDownMonitor)
            self.mouseDownMonitor = nil
        }
        if let resignKeyObserver {
            NotificationCenter.default.removeObserver(resignKeyObserver)
            self.resignKeyObserver = nil
        }
    }
}

/// 包装无边框 `NSDatePicker(.textField)` 与 `NSStepper` 组成宽松圆角时间控件，
/// 锁定 24 小时制 `HH:mm`，保留原生分段键盘输入、左右切换片段及上下箭头步进调整。
private struct DailyTimePicker: NSViewRepresentable {
    let hour: Int
    let minute: Int
    let isEnabled: Bool
    let onChange: (Int, Int) -> Void

    private static let hour24Locale = Locale(identifier: "en_GB@hours=h23")

    func makeNSView(context: Context) -> DailyTimeContainerView {
        let container = DailyTimeContainerView()

        let picker = container.datePicker
        picker.translatesAutoresizingMaskIntoConstraints = false
        picker.datePickerStyle = .textField
        picker.datePickerMode = .single
        picker.datePickerElements = .hourMinute
        picker.isBezeled = false
        picker.drawsBackground = false
        picker.font = .monospacedDigitSystemFont(ofSize: 13, weight: .regular)
        picker.alignment = .center
        picker.locale = Self.hour24Locale
        var calendar = Calendar.current
        calendar.locale = Self.hour24Locale
        picker.calendar = calendar
        picker.dateValue = dateFor(hour: hour, minute: minute)
        picker.target = context.coordinator
        picker.action = #selector(Coordinator.dateChanged(_:))

        let stepper = container.stepper
        stepper.translatesAutoresizingMaskIntoConstraints = false
        stepper.controlSize = .small
        stepper.minValue = -10
        stepper.maxValue = 10
        stepper.increment = 1
        stepper.valueWraps = false
        stepper.doubleValue = 0
        stepper.refusesFirstResponder = true
        stepper.focusRingType = .none
        stepper.setContentHuggingPriority(.required, for: .horizontal)
        stepper.target = context.coordinator
        stepper.action = #selector(Coordinator.stepped(_:))

        container.addSubview(picker)
        container.addSubview(stepper)

        NSLayoutConstraint.activate([
            picker.leadingAnchor.constraint(equalTo: container.leadingAnchor, constant: 8),
            // NSDatePicker(.textField) 单元格内基线略偏上，下移 1pt 使数字与右侧步进器视觉居中。
            picker.centerYAnchor.constraint(equalTo: container.centerYAnchor, constant: 1),
            picker.trailingAnchor.constraint(equalTo: stepper.leadingAnchor, constant: -2),

            stepper.trailingAnchor.constraint(equalTo: container.trailingAnchor, constant: -4),
            stepper.centerYAnchor.constraint(equalTo: container.centerYAnchor)
        ])

        applyEnabledState(to: container)
        return container
    }

    func updateNSView(_ nsView: DailyTimeContainerView, context: Context) {
        context.coordinator.parent = self
        applyEnabledState(to: nsView)

        let current = Calendar.current.dateComponents([.hour, .minute], from: nsView.datePicker.dateValue)
        if current.hour != hour || current.minute != minute {
            nsView.datePicker.dateValue = dateFor(hour: hour, minute: minute)
        }
    }

    static func dismantleNSView(_ nsView: DailyTimeContainerView, coordinator: Coordinator) {
        nsView.resignFocusIfOwned()
    }

    func makeCoordinator() -> Coordinator {
        Coordinator(self)
    }

    private func applyEnabledState(to container: DailyTimeContainerView) {
        container.isInteractionEnabled = isEnabled
        container.datePicker.isEnabled = isEnabled
        container.datePicker.cell?.isEnabled = isEnabled
        container.datePicker.textColor = isEnabled ? .labelColor : .disabledControlTextColor
        container.stepper.isEnabled = isEnabled
        container.stepper.cell?.isEnabled = isEnabled
        if !isEnabled {
            Task { @MainActor in
                guard !container.isInteractionEnabled else { return }
                container.resignFocusIfOwned()
            }
        }
        container.needsDisplay = true
    }

    private func dateFor(hour: Int, minute: Int) -> Date {
        AutoScanLogic.dailyTargetDate(
            onSameDayAs: Date(),
            hour: hour,
            minute: minute,
            calendar: .current
        )
    }

    final class Coordinator: NSObject {
        var parent: DailyTimePicker

        init(_ parent: DailyTimePicker) {
            self.parent = parent
        }

        @objc func dateChanged(_ sender: NSDatePicker) {
            guard parent.isEnabled else { return }
            let comps = Calendar.current.dateComponents([.hour, .minute], from: sender.dateValue)
            let newHour = AppSettings.sanitizedDailyHour(comps.hour ?? AppSettings.defaultDailyScanHour)
            let newMinute = AppSettings.sanitizedDailyMinute(comps.minute ?? AppSettings.defaultDailyScanMinute)
            guard newHour != parent.hour || newMinute != parent.minute else { return }
            parent.onChange(newHour, newMinute)
        }

        @objc func stepped(_ sender: NSStepper) {
            let delta = sender.doubleValue
            sender.doubleValue = 0
            guard parent.isEnabled, delta != 0,
                  let container = sender.superview as? DailyTimeContainerView else { return }
            let picker = container.datePicker
            if picker.window?.firstResponder !== picker {
                picker.window?.makeFirstResponder(picker)
            }
            let keyCode: UInt16 = delta > 0 ? 126 : 125
            let chars = delta > 0 ? "\u{F700}" : "\u{F701}"
            if let event = NSEvent.keyEvent(
                with: .keyDown,
                location: .zero,
                modifierFlags: [.numericPad, .function],
                timestamp: NSDate.timeIntervalSinceReferenceDate,
                windowNumber: picker.window?.windowNumber ?? 0,
                context: nil,
                characters: chars,
                charactersIgnoringModifiers: chars,
                isARepeat: false,
                keyCode: keyCode
            ) {
                picker.keyDown(with: event)
            }
        }
    }
}
