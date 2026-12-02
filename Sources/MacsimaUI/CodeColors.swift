// SPDX-License-Identifier: GPL-2.0-or-later

import AppKit
import MaximaKit
import SwiftUI

/// The colours of code cells: the system's, unless Settings › Appearance
/// has one for the light or the dark look (wxMaxima's Style settings keep a
/// light and a dark set too).
enum CodeColor: String, CaseIterable, Sendable {
    case comment, string, number, keyword, builtin, lisp

    var standard: NSColor {
        switch self {
        case .comment: .systemGray
        case .string: .systemRed
        case .number: .systemBlue
        case .keyword: .systemPurple
        case .builtin: .systemTeal
        case .lisp: .systemOrange
        }
    }

    var title: String {
        switch self {
        case .comment: String(localized: "Comments", comment: "Code colour")
        case .string: String(localized: "Strings", comment: "Code colour")
        case .number: String(localized: "Numbers", comment: "Code colour")
        case .keyword: String(localized: "Keywords", comment: "Code colour: if, for, do")
        case .builtin: String(localized: "Maxima's names", comment: "Code colour: integrate, sin, %pi")
        case .lisp: String(localized: "Lisp", comment: "Code colour")
        }
    }

    /// Where Settings keeps a chosen colour, as `#RRGGBB`.
    func key(dark: Bool) -> String { "CodeColor-\(rawValue)-\(dark ? "dark" : "light")" }

    /// The colour for `light` and `dark` (`#RRGGBB`; nil or unreadable: the
    /// system's). The name holds both, so two choices are never one colour.
    func color(light: String?, dark: String?) -> NSColor {
        let chosen = (light.flatMap(Self.parse), dark.flatMap(Self.parse))
        guard chosen.0 != nil || chosen.1 != nil else { return standard }
        let standard = standard
        let name = "MacsimaCode-\(rawValue) \(chosen.0.map(Self.hex) ?? "-") \(chosen.1.map(Self.hex) ?? "-")"
        return NSColor(name: name) { appearance in
            let isDark = appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
            return (isDark ? chosen.1 : chosen.0) ?? standard
        }
    }

    static func parse(_ hex: String) -> NSColor? {
        guard hex.wholeMatch(of: /#[0-9A-Fa-f]{6}/) != nil, let n = Int(hex.dropFirst(), radix: 16) else { return nil }
        return NSColor(srgbRed: CGFloat(n >> 16) / 255, green: CGFloat(n >> 8 & 255) / 255, blue: CGFloat(n & 255) / 255, alpha: 1)
    }

    static func hex(_ color: NSColor) -> String {
        guard let c = color.usingColorSpace(.sRGB) else { return "#000000" }
        func byte(_ x: CGFloat) -> Int { Int((min(max(x, 0), 1) * 255).rounded()) }
        return String(format: "#%02X%02X%02X", byte(c.redComponent), byte(c.greenComponent), byte(c.blueComponent))
    }

    /// The system's colour as it looks in the light or the dark appearance.
    func standardHex(dark: Bool) -> String {
        var hex = ""
        NSAppearance(named: dark ? .darkAqua : .aqua)?.performAsCurrentDrawingAppearance { hex = Self.hex(standard) }
        return hex
    }
}

/// Every code colour, read from the settings once for a pass over a cell.
struct CodePalette {
    var colors: [CodeColor: NSColor]

    static let standard = CodePalette(colors: [:])

    init(colors: [CodeColor: NSColor]) { self.colors = colors }

    init(store: UserDefaults) {
        colors = Dictionary(uniqueKeysWithValues: CodeColor.allCases.map {
            ($0, $0.color(light: store.string(forKey: $0.key(dark: false)), dark: store.string(forKey: $0.key(dark: true))))
        })
    }

    subscript(_ color: CodeColor) -> NSColor { colors[color] ?? color.standard }

    /// What is chosen, to see whether anything changed.
    static func choices(in store: UserDefaults) -> [String] {
        CodeColor.allCases.flatMap { c in [false, true].map { store.string(forKey: c.key(dark: $0)) ?? "" } }
    }
}

/// Settings › Appearance › Appearance: light, dark, or macOS's (wxMaxima's
/// three choices).
@MainActor
enum AppAppearance {
    static let key = "Appearance"
    private static var applied = "system"
    private static var observer: NSObjectProtocol?

    /// Applies the setting now and whenever it changes.
    static func follow() {
        apply()
        observer = NotificationCenter.default.addObserver(forName: UserDefaults.didChangeNotification, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated { apply() }
        }
    }

    private static func apply() {
        let wanted = AppSettings.store.string(forKey: key) ?? "system"
        guard wanted != applied else { return }
        applied = wanted
        NSApp.appearance = switch wanted {
        case "light": NSAppearance(named: .aqua)
        case "dark": NSAppearance(named: .darkAqua)
        default: nil
        }
    }
}

struct AppearanceSettings: View {
    @AppStorage(AppAppearance.key, store: AppSettings.store) private var appearance = "system"

    var body: some View {
        Form {
            Section {
                Picker("Appearance", selection: $appearance) {
                    Text("Light").tag("light")
                    Text("Dark").tag("dark")
                    Text("Follow System").tag("system")
                }
                .pickerStyle(.segmented)
            }
            Section {
                LabeledContent("Code colors") {
                    HStack {
                        Text("Light").frame(width: 60)
                        Text("Dark").frame(width: 60)
                    }
                    .foregroundStyle(.secondary)
                }
                ForEach(CodeColor.allCases, id: \.self) { color in
                    LabeledContent(color.title) {
                        HStack {
                            CodeColorWell(color: color, dark: false).frame(width: 60)
                            CodeColorWell(color: color, dark: true).frame(width: 60)
                        }
                    }
                }
                Button("Use Standard Colors") {
                    for color in CodeColor.allCases {
                        for dark in [false, true] { AppSettings.store.removeObject(forKey: color.key(dark: dark)) }
                    }
                }
            } footer: {
                Text("These apply to open worksheets at once.").font(.footnote).foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
    }
}

private struct CodeColorWell: View {
    let color: CodeColor
    let dark: Bool
    @AppStorage private var hex: String

    init(color: CodeColor, dark: Bool) {
        self.color = color
        self.dark = dark
        _hex = AppStorage(wrappedValue: "", color.key(dark: dark), store: AppSettings.store)
    }

    var body: some View {
        ColorPicker(selection: Binding {
            Color(nsColor: CodeColor.parse(hex) ?? CodeColor.parse(color.standardHex(dark: dark)) ?? color.standard)
        } set: { new in
            hex = CodeColor.hex(NSColor(new))
        }, supportsOpacity: false) {
            Text(dark ? "\(color.title), dark" : "\(color.title), light")
        }
        .labelsHidden()
    }
}
