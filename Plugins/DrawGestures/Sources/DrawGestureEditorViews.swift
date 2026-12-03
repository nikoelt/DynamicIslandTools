import AppKit
import MacToolsPluginKit
import SwiftUI
import UniformTypeIdentifiers

/// Names actions, in the plugin's language.
@MainActor
struct DrawActionTitles {
    let localization: PluginLocalization
    let catalog: () -> [ActionSurfaceCatalogItem]

    func title(_ action: DrawAction) -> String {
        switch action {
        case let .builtIn(builtIn): title(builtIn)
        case let .keyboardShortcut(binding): ShortcutFormatter.displayString(for: binding)
        case let .keyTap(keyTap): KeyboardKeyTapFormatter.displayString(for: keyTap)
        case let .appleShortcut(name): name
        case let .macTools(reference):
            catalog().first { $0.reference.key == reference.key }?.title ?? reference.key.actionID
        case .nothing: localization.string("action.nothing", defaultValue: "不执行任何操作")
        }
    }

    /// The symbol the island shows for an action.
    func symbol(_ action: DrawAction) -> String {
        switch action {
        case let .builtIn(builtIn): builtIn.systemImage
        case .keyboardShortcut: "command"
        case .keyTap: "keyboard"
        case .appleShortcut: "square.2.layers.3d"
        case let .macTools(reference): catalog().first { $0.reference.key == reference.key }?.systemImage ?? "wrench.and.screwdriver"
        case .nothing: "nosign"
        }
    }

    func title(_ action: DrawBuiltInAction) -> String {
        switch action {
        case .newTabOrWindow: localization.string("action.newTabOrWindow", defaultValue: "新建标签页或窗口")
        case .close: localization.string("action.close", defaultValue: "关闭标签页或窗口")
        case .quit: localization.string("action.quit", defaultValue: "退出应用")
        case .reopenClosedTab: localization.string("action.reopenClosedTab", defaultValue: "重新打开关闭的标签页")
        case .previousTab: localization.string("action.previousTab", defaultValue: "上一个标签页")
        case .nextTab: localization.string("action.nextTab", defaultValue: "下一个标签页")
        case .back: localization.string("action.back", defaultValue: "后退")
        case .forward: localization.string("action.forward", defaultValue: "前进")
        case .reload: localization.string("action.reload", defaultValue: "重新载入")
        case .minimize: localization.string("action.minimize", defaultValue: "最小化窗口")
        case .fullScreen: localization.string("action.fullScreen", defaultValue: "进入或退出全屏")
        case .missionControl: localization.string("action.missionControl", defaultValue: "调度中心")
        case .hide: localization.string("action.hide", defaultValue: "隐藏应用")
        case .showLastHidden: localization.string("action.showLastHidden", defaultValue: "显示上次隐藏的应用")
        }
    }

    func title(_ group: DrawBuiltInAction.Group) -> String {
        switch group {
        case .tabsAndWindows: localization.string("group.tabsAndWindows", defaultValue: "标签页与窗口")
        case .navigation: localization.string("group.navigation", defaultValue: "导航")
        case .system: localization.string("group.system", defaultValue: "系统")
        }
    }
}

/// A pop-up of every action: the adaptive built-ins first, then custom kinds.
struct DrawActionMenu: View {
    let selection: DrawAction?
    let titles: DrawActionTitles
    let catalog: [ActionSurfaceCatalogItem]
    var allowsNothing = false
    let onSelect: (DrawAction) -> Void
    @State private var recordingShortcut = false
    @State private var shortcuts: [String] = []

    private var localization: PluginLocalization { titles.localization }

    var body: some View {
        Menu {
            ForEach(DrawBuiltInAction.Group.allCases, id: \.self) { group in
                Section(titles.title(group)) {
                    ForEach(DrawBuiltInAction.allCases.filter { $0.group == group }, id: \.self) { action in
                        Button { onSelect(.builtIn(action)) } label: {
                            Label(titles.title(action), systemImage: action.systemImage)
                        }
                    }
                }
            }
            Section {
                Button(localization.string("action.keyboardShortcut", defaultValue: "键盘快捷键…")) { recordingShortcut = true }
                Menu(localization.string("action.appleShortcut", defaultValue: "快捷指令")) {
                    if shortcuts.isEmpty {
                        Text(localization.string("action.noShortcuts", defaultValue: "没有快捷指令"))
                    }
                    ForEach(shortcuts, id: \.self) { name in
                        Button(name) { onSelect(.appleShortcut(name)) }
                    }
                }
                if !catalog.isEmpty {
                    Menu(localization.string("action.macTools", defaultValue: "MacTools 操作")) {
                        ForEach(Dictionary(grouping: catalog, by: \.ownerTitle).sorted { $0.key < $1.key }, id: \.key) { owner, items in
                            Menu(owner) {
                                ForEach(items) { item in
                                    Button { onSelect(.macTools(item.reference)) } label: {
                                        Label(item.title, systemImage: item.systemImage)
                                    }
                                }
                            }
                        }
                    }
                }
            }
            if allowsNothing {
                Section { Button(titles.title(.nothing)) { onSelect(.nothing) } }
            }
        } label: {
            Text(selection.map(titles.title) ?? localization.string("action.choose", defaultValue: "选择操作…"))
                .lineLimit(1)
        }
        .menuStyle(.button)
        .fixedSize()
        .background(PluginShortcutRecordingAnchor(isPresented: $recordingShortcut, onRecord: { binding in
            onSelect(.keyboardShortcut(binding))
            return .accepted
        }))
        .task { shortcuts = await DrawActionRunner.shortcutNames() }
    }
}

/// The gesture list, grouped as App Shortcuts is: All Apps first, then each app with its own.
struct DrawGestureListView: View {
    @ObservedObject var controller: DrawGesturesController
    let localization: PluginLocalization
    @State private var editing: DrawGesture.ID?
    @State private var creating = false
    @State private var hovered: DrawGesture.ID?

    private var titles: DrawActionTitles {
        DrawActionTitles(localization: localization, catalog: { [controller] in controller.macToolsCatalog })
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if !controller.starterOffered {
                starterOffer
                Divider()
            }
            group(app: nil)
            ForEach(controller.appsWithGestures, id: \.self) { bundleID in
                group(app: bundleID)
            }
            HStack {
                Button {
                    creating = true
                } label: {
                    Label(localization.string("gestures.new", defaultValue: "新建手势…"), systemImage: "plus")
                }
                .buttonStyle(.bordered).controlSize(.small)
                Spacer()
                if let result = lastResult {
                    Text(result).font(PluginSettingsTheme.Typography.rowDescription).foregroundStyle(.secondary)
                }
            }
            .padding(.horizontal, PluginSettingsTheme.Spacing.rowHorizontal)
            .padding(.vertical, PluginSettingsTheme.Spacing.interactiveRowVertical)
        }
        .sheet(isPresented: $creating) {
            DrawNewGestureSheet(controller: controller, titles: titles, isPresented: $creating)
        }
        .sheet(item: Binding(get: { editing.map(DrawSheetID.init) }, set: { editing = $0?.id })) { item in
            DrawEditGestureSheet(controller: controller, titles: titles, gestureID: item.id)
        }
    }

    @ViewBuilder private func group(app: String?) -> some View {
        let members = controller.gestures.filter { $0.app == app }
        if app == nil || !members.isEmpty {
            HStack {
                if let app {
                    DrawAppLabel(bundleID: app)
                } else {
                    Label(localization.string("edit.allApps", defaultValue: "所有应用"), systemImage: "square.grid.2x2")
                }
            }
            .font(PluginSettingsTheme.Typography.emphasizedRowTitle)
            .foregroundStyle(.secondary)
            .padding(.horizontal, PluginSettingsTheme.Spacing.rowHorizontal)
            .padding(.top, 12).padding(.bottom, 4)
            ForEach(members) { gesture in
                row(gesture)
                Divider()
            }
        }
    }

    private var starterOffer: some View {
        HStack(spacing: PluginSettingsTheme.Spacing.rowContentControl) {
            VStack(alignment: .leading, spacing: PluginSettingsTheme.Spacing.rowTitleDescription) {
                Text(localization.string("starter.title", defaultValue: "从常用手势开始"))
                    .font(PluginSettingsTheme.Typography.rowTitle)
                Text(localization.string("starter.detail", defaultValue: "下一个/上一个标签页、新建、关闭和重新载入，之后都可以修改。"))
                    .font(PluginSettingsTheme.Typography.rowDescription).foregroundStyle(.secondary)
            }
            Spacer(minLength: 12)
            Button(localization.string("starter.skip", defaultValue: "不用了"), action: controller.dismissStarterOffer)
                .buttonStyle(.bordered).controlSize(.small)
            Button(localization.string("starter.add", defaultValue: "添加"), action: controller.addStarterGestures)
                .buttonStyle(.borderedProminent).controlSize(.small)
        }
        .padding(.horizontal, PluginSettingsTheme.Spacing.rowHorizontal)
        .padding(.vertical, PluginSettingsTheme.Spacing.interactiveRowVertical)
    }

    private var lastResult: String? {
        guard controller.lastStrokeAt != nil else { return nil }
        if let name = controller.lastMatch {
            return String(format: localization.string("gestures.lastMatch", defaultValue: "上次：%@"), name)
        }
        return localization.string("gestures.noMatch", defaultValue: "上次：未识别")
    }

    private func row(_ gesture: DrawGesture) -> some View {
        HStack(spacing: PluginSettingsTheme.Spacing.rowContentControl) {
            DrawPatternPreview(pattern: gesture.pattern, animated: hovered == gesture.id)
                .frame(width: 40, height: 40)
            Text(controller.title(of: gesture)).font(PluginSettingsTheme.Typography.rowTitle).lineLimit(1)
            Spacer(minLength: 12)
            DrawActionMenu(selection: gesture.action, titles: titles, catalog: controller.macToolsCatalog,
                           allowsNothing: gesture.app != nil) { action in
                controller.setAction(gesture.id, action)
            }
            Button(localization.string("gestures.edit", defaultValue: "编辑…")) { editing = gesture.id }
                .buttonStyle(.bordered).controlSize(.small)
            Button { controller.removeGesture(gesture.id) } label: { Image(systemName: "minus.circle") }
                .buttonStyle(.borderless)
                .help(localization.string("gestures.remove", defaultValue: "删除"))
        }
        .padding(.horizontal, PluginSettingsTheme.Spacing.rowHorizontal)
        .padding(.vertical, PluginSettingsTheme.Spacing.interactiveRowVertical)
        .contentShape(Rectangle())
        .onHover { inside in hovered = inside ? gesture.id : (hovered == gesture.id ? nil : hovered) }
    }
}

private struct DrawSheetID: Identifiable { let id: UUID }

/// All Apps, or one app, as App Shortcuts' Application pop-up.
struct DrawScopePicker: View {
    let localization: PluginLocalization
    let app: String?
    let onPick: (String?) -> Void

    var body: some View {
        Menu {
            Button(localization.string("edit.allApps", defaultValue: "所有应用")) { onPick(nil) }
            Divider()
            ForEach(runningApps, id: \.bundleIdentifier) { running in
                Button(running.localizedName ?? running.bundleIdentifier ?? "") { onPick(running.bundleIdentifier) }
            }
            Divider()
            Button(localization.string("apps.other", defaultValue: "其他…")) {
                if let bundleID = DrawAppInfo.chooseApp() { onPick(bundleID) }
            }
        } label: {
            if let app { DrawAppLabel(bundleID: app) }
            else { Text(localization.string("edit.allApps", defaultValue: "所有应用")) }
        }
        .menuStyle(.button)
        .fixedSize()
    }

    private var runningApps: [NSRunningApplication] {
        NSWorkspace.shared.runningApplications.filter { $0.activationPolicy == .regular && $0.bundleIdentifier != nil }
            .sorted { ($0.localizedName ?? "") < ($1.localizedName ?? "") }
    }
}

/// Shape choice shared by the new and edit sheets: draw it on the trackpad, or pick a template.
struct DrawShapePicker: View {
    @ObservedObject var controller: DrawGesturesController
    let localization: PluginLocalization
    let pattern: GesturePattern
    let app: String?
    let recordingTarget: DrawGesturesController.RecordingTarget
    let excluding: UUID?
    let onTemplate: (GesturePattern) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .top, spacing: 16) {
                DrawPatternPreview(pattern: pattern, animated: true)
                    .frame(width: 120, height: 120)
                VStack(alignment: .leading, spacing: 8) {
                    Text(controller.recording == recordingTarget
                         ? localization.string("shape.drawNow", defaultValue: "现在用三指画出形状…")
                         : localization.string("shape.hint", defaultValue: "用三指在触控板上画出形状，或选择下面的形状。"))
                        .font(PluginSettingsTheme.Typography.rowDescription)
                        .fixedSize(horizontal: false, vertical: true)
                    Button(controller.recording == recordingTarget
                           ? localization.string("shape.cancel", defaultValue: "取消")
                           : (pattern.isEmpty ? localization.string("shape.draw", defaultValue: "在触控板上绘制")
                              : localization.string("shape.redraw", defaultValue: "重新绘制"))) {
                        controller.record(controller.recording == recordingTarget ? nil : recordingTarget)
                    }
                    .buttonStyle(.bordered).controlSize(.small)
                    if !pattern.isEmpty, let similar = controller.similarGesture(to: pattern, app: app, excluding: excluding) {
                        Label(String(format: localization.string("shape.similar", defaultValue: "与“%@”相似，可能会混淆"),
                                     controller.title(of: similar)), systemImage: "exclamationmark.triangle")
                            .font(PluginSettingsTheme.Typography.rowDescription)
                            .foregroundStyle(.orange)
                    } else if !pattern.isEmpty, let replaced = controller.replacedGesture(for: pattern, app: app) {
                        Label(String(format: localization.string("shape.replaces", defaultValue: "在此应用中代替“%@”"),
                                     controller.title(of: replaced)), systemImage: "arrow.triangle.swap")
                            .font(PluginSettingsTheme.Typography.rowDescription)
                            .foregroundStyle(.secondary)
                    }
                }
            }
            LazyVGrid(columns: Array(repeating: GridItem(.fixed(44), spacing: 8), count: 6), alignment: .leading, spacing: 8) {
                ForEach(DrawTemplate.allCases) { template in
                    Button { onTemplate(template.pattern) } label: {
                        DrawPatternPreview(pattern: template.pattern).frame(width: 44, height: 44)
                    }
                    .buttonStyle(.plain)
                }
            }
        }
    }
}

/// One sheet for a new gesture: where it applies, the shape, then what it does. No name to type.
struct DrawNewGestureSheet: View {
    @ObservedObject var controller: DrawGesturesController
    let titles: DrawActionTitles
    @Binding var isPresented: Bool
    @State private var app: String?
    @State private var pattern: GesturePattern = []
    @State private var action: DrawAction?

    private var localization: PluginLocalization { titles.localization }

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            Text(localization.string("new.title", defaultValue: "新建手势")).font(.title3.weight(.semibold))
            HStack {
                Text(localization.string("new.app", defaultValue: "应用")).font(PluginSettingsTheme.Typography.rowTitle)
                Spacer()
                DrawScopePicker(localization: localization, app: app) { app = $0; if $0 == nil, action == .nothing { action = nil } }
            }
            DrawShapePicker(controller: controller, localization: localization, pattern: pattern, app: app,
                            recordingTarget: .newGesture, excluding: nil) { pattern = $0 }
            HStack {
                Text(localization.string("new.action", defaultValue: "操作")).font(PluginSettingsTheme.Typography.rowTitle)
                Spacer()
                DrawActionMenu(selection: action, titles: titles, catalog: controller.macToolsCatalog,
                               allowsNothing: app != nil) { action = $0 }
            }
            HStack {
                Spacer()
                Button(localization.string("calibration.cancel", defaultValue: "取消")) { close() }
                    .keyboardShortcut(.cancelAction)
                Button(localization.string("gestures.add", defaultValue: "添加")) {
                    if let action { controller.addGesture(pattern: pattern, action: action, app: app) }
                    close()
                }
                .keyboardShortcut(.defaultAction)
                .disabled(pattern.isEmpty || action == nil)
            }
        }
        .padding(20)
        .frame(width: 460)
        .onChange(of: controller.recordedPattern) { _, recorded in
            if let recorded { pattern = recorded; controller.clearRecordedPattern() }
        }
    }

    private func close() {
        if controller.recording == .newGesture { controller.record(nil) }
        isPresented = false
    }
}

/// The shape, where it applies, and an optional name.
struct DrawEditGestureSheet: View {
    @ObservedObject var controller: DrawGesturesController
    let titles: DrawActionTitles
    let gestureID: UUID
    @Environment(\.dismiss) private var dismiss

    private var localization: PluginLocalization { titles.localization }
    private var gesture: DrawGesture? { controller.gestures.first { $0.id == gestureID } }

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            if let gesture {
                Text(controller.title(of: gesture)).font(.title3.weight(.semibold))
                HStack {
                    Text(localization.string("new.app", defaultValue: "应用")).font(PluginSettingsTheme.Typography.rowTitle)
                    Spacer()
                    DrawScopePicker(localization: localization, app: gesture.app) { controller.setApp(gesture.id, $0) }
                }
                DrawShapePicker(controller: controller, localization: localization, pattern: gesture.pattern, app: gesture.app,
                                recordingTarget: .existing(gesture.id), excluding: gesture.id) {
                    controller.setPattern(gesture.id, $0)
                }
                samplesRow(gesture)
                HStack {
                    Text(localization.string("new.action", defaultValue: "操作")).font(PluginSettingsTheme.Typography.rowTitle)
                    Spacer()
                    DrawActionMenu(selection: gesture.action, titles: titles, catalog: controller.macToolsCatalog,
                                   allowsNothing: gesture.app != nil) { controller.setAction(gesture.id, $0) }
                }
                TextField(localization.string("edit.name", defaultValue: "名称（可选）"),
                          text: Binding(get: { gesture.name }, set: { controller.rename(gesture.id, to: $0) }))
                    .textFieldStyle(.roundedBorder)
            }
            HStack {
                Spacer()
                Button(localization.string("edit.done", defaultValue: "完成")) {
                    if case .existing = controller.recording { controller.record(nil) }
                    dismiss()
                }
                .keyboardShortcut(.defaultAction)
            }
        }
        .padding(20)
        .frame(width: 480)
    }
}

extension DrawEditGestureSheet {
    /// BetterTouchTool's variations: more drawings of the same shape make near-misses match.
    @ViewBuilder func samplesRow(_ gesture: DrawGesture) -> some View {
        let recording = controller.recording == .addSample(gesture.id)
        HStack(spacing: 10) {
            ForEach(Array(gesture.samples.enumerated()), id: \.offset) { _, sample in
                DrawPatternPreview(pattern: sample).frame(width: 30, height: 30)
            }
            Spacer(minLength: 8)
            if gesture.samples.count > 1 {
                Button(localization.string("samples.clear", defaultValue: "只保留第一个")) { controller.clearExtraSamples(gesture.id) }
                    .buttonStyle(.borderless).controlSize(.small)
            }
            Button(recording ? localization.string("shape.drawNow", defaultValue: "现在用三指画出形状…")
                   : localization.string("samples.add", defaultValue: "再画一次以改进识别")) {
                controller.record(recording ? nil : .addSample(gesture.id))
            }
            .buttonStyle(.bordered).controlSize(.small)
            .disabled(!recording && gesture.samples.count >= DrawGesture.maximumSamples)
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(String(format: localization.string("samples.count", defaultValue: "%d 个样本"), gesture.samples.count))
    }
}

/// Apps where three-finger clicks stay ordinary clicks (games, drawing apps).
struct DrawDisabledAppsView: View {
    @ObservedObject var controller: DrawGesturesController
    let localization: PluginLocalization

    var body: some View {
        VStack(spacing: 0) {
            ForEach(controller.disabledApps.sorted { DrawAppInfo.name($0) < DrawAppInfo.name($1) }, id: \.self) { bundleID in
                HStack {
                    DrawAppLabel(bundleID: bundleID)
                    Spacer()
                    Button { controller.setDisabled(false, app: bundleID) } label: { Image(systemName: "minus.circle") }
                        .buttonStyle(.borderless)
                }
                .padding(.horizontal, PluginSettingsTheme.Spacing.rowHorizontal)
                .padding(.vertical, PluginSettingsTheme.Spacing.rowVertical)
                Divider()
            }
            HStack {
                DrawAppPicker(localization: localization, excluded: controller.disabledApps) { controller.setDisabled(true, app: $0) }
                Spacer()
            }
            .padding(.horizontal, PluginSettingsTheme.Spacing.rowHorizontal)
            .padding(.vertical, PluginSettingsTheme.Spacing.interactiveRowVertical)
        }
    }
}

/// "+" with running apps first, then Other… to choose any app, as App Shortcuts does.
struct DrawAppPicker: View {
    let localization: PluginLocalization
    let excluded: Set<String>
    let onPick: (String) -> Void

    var body: some View {
        Menu {
            ForEach(runningApps, id: \.bundleIdentifier) { app in
                Button(app.localizedName ?? app.bundleIdentifier ?? "") { app.bundleIdentifier.map(onPick) }
            }
            Divider()
            Button(localization.string("apps.other", defaultValue: "其他…")) {
                if let bundleID = DrawAppInfo.chooseApp(), !excluded.contains(bundleID) { onPick(bundleID) }
            }
        } label: {
            Label(localization.string("apps.add", defaultValue: "添加应用"), systemImage: "plus")
        }
        .menuStyle(.button)
        .fixedSize()
    }

    private var runningApps: [NSRunningApplication] {
        NSWorkspace.shared.runningApplications
            .filter { $0.activationPolicy == .regular && $0.bundleIdentifier.map { !excluded.contains($0) } == true }
            .sorted { ($0.localizedName ?? "") < ($1.localizedName ?? "") }
    }
}

struct DrawAppLabel: View {
    let bundleID: String

    var body: some View {
        HStack(spacing: 8) {
            if let icon = DrawAppInfo.icon(bundleID) {
                Image(nsImage: icon).resizable().frame(width: 18, height: 18)
            }
            Text(DrawAppInfo.name(bundleID)).lineLimit(1)
        }
    }
}

enum DrawAppInfo {
    /// Other…: any app on the Mac, as App Shortcuts lets you pick.
    @MainActor static func chooseApp() -> String? {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.application]
        panel.directoryURL = URL(fileURLWithPath: "/Applications")
        panel.allowsMultipleSelection = false
        guard panel.runModal() == .OK, let url = panel.url else { return nil }
        return Bundle(url: url)?.bundleIdentifier
    }

    @MainActor static func name(_ bundleID: String) -> String {
        guard let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID) else { return bundleID }
        return FileManager.default.displayName(atPath: url.path).replacingOccurrences(of: ".app", with: "")
    }

    @MainActor static func icon(_ bundleID: String) -> NSImage? {
        NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID).map { NSWorkspace.shared.icon(forFile: $0.path) }
    }
}
