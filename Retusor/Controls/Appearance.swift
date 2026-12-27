import AppKit
import SwiftUI

enum Appearance: String, CaseIterable {
    case auto = "Auto", dark = "Dark", light = "Light"

    static let defaultsKey = "appearance"
    static var saved: Self { UserDefaults.standard.string(forKey: defaultsKey).flatMap(Self.init(rawValue:)) ?? .dark }

    func apply() {
        switch self {
        case .auto: NSApp.appearance = nil
        case .dark: NSApp.appearance = NSAppearance(named: .darkAqua)
        case .light: NSApp.appearance = NSAppearance(named: .aqua)
        }
    }

    static func isLight(_ appearance: NSAppearance) -> Bool { appearance.bestMatch(from: [.aqua, .darkAqua]) == .aqua }

    static func gray(dark: CGFloat, light: CGFloat) -> NSColor {
        NSColor(name: nil) { appearance in
            let value = isLight(appearance) ? light : dark
            return NSColor(srgbRed: value, green: value, blue: value, alpha: 1)
        }
    }

    /// Around the photo.
    static let canvas = gray(dark: 0.11, light: 0.86)
    /// The squares behind what's clear in a picture.
    static let clear = (gray(dark: 0.2, light: 1), gray(dark: 0.27, light: 0.93))
    /// The knob of a slider that can't be used now.
    static let idleKnob = Color(nsColor: gray(dark: 0.42, light: 0.78))
    static let ink = Color(nsColor: gray(dark: 1, light: 0))
    /// Under a graph: a dark well in Dark, a faint gray in Light.
    static let graph = Color(nsColor: NSColor(name: nil) { NSColor(white: 0, alpha: isLight($0) ? 0.06 : 0.35) })
}
