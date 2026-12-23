/// The names a drawing expects its host app to define, close to the Claude app's values.
nonisolated enum DrawingStyle {
    static let css: String = {
        let light = colors.map { "  \($0.name): \($0.light);" }.joined(separator: "\n")
        let dark = colors.map { "    \($0.name): \($0.dark);" }.joined(separator: "\n")
        return """
            :root {
              color-scheme: light dark;
            \(light)
            \(sizes)
            }
            @media (prefers-color-scheme: dark) {
              :root {
            \(dark)
              }
            }
            \(elements)
            \(ramps.map(shapes).joined(separator: "\n"))
            """
    }()

    private struct Ramp {
        let name: String
        let stops: (s50: String, s100: String, s200: String, s600: String, s800: String, s900: String)
    }

    private static let ramps = [
        Ramp(name: "purple", stops: ("#EEEDFE", "#CECBF6", "#AFA9EC", "#534AB7", "#3C3489", "#26215C")),
        Ramp(name: "teal", stops: ("#E1F5EE", "#9FE1CB", "#5DCAA5", "#0F6E56", "#085041", "#04342C")),
        Ramp(name: "coral", stops: ("#FAECE7", "#F5C4B3", "#F0997B", "#993C1D", "#712B13", "#4A1B0C")),
        Ramp(name: "pink", stops: ("#FBEAF0", "#F4C0D1", "#ED93B1", "#993556", "#72243E", "#4B1528")),
        Ramp(name: "gray", stops: ("#EFEFEF", "#D1D1D1", "#B3B3B3", "#5E5E5E", "#444444", "#2C2C2C")),
        Ramp(name: "blue", stops: ("#E6F1FB", "#B5D4F4", "#85B7EB", "#185FA5", "#0C447C", "#042C53")),
        Ramp(name: "green", stops: ("#EAF3DE", "#C0DD97", "#97C459", "#3B6D11", "#27500A", "#173404")),
        Ramp(name: "amber", stops: ("#FAEEDA", "#FAC775", "#EF9F27", "#854F0B", "#633806", "#412402")),
        Ramp(name: "red", stops: ("#FCEBEB", "#F7C1C1", "#F09595", "#A32D2D", "#791F1F", "#501313")),
    ]

    // MARK: - Colors

    private typealias Color = (name: String, light: String, dark: String)

    private static let roles = ["accent": "blue", "danger": "red", "success": "green", "warning": "amber",
                                "pro": "purple"]
    private static let tints = ["red": "red", "orange": "coral", "yellow": "amber", "green": "green", "aqua": "teal",
                                "blue": "blue", "violet": "purple", "magenta": "pink"]

    private static let colors: [Color] = plain
        + roles.sorted { $0.key < $1.key }.flatMap { role, name in named(name).map { roleColors(role, $0) } ?? [] }
        + tints.sorted { $0.key < $1.key }.flatMap { hue, name in named(name).map { tintColors(hue, $0) } ?? [] }

    private static func named(_ name: String) -> Ramp? { ramps.first { $0.name == name } }

    private static func roleColors(_ role: String, _ ramp: Ramp) -> [Color] {
        let stops = ramp.stops
        return [("--text-\(role)", stops.s600, stops.s200), ("--bg-\(role)", stops.s50, stops.s900),
                ("--border-\(role)", stops.s200, stops.s600), ("--fill-\(role)", stops.s600, stops.s600),
                ("--fill-\(role)-hover", stops.s800, stops.s800), ("--on-\(role)", "#fff", "#fff")]
    }

    private static func tintColors(_ hue: String, _ ramp: Ramp) -> [Color] {
        [("--text-tint-\(hue)", ramp.stops.s600, ramp.stops.s200), ("--bg-tint-\(hue)", ramp.stops.s50, ramp.stops.s900)]
    }

    private static let plain: [Color] = [
        ("--surface-0", "#f7f7f7", "#0b0b0b"), ("--surface-1", "#ffffff", "#191919"),
        ("--surface-2", "#ffffff", "#1f1f1f"), ("--surface-3", "#ffffff", "#1f1f1f"),
        ("--surface-panel", "#ffffff", "#1f1f1f"), ("--surface-popover", "#ffffff", "#303030"),
        ("--page-bg", "#ffffff", "#191919"), ("--bg-neutral", "rgba(0,0,0,.045)", "rgba(255,255,255,.07)"),
        ("--bg-accent-muted", "rgba(24,95,165,.1)", "rgba(133,183,235,.12)"),
        ("--bg-highlight", "rgba(250,199,117,.45)", "rgba(239,159,39,.33)"),
        ("--text-primary", "rgba(0,0,0,.9)", "rgba(255,255,255,.93)"),
        ("--text-secondary", "rgba(0,0,0,.6)", "rgba(255,255,255,.6)"),
        ("--text-muted", "#737373", "#949494"), ("--text-disabled", "rgba(0,0,0,.35)", "rgba(255,255,255,.35)"),
        ("--border", "rgba(0,0,0,.1)", "rgba(255,255,255,.1)"),
        ("--border-strong", "rgba(0,0,0,.2)", "rgba(255,255,255,.2)"),
        ("--border-stronger", "rgba(0,0,0,.4)", "rgba(255,255,255,.4)"),
        ("--fill-primary", "#191919", "#efefef"), ("--fill-primary-hover", "#3c3c3c", "#d7d7d7"),
        ("--on-primary", "#ffffff", "#191919"), ("--fill-secondary", "rgba(0,0,0,.05)", "rgba(255,255,255,.15)"),
        ("--fill-secondary-hover", "rgba(0,0,0,.075)", "rgba(255,255,255,.21)"),
        ("--fill-ghost-hover", "rgba(0,0,0,.05)", "rgba(255,255,255,.075)"),
        ("--fill-ghost-selected", "rgba(0,0,0,.1)", "rgba(255,255,255,.15)"),
        ("--fill-field", "rgba(0,0,0,.03)", "rgba(255,255,255,.05)"),
        ("--fill-control", "rgba(0,0,0,.1)", "rgba(255,255,255,.1)"),
        ("--fill-disabled", "rgba(0,0,0,.025)", "rgba(255,255,255,.05)"),
        ("--fill-brand", "#C6613F", "#C6613F"), ("--on-brand", "#ffffff", "#ffffff"),
    ]

    private static let sizes = """
          --font-sans: -apple-system, BlinkMacSystemFont, "Helvetica Neue", sans-serif;
          --font-voice: ui-serif, "New York", Georgia, serif;
          --font-mono: ui-monospace, "SF Mono", Menlo, monospace;
          --radius: 8px; --h-control: 32px;
          --pad-sm: 8px; --pad-md: 12px; --pad-lg: 16px; --pad-xl: 24px;
          --gap-xs: 4px; --gap-sm: 8px; --gap-md: 12px; --gap-lg: 16px; --gap-xl: 24px;
          --font-size-caption: 12px; --font-size-footnote: 12px; --font-size-code: 13px; --font-size-body: 14px;
          --font-size-prose: 16px; --font-size-heading: 16px; --font-size-title: 18px; --font-size-page-title: 22px;
          --font-size-display: 28px;
          --shadow-sm: 0 1px 2px rgba(0,0,0,.08); --shadow-md: 0 2px 8px rgba(0,0,0,.1);
          --shadow-lg: 0 8px 24px rgba(0,0,0,.14); --shadow-popover: 0 8px 24px rgba(0,0,0,.12), 0 2px 6px rgba(0,0,0,.08);
          --dur-fast: 100ms; --dur-snap: 150ms; --dur-base: 200ms; --dur-sheet: 300ms; --dur-slow: 400ms;
          --ease-out: cubic-bezier(.2,0,0,1); --ease-snap: cubic-bezier(.3,0,.1,1);
          --ease-overshoot: cubic-bezier(.3,1.4,.6,1);
        """

    // MARK: - Elements

    private static let elements = """
        *, *::before, *::after { box-sizing: border-box; }
        body { margin: 0; padding: 32px 24px; background: var(--surface-1); color: var(--text-primary);
          font: 16px/1.7 var(--font-sans); -webkit-font-smoothing: antialiased; }
        main { max-width: 680px; margin: 0 auto; }
        h1, h2, h3 { font-weight: 500; line-height: 1.3; }
        h1 { font-size: 22px; } h2 { font-size: 18px; } h3 { font-size: 16px; }
        a { color: var(--text-accent); }
        code, pre { font-family: var(--font-mono); }
        button { font: 14px var(--font-sans); color: inherit; background: transparent; padding: 6px 14px;
          border: 0.5px solid var(--border-strong); border-radius: var(--radius); cursor: pointer; }
        button:hover { background: var(--fill-ghost-hover); }
        input:not([type=range], [type=checkbox], [type=radio], [type=color]), select, textarea { font: 14px var(--font-sans);
          color: inherit; background: var(--surface-2); min-height: 36px; padding: 6px 10px;
          border: 0.5px solid var(--border-strong); border-radius: var(--radius); }
        .sr-only { position: absolute; width: 1px; height: 1px; margin: -1px; padding: 0; overflow: hidden;
          clip-path: inset(50%); white-space: nowrap; border: 0; }
        main > svg { display: block; width: 100%; height: auto; }
        svg text { font-family: var(--font-sans); }
        svg text.t, svg text.ts, svg text.th { fill: var(--text-primary); font-size: 14px; }
        svg text.ts { fill: var(--text-secondary); font-size: 12px; }
        svg text.th { font-weight: 500; }
        svg .box { fill: var(--surface-0); stroke: var(--border-strong); }
        svg .arr { fill: none; stroke: var(--text-secondary); stroke-width: 1.5; }
        svg .leader { fill: none; stroke: var(--border-stronger); stroke-width: .5; stroke-dasharray: 4 4; }
        """

    /// A drawing's `c-blue` and its like color the shapes and the text inside.
    private static func shapes(of ramp: Ramp) -> String {
        func rules(fill: String, stroke: String, title: String, subtitle: String) -> String {
            let name = ".c-\(ramp.name)"
            return """
                svg :is(rect, circle, ellipse)\(name), svg \(name) > :is(rect, circle, ellipse) { fill: \(fill); stroke: \(stroke); }
                svg \(name) > text:is(.t, .th) { fill: \(title); } svg \(name) > text.ts { fill: \(subtitle); }
                """
        }
        let stops = ramp.stops
        return rules(fill: stops.s50, stroke: stops.s600, title: stops.s800, subtitle: stops.s600)
            + "\n@media (prefers-color-scheme: dark) {\n"
            + rules(fill: stops.s800, stroke: stops.s200, title: stops.s100, subtitle: stops.s200) + "\n}"
    }
}
