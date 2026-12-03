import AppKit
@preconcurrency import ApplicationServices
import MacToolsPluginKit
import SwiftUI
import UniformTypeIdentifiers

public final class DrawGesturesPluginFactory: NSObject, MacToolsPluginBundleFactory {
    public static func makeProvider(context: PluginRuntimeContext) throws -> any PluginProvider {
        DrawGesturesPluginProvider(context: context)
    }
}

@MainActor
private struct DrawGesturesPluginProvider: PluginProvider {
    let context: PluginRuntimeContext
    func makePlugins() -> [any MacToolsPlugin] { [DrawGesturesPlugin(context: context)] }
}

/// Gesturefy's mouse gestures for the whole Mac: draw a shape with three fingers on the trackpad,
/// lift, and its action runs. It needs macOS to leave three fingers alone (three-finger drag,
/// swipes and tap off) and pauses, saying so, when they are not.
@MainActor
final class DrawGesturesPlugin: MacToolsPlugin, TrackpadInputServiceConsuming, PluginSettingsPresenting,
    PluginInputGestureClaimProviding, PluginInputGestureConflictConsuming, TrackpadActionHostContextConsuming,
    PluginPortablePreferencesProviding, PluginPersistentPreferencesChangeSignaling {
    private enum ID {
        static let enabled = "enabled"
        static let trail = "trail"
        static let feedbackStyle = "feedbackStyle"
        static let preview = "preview"
        static let export = "export"
        static let importFile = "import"
        static let importGesturefy = "importGesturefy"
        static let accessibility = "accessibility"
    }

    let localization: PluginLocalization
    private let controller: DrawGesturesController

    var onStateChange: (() -> Void)? {
        get { controller.onStateChange }
        set { controller.onStateChange = newValue }
    }
    var requestPermissionGuidance: ((String) -> Void)?
    var shortcutBindingResolver: ((String) -> ShortcutBinding?)?
    var requestSettingsPresentation: (() -> Void)?

    init(context: PluginRuntimeContext) {
        localization = PluginLocalization(bundle: context.resourceBundle)
        controller = DrawGesturesController(storage: context.storage)
        let titles = DrawActionTitles(localization: localization, catalog: { [controller] in controller.macToolsCatalog })
        controller.actionTitle = { titles.title($0) }
        controller.actionSymbol = { titles.symbol($0) }
        controller.recordingTitle = localization.string("island.recording", defaultValue: "正在录制")
    }

    var onPersistentPreferencesChange: (() -> Void)? {
        get { controller.onPreferencesChange }
        set { controller.onPreferencesChange = newValue }
    }

    func makePortablePreferencesBackup() -> Data? { controller.backup.encoded() }

    func restorePortablePreferences(from data: Data) { controller.restore(data) }

    /// The MacTools action catalog and runner, shared with shortcuts and Action Grid.
    var trackpadActionHostContext: TrackpadActionHostContext? {
        get { controller.hostContext }
        set { controller.hostContext = newValue }
    }

    var metadata: PluginMetadata {
        PluginMetadata(id: "draw-gestures",
                       title: localization.string("metadata.title", defaultValue: "绘制手势"),
                       iconName: "scribble.variable", iconTint: .teal, order: 44,
                       defaultDescription: localization.string(
                           "metadata.description", defaultValue: "用三指在触控板上画出形状，松开后运行对应的操作。"))
    }

    private var status: String {
        if !controller.trusted { return localization.string("status.permission", defaultValue: "需要辅助功能授权") }
        if let conflict = controller.conflicts.first {
            return String(format: localization.string("status.conflict", defaultValue: "三指手势已由“%@”使用"),
                          conflict.ownerPluginTitle)
        }
        if controller.trackpadConflict {
            return localization.string("status.trackpad", defaultValue: "请在“触控板”和“辅助功能”设置中关闭三指拖移和三指手势")
        }
        return controller.enabled ? localization.string("status.on", defaultValue: "已开启")
            : localization.string("status.off", defaultValue: "已关闭")
    }

    var panelItems: [PluginPanelItem] {
        [.row(id: ID.enabled, initialPlacement: .featurePanel,
              descriptor: PluginPanelRowDescriptor(controlStyle: .switch, menuActionBehavior: .keepPresented),
              state: PluginPanelRowState(subtitle: status, isOn: controller.enabled,
                                         isEnabled: true, isAvailable: true,
                                         detail: nil, errorMessage: nil),
              action: { [weak self] action in
                  if case let .setSwitch(value) = action { self?.setEnabled(value) }
              })]
    }

    var settingsPage: PluginSettingsPage? {
        .form(description: metadata.defaultDescription, sections: [
            PluginSettingsSection(id: "general", title: localization.string("metadata.title", defaultValue: "绘制手势"),
                                  systemImage: "scribble.variable", rows: [
                PluginSettingsRow(id: ID.enabled,
                                  title: localization.string("settings.enabled", defaultValue: "启用绘制手势"),
                                  description: status, systemImage: "hand.draw",
                                  control: .toggle(isOn: controller.enabled)),
                PluginSettingsRow(id: ID.trail,
                                  title: localization.string("settings.trail", defaultValue: "显示绘制轨迹"),
                                  description: localization.string("settings.trail.description",
                                                                   defaultValue: "绘制时在指针后显示一条线。"),
                                  systemImage: "line.diagonal", control: .toggle(isOn: controller.trailEnabled)),
                PluginSettingsRow(id: ID.feedbackStyle,
                                  title: localization.string("settings.feedbackStyle", defaultValue: "灵动岛显示"),
                                  description: feedbackStyleDescription,
                                  systemImage: "capsule.portrait",
                                  control: .picker(selectionID: controller.feedbackStyle.rawValue, options: [
                                      PluginSettingsOption(id: DrawFeedbackStyle.stamp.rawValue,
                                                           title: localization.string("style.stamp", defaultValue: "方块")),
                                      PluginSettingsOption(id: DrawFeedbackStyle.plate.rawValue,
                                                           title: localization.string("style.plate", defaultValue: "横条")),
                                      PluginSettingsOption(id: DrawFeedbackStyle.compact.rawValue,
                                                           title: localization.string("style.compact", defaultValue: "紧凑")),
                                  ], style: .menu)),
                PluginSettingsRow(id: ID.preview,
                                  title: localization.string("settings.preview", defaultValue: "预览"),
                                  description: localization.string("settings.preview.description", defaultValue: "在灵动岛上播放一个示例手势。"),
                                  systemImage: "play.circle",
                                  control: .action(title: localization.string("settings.preview", defaultValue: "预览"), role: .normal)),
            ]),
            PluginSettingsSection(id: "gestures", title: localization.string("settings.gestures", defaultValue: "手势"),
                                  systemImage: "scribble",
                                  footer: localization.string("settings.gestures.footer",
                                      defaultValue: "每个手势在所有应用中执行同一操作，也可以为某个应用单独设置。无法识别的形状不会执行任何操作。")) { _ in
                DrawGestureListView(controller: self.controller, localization: self.localization)
            },
            PluginSettingsSection(id: "backup", title: localization.string("settings.backup", defaultValue: "备份"),
                                  systemImage: "externaldrive",
                                  footer: localization.string("settings.backup.footer",
                                      defaultValue: "手势也会随 MacTools 的设置备份一起保存。从 Gesturefy 导入时，浏览器命令会对应到相同的操作。"),
                                  rows: [
                PluginSettingsRow(id: ID.export, title: localization.string("backup.export", defaultValue: "导出手势"),
                                  description: nil, systemImage: "square.and.arrow.up",
                                  control: .action(title: localization.string("backup.export.button", defaultValue: "导出…"), role: .normal)),
                PluginSettingsRow(id: ID.importFile, title: localization.string("backup.import", defaultValue: "导入手势"),
                                  description: localization.string("backup.import.description", defaultValue: "替换现有的手势和设置。"),
                                  systemImage: "square.and.arrow.down",
                                  control: .action(title: localization.string("backup.import.button", defaultValue: "导入…"), role: .normal)),
                PluginSettingsRow(id: ID.importGesturefy, title: localization.string("backup.gesturefy", defaultValue: "从 Gesturefy 导入"),
                                  description: localization.string("backup.gesturefy.description", defaultValue: "添加 Gesturefy 备份文件中的手势。"),
                                  systemImage: "arrow.down.doc",
                                  control: .action(title: localization.string("backup.import.button", defaultValue: "导入…"), role: .normal)),
            ]),
            PluginSettingsSection(id: "disabled-apps",
                                  title: localization.string("settings.disabledApps", defaultValue: "在这些应用中停用"),
                                  systemImage: "nosign",
                                  footer: localization.string("settings.disabledApps.footer",
                                      defaultValue: "在这些应用中不识别三指绘制，三指滑动照常滚动，例如游戏或绘图应用。")) { _ in
                DrawDisabledAppsView(controller: self.controller, localization: self.localization)
            },
        ])
    }

    var permissionRequirements: [PluginPermissionRequirement] {
        [PluginPermissionRequirement(id: ID.accessibility, kind: .accessibility,
                                     title: localization.string("permission.title", defaultValue: "辅助功能授权"),
                                     description: localization.string("permission.description",
                                                                      defaultValue: "用于向前台应用发送快捷键并读取它的菜单。"))]
    }

    func permissionState(for permissionID: String) -> PluginPermissionState {
        PluginPermissionState(isGranted: controller.trusted, footnote: nil)
    }

    func handlePermissionAction(id: String) {
        guard id == ID.accessibility else { return }
        let options = [kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true] as CFDictionary
        _ = AXIsProcessTrustedWithOptions(options)
        controller.refreshTrust()
    }

    /// The host reports another plugin that uses three-finger clicks (a middle click, for example);
    /// drawing then pauses so only one feature ever owns the click.
    var activeInputGestureClaims: [PluginInputGestureClaim] {
        guard controller.enabled else { return [] }
        return [PluginInputGestureClaim(id: "trackpad.swipe.3",
                                        title: localization.string("claim.title", defaultValue: "三指绘制"))]
    }

    func inputGestureConflictsDidChange(_ conflicts: [PluginInputGestureConflict]) {
        controller.setConflicts(conflicts)
    }

    func setTrackpadInputService(_ service: any TrackpadInputService) {
        controller.setInputService(service)
    }

    func trackpadInputPauseDidChange(_ isPaused: Bool) {
        controller.setWeighing(isPaused)
    }

    func handleSettingsAction(_ action: PluginSettingsAction) {
        switch action {
        case let .setBoolean(id, value) where id == ID.enabled: setEnabled(value)
        case let .setBoolean(id, value) where id == ID.trail: controller.setTrailEnabled(value)
        case .invoke(controlID: ID.preview): controller.previewFeedback()
        case .invoke(controlID: ID.export): exportGestures()
        case .invoke(controlID: ID.importFile): importGestures()
        case .invoke(controlID: ID.importGesturefy): importGesturefy()
        case let .setSelection(id, option) where id == ID.feedbackStyle:
            DrawFeedbackStyle(rawValue: option).map(controller.setFeedbackStyle)
        default: break
        }
    }

    private var feedbackStyleDescription: String {
        switch controller.feedbackStyle {
        case .stamp: localization.string("style.stamp.description", defaultValue: "灵动岛下方的大方块，显示你画的形状，然后显示操作。")
        case .plate: localization.string("style.plate.description", defaultValue: "灵动岛下方的宽横条，显示形状、操作名称和符号。")
        case .compact: localization.string("style.compact.description", defaultValue: "灵动岛两侧的小翼，显示形状和操作。")
        }
    }

    private func exportGestures() {
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.json]
        panel.nameFieldStringValue = "Draw Gestures.json"
        guard panel.runModal() == .OK, let url = panel.url, let data = controller.backup.encoded() else { return }
        do { try data.write(to: url, options: .atomic) } catch { alert(localization.string("backup.failed", defaultValue: "无法保存文件。")) }
    }

    private func importGestures() {
        guard let data = chooseFile() else { return }
        if !controller.restore(data) { alert(localization.string("backup.invalid", defaultValue: "这不是绘制手势的备份文件。")) }
    }

    private func importGesturefy() {
        guard let data = chooseFile() else { return }
        guard let result = controller.importGesturefy(data) else {
            alert(localization.string("backup.gesturefy.invalid", defaultValue: "这不是 Gesturefy 的备份文件。"))
            return
        }
        var message = String(format: localization.string("backup.gesturefy.done", defaultValue: "已导入 %d 个手势。"), result.gestures.count)
        if !result.skipped.isEmpty {
            message += "\n" + String(format: localization.string("backup.gesturefy.skipped", defaultValue: "没有对应操作，已跳过：%@"),
                                      Array(Set(result.skipped)).sorted().joined(separator: ", "))
        }
        alert(message)
    }

    private func chooseFile() -> Data? {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.json]
        panel.allowsMultipleSelection = false
        guard panel.runModal() == .OK, let url = panel.url else { return nil }
        return try? Data(contentsOf: url)
    }

    private func alert(_ message: String) {
        let alert = NSAlert()
        alert.messageText = message
        alert.runModal()
    }

    private func setEnabled(_ value: Bool) {
        controller.setEnabled(value)
        if value, !controller.trusted { requestPermissionGuidance?(ID.accessibility) }
    }

    func activate(context: PluginRuntimeContext) { controller.activate() }
    func deactivate(reason: PluginDeactivationReason) { controller.deactivate() }
    func refresh() { controller.refreshTrust() }
}
