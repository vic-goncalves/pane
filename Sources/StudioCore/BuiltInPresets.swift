import Foundation

public enum BuiltInPresets {
    static func id(_ n: Int) -> UUID {
        UUID(uuidString: String(format: "5C4EE700-0000-4000-8000-%012d", n))!
    }

    static func make(_ n: Int, _ name: String, _ bg: Background, frame: FrameStyle = .none, dark: Bool? = nil,
                     padding: Double = 56, shadow: ShadowKind = .soft, radius: Double = 10, border: Bool = false) -> Preset {
        var style = Style(background: bg)
        style.frame.style = frame
        style.frame.barHeight = frame.defaultBarHeight
        if let dark { style.frame.appearance = dark ? .dark : .light }
        style.layout.paddingX = padding
        style.layout.paddingY = padding
        style.layout.shadow = ShadowSettings(kind: shadow)
        style.layout.cornerRadius = radius
        style.layout.border = border
        return Preset(id: id(n), name: name, style: style, isBuiltIn: true)
    }

    public static let all: [Preset] = [
        make(1, "Paper", .gradient(["#F5F3EF", "#E9E6E0"], angle: 120), border: true),
        make(2, "Midnight", .gradient(["#1B2236", "#0D111C"], angle: 120), frame: .macOS, dark: true, shadow: .floating, radius: 12),
        make(3, "Slate", .gradient(["#8B96A8", "#5D6878"], angle: 135)),
        make(4, "Sand", .gradient(["#EBDFC9", "#D8C3A0"], angle: 135)),
        make(5, "Peach", .gradient(["#FFD9C2", "#F7A79A"], angle: 135)),
        make(6, "Lavender", .gradient(["#E6DEFF", "#B9A8F0"], angle: 135)),
        make(7, "Ocean", .gradient(["#5AB8E6", "#2D63C8"], angle: 135), shadow: .floating),
        make(8, "Forest", .gradient(["#7FA685", "#2F5547"], angle: 135)),
        make(9, "Aurora", .gradient(["#7B5CE0", "#3FA7D6", "#6DD3A8"], angle: 125), frame: .macOS, dark: false, shadow: .floating, radius: 12),
        make(10, "Transparent", Background(kind: .transparent), padding: 40, border: true),
    ]

    public static var defaultPreset: Preset { all[0] }
}
