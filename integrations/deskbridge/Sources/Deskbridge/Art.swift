/// The drawings on the phone page. App buttons use the icons of the installed apps;
/// these cover everything else.
enum Art {
    private static func line(_ paths: String, name: String = "glyph") -> String {
        "<svg class=\"\(name)\" viewBox=\"0 0 24 24\" fill=\"none\" stroke=\"currentColor\" stroke-width=\"1.8\" stroke-linecap=\"round\" stroke-linejoin=\"round\" aria-hidden=\"true\">\(paths)</svg>"
    }

    /// A house for the Personal Mac, a briefcase for the Work Mac.
    static func side(_ side: Side) -> String {
        switch side {
        case .personal:
            return line("<path d=\"M3 11 12 3.5 21 11\"/><path d=\"M5.5 9.5V20H10v-5.5h4V20h4.5V9.5\"/>")
        case .work:
            return line("<rect x=\"3\" y=\"7.5\" width=\"18\" height=\"12.5\" rx=\"2.5\"/><path d=\"M9 7.5V6a2 2 0 0 1 2-2h2a2 2 0 0 1 2 2v1.5M3 12.5h18M12 11.5v2\"/>")
        }
    }

    static let arrow = line("<path d=\"M4 12h15M13.5 6.5 19 12l-5.5 5.5\"/>", name: "arrow")

    static let nextWindow = line("<path d=\"M8 8V5.5A1.5 1.5 0 0 1 9.5 4h10A1.5 1.5 0 0 1 21 5.5v8a1.5 1.5 0 0 1-1.5 1.5H16\"/><rect x=\"3\" y=\"8\" width=\"13\" height=\"12\" rx=\"1.5\"/><path d=\"M6.5 14h6M10 11.5l2.5 2.5-2.5 2.5\"/>")

    static let bell = line("<path d=\"M6 16v-5a6 6 0 0 1 12 0v5l1.5 2h-15ZM10 21h4\"/>")

    static let bellOff = line("<path d=\"M6 16v-5a6 6 0 0 1 12 0v5l1.5 2h-15ZM10 21h4M4 4l16 16\"/>")

    /// A passport booklet, for the visa page button.
    static let visa = """
    <svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 64 64">
    <rect x="10" y="3" width="44" height="58" rx="6" fill="#1f4e9c"/>
    <rect x="10" y="3" width="6" height="58" rx="3" fill="#173b78"/>
    <g fill="none" stroke="#f4c95d" stroke-width="2" stroke-linecap="round">
    <circle cx="35" cy="25" r="12"/><ellipse cx="35" cy="25" rx="5" ry="12"/><path d="M23 25h24"/>
    </g>
    <text x="35" y="52" text-anchor="middle" font-family="-apple-system,Helvetica,sans-serif" font-size="11" font-weight="700" letter-spacing="1" fill="#f4c95d">VISA</text>
    </svg>
    """

    /// Stands in while an app's own icon cannot be fetched, such as when its Mac is off.
    static func letter(_ title: String) -> String {
        """
        <svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 64 64">
        <rect x="4" y="4" width="56" height="56" rx="14" fill="#3b466b"/>
        <text x="32" y="43" text-anchor="middle" font-family="-apple-system,Helvetica,sans-serif" font-size="30" font-weight="700" fill="#fff">\(title.prefix(1))</text>
        </svg>
        """
    }
}
