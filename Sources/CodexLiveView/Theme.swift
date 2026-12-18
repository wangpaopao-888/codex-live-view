import AppKit
import LiveCore

struct Theme {
    static let canvas = color(0x0B101B)
    static let panel = color(0x101826)
    static let header = color(0x151E2D)
    static let border = color(0x27354B)
    static let ink = color(0xE8EDF8)
    static let muted = color(0x91A1BD)
    static let quiet = color(0x647693)
    static let terminal = color(0x819EFF)
    static let file = color(0x56E2B8)
    static let deletion = color(0xFF849B)
    static let warning = color(0xFFAD82)
    static let keyword = color(0xC5A3FF)
    static let type = color(0x75D7F2)
    static let string = color(0x9CE2AC)
    static let number = color(0xF6C78A)
    static let function = color(0x88B9FF)
    static let property = color(0xE7B9F5)
    static let punctuation = color(0xA6B5CF)
    static let comment = color(0x7588A5)

    static func identityColor(_ context: ActivityContext) -> NSColor {
        let palette: [UInt32] = [0x7DD3FC, 0xD5A7FF, 0xA4E3A3, 0xF5BE77, 0xF6A0AE, 0x91B5FF, 0x61E1C6, 0xE7CE83]
        var hash: UInt32 = 2166136261
        for byte in context.colorKey.utf8 { hash = (hash ^ UInt32(byte)) &* 16777619 }
        return color(palette[Int(hash % UInt32(palette.count))])
    }

    static func color(_ hex: UInt32) -> NSColor {
        NSColor(srgbRed: CGFloat((hex >> 16) & 255) / 255, green: CGFloat((hex >> 8) & 255) / 255,
                blue: CGFloat(hex & 255) / 255, alpha: 1)
    }
}

func label(_ text: String = "", size: CGFloat, weight: NSFont.Weight = .regular, color: NSColor = Theme.ink, mono: Bool = false) -> NSTextField {
    let view = NSTextField(labelWithString: text)
    view.font = mono ? .monospacedSystemFont(ofSize: size, weight: weight) : .systemFont(ofSize: size, weight: weight)
    view.textColor = color
    view.lineBreakMode = .byTruncatingMiddle
    view.maximumNumberOfLines = 1
    return view
}

func layerView(color: NSColor, radius: CGFloat = 0) -> NSView {
    let view = NSView()
    view.wantsLayer = true
    view.layer?.backgroundColor = color.cgColor
    view.layer?.cornerRadius = radius
    return view
}
