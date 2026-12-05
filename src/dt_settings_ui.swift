// The native settings screen: Mac, iPhone / iPad and Apple Vision Pro. See
// dt_settings.h.
//
// The list of settings comes from dt_settings.cpp, which builds it by the SDK
// settings overlay's own rules and hands it over as JSON. This file decides
// only how each setting is shown: categories in a sidebar (a list to drill into
// on an iPhone), a grouped form of rows, each with a readable title, the
// setting's description beneath it and the platform's own control for its
// type. Changes apply at once, as in the overlay; daytona.ini is saved when the
// screen closes.
//
// Mac: a sheet on the game's window. iPhone, iPad, Apple Vision Pro: a form
// sheet over the game. Opened from F4, Start+Select on a controller, or the
// touch controls' gear (dt_touch_controls.cpp).

import DaytonaSettingsC
import Foundation
import SwiftUI

#if os(macOS)
import AppKit
#else
import UIKit
#endif

// MARK: - The model, from dt_settings.cpp

struct SettingsSnapshot: Decodable {
    var config: String
    var advanced: Bool
    var pendingRestart: Int
    var canQuit: Bool
    var display: [Setting]
    var entries: [Setting]
    var keys: [String]

    static let empty = SettingsSnapshot(config: "", advanced: false, pendingRestart: 0,
                                        canQuit: false, display: [], entries: [], keys: [])
}

struct Setting: Decodable, Identifiable, Equatable {
    var name: String
    var type: String           // bool, int, double, string, command
    var category: String
    var description: String
    var lifecycle: String      // live, restart, init
    var value: String
    var defaultValue: String
    var modified: Bool
    var keybind: Bool
    var min: Double?
    var max: Double?
    var allowed: [String]

    var id: String { name }
    var readOnly: Bool { lifecycle == "init" }
}

@MainActor
final class SettingsStore: ObservableObject {
    @Published private(set) var snapshot = SettingsSnapshot.empty

    func reload() {
        guard let text = dt_settings_snapshot() else { return }
        defer { dt_settings_free(text) }
        let data = Data(bytes: text, count: strlen(text))
        do {
            snapshot = try JSONDecoder().decode(SettingsSnapshot.self, from: data)
        } catch {
            FileHandle.standardError.write(Data("[settings] bad snapshot: \(error)\n".utf8))
        }
    }

    func set(_ setting: Setting, _ value: String) {
        guard value != setting.value else { return }
        _ = dt_settings_set(setting.name, value)
        reload()
    }

    func reset(_ setting: Setting) {
        dt_settings_reset(setting.name)
        reload()
    }

    func resetAll() {
        dt_settings_reset_all()
        reload()
    }

    func run(_ setting: Setting) {
        dt_settings_run(setting.name)
        reload()
    }

    func setAdvanced(_ on: Bool) {
        _ = dt_settings_set("settings_show_advanced", on ? "true" : "false")
        reload()
    }

    /// The settings to show on this platform. Window placement does nothing on
    /// an iPhone, iPad or Apple Vision Pro, whose window the system sizes.
    func visible(_ settings: [Setting]) -> [Setting] {
        #if os(macOS)
        return settings
        #else
        let hidden: Set<String> = ["window_width", "window_height", "monitor", "fullscreen",
                                   "resolution"]
        return settings.filter { !hidden.contains($0.name) }
        #endif
    }

    var displaySettings: [Setting] { visible(snapshot.display) }

    /// The categories with something to show, in the order the registry first
    /// lists them, as the overlay's tree.
    var categories: [String] {
        var seen = Set<String>()
        var order: [String] = []
        for entry in visible(snapshot.entries) where seen.insert(entry.category).inserted {
            order.append(entry.category)
        }
        return order.sorted { SettingsText.categoryOrder($0) < SettingsText.categoryOrder($1) }
    }

    func entries(in category: String) -> [Setting] {
        visible(snapshot.entries).filter { $0.category == category }
    }

    func search(_ query: String) -> [Setting] {
        let q = query.lowercased()
        return visible(snapshot.display + snapshot.entries).filter {
            $0.name.lowercased().contains(q) || $0.description.lowercased().contains(q)
                || SettingsText.title(for: $0).lowercased().contains(q)
        }
    }

    /// Other keybinds already on `key`.
    func conflicts(_ setting: Setting, key: String) -> [Setting] {
        guard !key.isEmpty else { return [] }
        return snapshot.entries.filter { $0.keybind && $0.name != setting.name && $0.value == key }
    }
}

// MARK: - Readable text

enum SettingsText {
    static let displayCategory = "\u{1}display"

    /// Titles for the settings a player meets; the rest are made from the name.
    static let titles: [String: String] = [
        "resolution": "Resolution",
        "fullscreen": "Full Screen",
        "vsync": "VSync",
        "audio_mute": "Mute Sound",
        "ffmpeg_verbose": "Verbose Audio Decoder Log",
        "mnk_mode": "Keyboard Controls",
        "mnk_user_index": "Keyboard Player",
        "mnk_sensitivity": "Mouse Sensitivity",
        "mnk_mouse_capture": "Capture the Mouse",
        "input_backend": "Input Backend",
        "guide_button": "Guide Button",
        "hid_mappings_file": "Controller Mappings File",
        "window_width": "Window Width",
        "window_height": "Window Height",
        "monitor": "Display",
        "render_scale": "Render Scale",
        "msaa": "Anti-Aliasing (MSAA)",
        "vision_3d": "3D",
        "vision_3d_depth": "Depth",
        "vision_3d_convergence": "Screen Distance",
        "vision_3d_ask": "Ask at Launch",
    ]

    static let categoryTitles: [String: String] = [
        "Audio": "Sound",
        "Input": "Controls",
        "Input/Keybinds/Controller": "Keyboard",
        "Input/Keybinds/System": "Shortcuts",
        "UI/Window": "Window",
        "Daytona": "3D",
        "Graphics": "Graphics",
    ]

    static let categoryIcons: [String: String] = [
        displayCategory: "display",
        "Audio": "speaker.wave.2",
        "Input": "gamecontroller",
        "Input/Keybinds/Controller": "keyboard",
        "Input/Keybinds/System": "command",
        "Input/Keybinds": "keyboard",
        "Keybinds": "command",
        "UI/Window": "macwindow",
        "Daytona": "cube.transparent",
        "Graphics": "sparkles",
        "GPU": "cpu",
        "Log": "doc.text",
    ]

    static func categoryOrder(_ category: String) -> Int {
        let order = ["Graphics", "Daytona", "Audio", "Input", "Input/Keybinds/Controller",
                     "Input/Keybinds/System", "UI/Window"]
        return order.firstIndex(of: category) ?? order.count
    }

    static func category(_ category: String) -> String {
        if category == displayCategory { return "Display" }
        if let title = categoryTitles[category] { return title }
        return category.split(separator: "/").joined(separator: " › ")
    }

    static func icon(_ category: String) -> String {
        if let icon = categoryIcons[category] { return icon }
        if let top = category.split(separator: "/").first, let icon = categoryIcons[String(top)] {
            return icon
        }
        return "slider.horizontal.3"
    }

    static func title(for setting: Setting) -> String {
        if setting.keybind, !setting.description.isEmpty { return setting.description }
        if let title = titles[setting.name] { return title }
        let words = setting.name.split(separator: "_").map(String.init)
        guard let first = words.first else { return setting.name }
        return ([first.prefix(1).uppercased() + first.dropFirst()] + words.dropFirst())
            .joined(separator: " ")
    }

    /// The description beneath the title (a keybind's is its title).
    static func detail(for setting: Setting) -> String? {
        if setting.keybind { return nil }
        var text = setting.description
        for prefix in ["Apple Vision Pro: "] where text.hasPrefix(prefix) {
            text.removeFirst(prefix.count)
        }
        guard !text.isEmpty else { return nil }
        return text.prefix(1).uppercased() + text.dropFirst()
    }

    /// How a choice reads in its menu.
    static func choice(_ value: String, of setting: Setting) -> String {
        switch setting.name {
        case "render_scale":
            guard let scale = Double(value) else { return value }
            let width = Int((1280 * scale / 64).rounded()) * 64
            let pixels = "\(width) × \(width * 9 / 16)"
            return scale == 1 ? "1× (\(pixels), the game's own)" : "\(value)× (\(pixels))"
        case "msaa":
            return value == "off" ? "Off" : value.replacingOccurrences(of: "x", with: "×")
        default:
            return value.isEmpty ? "Default" : value
        }
    }

    static func number(_ value: Double, integer: Bool) -> String {
        if integer { return String(Int(value.rounded())) }
        var text = String(format: "%.3f", value)
        while text.hasSuffix("0") { text.removeLast() }
        if text.hasSuffix(".") { text.removeLast() }
        return text
    }
}

// MARK: - The screen

struct SettingsScreen: View {
    @ObservedObject var store: SettingsStore
    let close: () -> Void

    @State private var selection: String?
    @State private var query = ""
    @State private var confirmReset = false
    @State private var confirmQuit = false
    #if !os(macOS)
    @Environment(\.horizontalSizeClass) private var sizeClass
    #endif

    private var allCategories: [String] {
        (store.displaySettings.isEmpty ? [] : [SettingsText.displayCategory]) + store.categories
    }

    var body: some View {
        NavigationSplitView {
            List(selection: $selection) {
                Section {
                    ForEach(allCategories, id: \.self) { category in
                        NavigationLink(value: category) {
                            Label(SettingsText.category(category),
                                  systemImage: SettingsText.icon(category))
                        }
                    }
                }
                Section {
                    Toggle("Advanced Settings", isOn: Binding(
                        get: { store.snapshot.advanced },
                        set: { store.setAdvanced($0) }))
                } footer: {
                    Text(store.snapshot.advanced
                         ? "Every setting, internal ones included."
                         : "Player settings only.")
                }
            }
            .navigationTitle("Settings")
            #if os(macOS)
            .navigationSplitViewColumnWidth(min: 180, ideal: 210)
            #else
            .toolbar {
                // An iPhone starts on this list, with no page beside it.
                if sizeClass == .compact {
                    ToolbarItem(placement: .confirmationAction) {
                        Button("Done", action: close)
                    }
                }
            }
            #endif
        } detail: {
            detail
                .toolbar { toolbar }
        }
        .searchable(text: $query, prompt: "Search Settings")
        .confirmationDialog("Reset every setting to its default?", isPresented: $confirmReset,
                            titleVisibility: .visible) {
            Button("Reset All", role: .destructive) { store.resetAll() }
        } message: {
            Text("This cannot be undone.")
        }
        .confirmationDialog("Quit Daytona USA?", isPresented: $confirmQuit,
                            titleVisibility: .visible) {
            Button("Quit", role: .destructive) { dt_settings_quit() }
        }
        .onAppear {
            store.reload()
            // DT_SETTINGS_PAGE=<category>: open on that page (screenshots
            // without clicking; with DT_OVERLAY_OPEN=1).
            if let page = ProcessInfo.processInfo.environment["DT_SETTINGS_PAGE"],
               allCategories.contains(page) {
                selection = page
            }
            #if os(macOS)
            if selection == nil { selection = allCategories.first }
            #else
            if selection == nil && sizeClass != .compact { selection = allCategories.first }
            #endif
        }
    }

    @ToolbarContentBuilder private var toolbar: some ToolbarContent {
            ToolbarItem(placement: .primaryAction) {
                Menu {
                    Button("Reset All to Defaults…", role: .destructive) { confirmReset = true }
                    if store.snapshot.canQuit {
                        Divider()
                        Button("Quit Daytona USA…") { confirmQuit = true }
                    }
                } label: {
                    Label("More", systemImage: "ellipsis.circle")
                }
            }
            ToolbarItem(placement: .confirmationAction) {
                Button("Done", action: close)
                    .keyboardShortcut(.cancelAction)
            }
    }

    @ViewBuilder private var detail: some View {
        if !query.isEmpty {
            SettingsForm(store: store, title: "Results", settings: store.search(query),
                         empty: "No settings match “\(query)”.")
        } else if let selection {
            SettingsForm(store: store, title: SettingsText.category(selection),
                         settings: selection == SettingsText.displayCategory
                             ? store.displaySettings : store.entries(in: selection),
                         empty: "Nothing to set here.")
        } else {
            Text("Choose a category")
                .foregroundStyle(.secondary)
        }
    }
}

struct SettingsForm: View {
    @ObservedObject var store: SettingsStore
    let title: String
    let settings: [Setting]
    let empty: String

    var body: some View {
        Form {
            if store.snapshot.pendingRestart > 0 {
                Section {
                    Label(store.snapshot.pendingRestart == 1
                          ? "1 change takes effect the next time you start the game."
                          : "\(store.snapshot.pendingRestart) changes take effect the next time you start the game.",
                          systemImage: "arrow.clockwise.circle")
                        .foregroundStyle(.orange)
                }
            }
            if settings.isEmpty {
                Text(empty).foregroundStyle(.secondary)
            } else {
                Section {
                    ForEach(settings) { setting in
                        SettingRow(store: store, setting: setting)
                    }
                } footer: {
                    if !store.snapshot.config.isEmpty {
                        Text("Saved to \(store.snapshot.config) when you close Settings.")
                    }
                }
            }
        }
        .formStyle(.grouped)
        .navigationTitle(title)
    }
}

// MARK: - One row

struct SettingRow: View {
    @ObservedObject var store: SettingsStore
    let setting: Setting

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            control
            notes
        }
        .disabled(setting.readOnly)
        .contextMenu {
            if setting.modified {
                Button("Reset to Default") { store.reset(setting) }
            }
        }
    }

    private var title: String { SettingsText.title(for: setting) }

    @ViewBuilder private var label: some View {
        HStack(spacing: 6) {
            Text(title)
            if setting.modified && !setting.readOnly {
                Button {
                    store.reset(setting)
                } label: {
                    Image(systemName: "arrow.uturn.backward.circle")
                }
                .buttonStyle(.borderless)
                .help("Reset to default (\(defaultText))")
                .accessibilityLabel("Reset \(title) to default")
            }
        }
    }

    private var defaultText: String {
        if setting.defaultValue.isEmpty { return setting.keybind ? "unbound" : "default" }
        if setting.type == "bool" { return setting.defaultValue == "true" ? "on" : "off" }
        return setting.defaultValue
    }

    @ViewBuilder private var notes: some View {
        if let detail = SettingsText.detail(for: setting) {
            Text(detail)
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        switch setting.lifecycle {
        case "restart":
            Label("Takes effect the next time you start the game", systemImage: "arrow.clockwise")
                .font(.caption)
                .foregroundStyle(.orange)
        case "init":
            Label("Set when the game starts", systemImage: "lock")
                .font(.caption)
                .foregroundStyle(.secondary)
        default:
            EmptyView()
        }
        if setting.keybind {
            let others = store.conflicts(setting, key: setting.value)
            if !others.isEmpty {
                Label("Also bound to \(others.map { SettingsText.title(for: $0) }.joined(separator: ", "))",
                      systemImage: "exclamationmark.triangle")
                    .font(.caption)
                    .foregroundStyle(.yellow)
            }
        }
    }

    @ViewBuilder private var control: some View {
        if setting.keybind {
            keybind
        } else {
            switch setting.type {
            case "bool":
                Toggle(isOn: Binding(get: { setting.value == "true" },
                                     set: { store.set(setting, $0 ? "true" : "false") })) {
                    label
                }
            case "command":
                HStack {
                    label
                    Spacer()
                    Button("Run") { store.run(setting) }
                }
            case "int", "double":
                if !setting.allowed.isEmpty {
                    choice
                } else {
                    NumberControl(store: store, setting: setting, label: AnyView(label))
                }
            default:
                if !setting.allowed.isEmpty {
                    choice
                } else {
                    HStack {
                        label
                        Spacer(minLength: 12)
                        CommitField(text: setting.value, prompt: defaultText) {
                            store.set(setting, $0)
                        }
                        .frame(maxWidth: 240)
                    }
                }
            }
        }
    }

    private var choice: some View {
        Picker(selection: Binding(get: { setting.value },
                                  set: { store.set(setting, $0) })) {
            ForEach(choices, id: \.self) { value in
                Text(SettingsText.choice(value, of: setting)).tag(value)
            }
        } label: {
            label
        }
    }

    /// The allowed values, and the current one if it was set by hand.
    private var choices: [String] {
        setting.allowed.contains(setting.value) ? setting.allowed
            : setting.allowed + [setting.value]
    }

    private var keybind: some View {
        Picker(selection: Binding(get: { setting.value },
                                  set: { store.set(setting, $0) })) {
            Text("Unbound").tag("")
            Divider()
            ForEach(keyChoices, id: \.self) { key in
                Text(key).tag(key)
            }
        } label: {
            label
        }
        .pickerStyle(.menu)
    }

    private var keyChoices: [String] {
        var keys = store.snapshot.keys
        if !setting.value.isEmpty && !keys.contains(setting.value) { keys.append(setting.value) }
        return keys
    }
}

/// A number: a stepper for a few values, a slider for a bounded range, a text
/// field otherwise.
struct NumberControl: View {
    @ObservedObject var store: SettingsStore
    let setting: Setting
    let label: AnyView

    @State private var dragging: Double?

    private var integer: Bool { setting.type == "int" }
    private var current: Double { Double(setting.value) ?? 0 }

    var body: some View {
        if let min = setting.min, let max = setting.max, max > min {
            let span = max - min
            if integer && span <= 12 {
                Stepper(value: Binding(get: { current },
                                       set: { store.set(setting, SettingsText.number($0, integer: true)) }),
                        in: min...max, step: 1) {
                    HStack {
                        label
                        Spacer()
                        Text(SettingsText.number(current, integer: true))
                            .monospacedDigit()
                            .foregroundStyle(.secondary)
                    }
                }
            } else if integer ? span <= 200 : span <= 20 {
                VStack(alignment: .leading, spacing: 2) {
                    HStack {
                        label
                        Spacer()
                        Text(SettingsText.number(dragging ?? current, integer: integer))
                            .monospacedDigit()
                            .foregroundStyle(.secondary)
                    }
                    Slider(value: Binding(get: { dragging ?? current },
                                          set: { dragging = $0
                                                 store.set(setting, SettingsText.number($0, integer: integer)) }),
                           in: min...max, step: integer ? 1 : span / 100) { editing in
                        if !editing { dragging = nil }
                    }
                }
            } else {
                field
            }
        } else {
            field
        }
    }

    private var field: some View {
        HStack {
            label
            Spacer(minLength: 12)
            CommitField(text: SettingsText.number(current, integer: integer),
                        prompt: setting.defaultValue, numeric: true) { text in
                guard var value = Double(text.trimmingCharacters(in: .whitespaces)) else { return }
                if let min = setting.min { value = Swift.max(value, min) }
                if let max = setting.max { value = Swift.min(value, max) }
                store.set(setting, SettingsText.number(value, integer: integer))
            }
            .frame(maxWidth: 140)
        }
    }
}

/// A text field that applies its text on Return or when it loses focus.
struct CommitField: View {
    let text: String
    var prompt: String = ""
    var numeric = false
    let commit: (String) -> Void

    @State private var editing = ""
    @FocusState private var focused: Bool

    var body: some View {
        TextField("", text: $editing, prompt: Text(prompt))
            .multilineTextAlignment(.trailing)
            .focused($focused)
            .autocorrectionDisabled()
            #if !os(macOS)
            .textInputAutocapitalization(.never)
            .keyboardType(numeric ? .numbersAndPunctuation : .default)
            #endif
            .onSubmit { commit(editing) }
            .onChange(of: focused) { isFocused in
                if !isFocused && editing != text { commit(editing) }
            }
            .onChange(of: text) { newValue in
                if !focused { editing = newValue }
            }
            .onAppear { editing = text }
    }
}

// MARK: - Presenting it

@MainActor
enum SettingsPresenter {
    static let store = SettingsStore()

    #if os(macOS)
    static var sheet: NSWindow?
    static weak var parent: NSWindow?

    static var isOpen: Bool { sheet != nil }

    static func open() {
        guard sheet == nil,
              let window = NSApp.windows.first(where: { $0.isVisible && $0.sheetParent == nil
                                                        && !($0 is NSPanel) }) else { return }
        dt_settings_opened()
        store.reload()
        let host = NSHostingController(rootView: SettingsScreen(store: store, close: close))
        let sheet = NSWindow(contentViewController: host)
        sheet.title = "Settings"
        sheet.styleMask = [.titled, .closable, .resizable, .fullSizeContentView]
        sheet.setContentSize(NSSize(width: 780, height: 560))
        sheet.contentMinSize = NSSize(width: 620, height: 420)
        self.sheet = sheet
        parent = window
        window.beginSheet(sheet) { _ in }
    }

    static func close() {
        guard let sheet else { return }
        self.sheet = nil
        parent?.endSheet(sheet)
        parent?.makeKey()
        dt_settings_closed()
    }
    #else
    static var host: UIViewController?

    static var isOpen: Bool { host != nil }

    final class Dismissal: NSObject, UIAdaptivePresentationControllerDelegate {
        func presentationControllerDidDismiss(_: UIPresentationController) {
            MainActor.assumeIsolated { SettingsPresenter.closed() }
        }
    }
    static let dismissal = Dismissal()

    static func open() {
        guard host == nil, let root = rootViewController() else { return }
        var top = root
        while let presented = top.presentedViewController { top = presented }
        dt_settings_opened()
        store.reload()
        let host = UIHostingController(rootView: SettingsScreen(store: store, close: close))
        host.modalPresentationStyle = .formSheet
        // Wide enough for the sidebar beside the page on an iPad and Apple
        // Vision Pro; an iPhone shows one at a time.
        host.preferredContentSize = CGSize(width: 900, height: 640)
        host.presentationController?.delegate = dismissal
        self.host = host
        top.present(host, animated: true)
    }

    static func close() {
        guard let host else { return }
        host.dismiss(animated: true)
        closed()
    }

    static func closed() {
        guard host != nil else { return }
        host = nil
        dt_settings_closed()
    }

    static func rootViewController() -> UIViewController? {
        let windows = UIApplication.shared.connectedScenes
            .compactMap { $0 as? UIWindowScene }
            .flatMap(\.windows)
        return (windows.first(where: \.isKeyWindow) ?? windows.first)?.rootViewController
    }
    #endif

    static func toggle() {
        if isOpen { close() } else { open() }
    }
}

@_cdecl("dt_settings_ui_toggle")
public func dt_settings_ui_toggle() {
    DispatchQueue.main.async {
        MainActor.assumeIsolated { SettingsPresenter.toggle() }
    }
}
