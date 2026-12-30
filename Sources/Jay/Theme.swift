import SwiftUI
import AppKit

/// Paper and ink. One accent, tuned for each mode. Contrast is checked in the self-test.
enum Theme {
    static func dynamic(_ light: UInt32, _ dark: UInt32, highLight: UInt32? = nil, highDark: UInt32? = nil) -> NSColor {
        NSColor(name: nil) { a in
            let isDark = a.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
            let more = NSWorkspace.shared.accessibilityDisplayShouldIncreaseContrast
            return rgb(isDark ? (more ? highDark ?? dark : dark) : (more ? highLight ?? light : light))
        }
    }
    static func rgb(_ v: UInt32) -> NSColor { NSColor(srgbRed: CGFloat(v >> 16 & 255) / 255, green: CGFloat(v >> 8 & 255) / 255, blue: CGFloat(v & 255) / 255, alpha: 1) }

    static let paperHex: (UInt32, UInt32) = (0xF3F1EA, 0x111827)
    static let raisedHex: (UInt32, UInt32) = (0xFDFCF9, 0x1D273B)
    static let inkHex: (UInt32, UInt32) = (0x1B2233, 0xE8EBF2)
    static let quietHex: (UInt32, UInt32) = (0x4A5266, 0xB4BCCD)
    static let faintHex: (UInt32, UInt32) = (0x5B6272, 0x929CB1)
    static let accentHex: (UInt32, UInt32) = (0x235FCB, 0x86AEF8)

    static let paper = dynamic(paperHex.0, paperHex.1)
    static let raised = dynamic(raisedHex.0, raisedHex.1)
    static let page = dynamic(0xFFFFFF, 0x151C2B)
    static let ink = dynamic(inkHex.0, inkHex.1, highLight: 0x000000, highDark: 0xFFFFFF)
    static let quiet = dynamic(quietHex.0, quietHex.1, highLight: 0x1B2233, highDark: 0xE8EBF2)
    static let faint = dynamic(faintHex.0, faintHex.1, highLight: 0x333A4A, highDark: 0xCDD3E0)
    static let accent = dynamic(accentHex.0, accentHex.1)
    static let line = dynamic(0xDDD9CD, 0x2B3750, highLight: 0x8A8678, highDark: 0x7D8AA6)
    static let hover = dynamic(0xE9E6DB, 0x1A2438)
    static let mark = dynamic(0xFFE19A, 0x5A4A1E)

    /// 120 to 220 ms, and nothing at all when the person asked for less motion.
    @MainActor static var quick: Animation? { NSWorkspace.shared.accessibilityDisplayShouldReduceMotion ? nil : .easeOut(duration: 0.14) }
    @MainActor static var settle: Animation? { NSWorkspace.shared.accessibilityDisplayShouldReduceMotion ? nil : .spring(duration: 0.22, bounce: 0.12) }

    static func contrast(_ a: UInt32, _ b: UInt32) -> Double {
        func l(_ v: UInt32) -> Double {
            func c(_ x: UInt32) -> Double { let s = Double(x & 255) / 255; return s <= 0.04045 ? s / 12.92 : pow((s + 0.055) / 1.055, 2.4) }
            return 0.2126 * c(v >> 16) + 0.7152 * c(v >> 8) + 0.0722 * c(v)
        }
        let x = l(a), y = l(b)
        return (max(x, y) + 0.05) / (min(x, y) + 0.05)
    }
}

extension Color {
    static let paper = Color(nsColor: Theme.paper), raised = Color(nsColor: Theme.raised), ink = Color(nsColor: Theme.ink), quiet = Color(nsColor: Theme.quiet)
    static let faint = Color(nsColor: Theme.faint), jay = Color(nsColor: Theme.accent), line = Color(nsColor: Theme.line), hover = Color(nsColor: Theme.hover), mark = Color(nsColor: Theme.mark)
}

struct IconButton: View {
    let symbol: String, label: String
    var active = false
    var size: CGFloat = 14
    let action: () -> Void
    @State private var over = false
    @Environment(\.isEnabled) private var enabled
    var body: some View {
        Button(action: action) {
            Image(systemName: symbol).font(.system(size: size, weight: .medium)).frame(width: 28, height: 28)
                .foregroundStyle(active ? Color.jay : enabled ? Color.quiet : Color.faint.opacity(0.45))
                .background(over && enabled ? Color.hover : .clear, in: .rect(cornerRadius: 7)).contentShape(.rect)
        }
        .buttonStyle(.plain).onHover { over = $0 }.help(label).accessibilityLabel(label)
    }
}

struct SiteIcon: View {
    let image: NSImage?, host: String
    var size: CGFloat = 16
    var body: some View {
        if let image { Image(nsImage: image).resizable().interpolation(.high).frame(width: size, height: size).clipShape(.rect(cornerRadius: 3)).accessibilityHidden(true) }
        else {
            Text(host.first.map { String($0).uppercased() } ?? "·").font(.system(size: size * 0.6, weight: .semibold)).foregroundStyle(Color.quiet)
                .frame(width: size, height: size).background(Color.line, in: .rect(cornerRadius: 4)).accessibilityHidden(true)
        }
    }
}
