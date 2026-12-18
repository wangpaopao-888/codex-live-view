import AppKit
import LiveCore

struct TerminalAppearance {
    static let canvas = Theme.color(0x151411)
    static let header = Theme.color(0x221E18)
    static let footer = Theme.color(0x1B1813)
    static let border = Theme.color(0x443A2E)
    static let ink = Theme.color(0xF5EEE3)
    static let output = Theme.color(0xD3CABE)
    static let muted = Theme.color(0xA89B89)
    static let quiet = Theme.color(0x928574)

    let category: String
    let symbol: String
    let accent: NSColor

    init(command: String) {
        switch TerminalFamily.classify(command) {
        case .shell:
            category = "SHELL"
            symbol = "terminal.fill"
            accent = Theme.color(0xF1C27C)
        case .build:
            category = "BUILD"
            symbol = "hammer.fill"
            accent = Theme.color(0x73D6EE)
        case .test:
            category = "TEST"
            symbol = "checkmark.seal"
            accent = Theme.color(0xA8DE93)
        case .versionControl:
            category = "GIT"
            symbol = "arrow.triangle.branch"
            accent = Theme.color(0xC7A9F5)
        case .network:
            category = "NETWORK"
            symbol = "network"
            accent = Theme.color(0xFFA481)
        }
    }
}
