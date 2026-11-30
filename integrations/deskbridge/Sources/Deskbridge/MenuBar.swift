import AppKit

/// The desk switch in the menu bar. Its title is the Mac the M70 was last switched
/// to, so a glance at the top right answers "where is the big screen right now".
/// Quitting Deskflow removes it.
@MainActor
final class MenuBar: NSObject {
    private let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
    private let switcher: Switcher
    private let onArrange: () -> Void
    private let controlURL: URL?

    private let panelItem = NSMenuItem()
    private let displayItem = NSMenuItem()
    private let linkItem = NSMenuItem()
    private let problemItem = NSMenuItem()
    private let personalItem = NSMenuItem()
    private let workItem = NSMenuItem()
    private let pairItem = NSMenuItem()
    private let refreshItem = NSMenuItem()

    init(switcher: Switcher, controlURL: URL?, onArrange: @escaping () -> Void) {
        self.switcher = switcher
        self.controlURL = controlURL
        self.onArrange = onArrange
        super.init()
        build()
        render()
    }

    private func build() {
        let menu = NSMenu()
        // Enabled states are set here and in render(), not guessed by AppKit.
        menu.autoenablesItems = false

        let header = NSMenuItem(title: "This Mac: \(Config.side.title)", action: nil, keyEquivalent: "")
        header.isEnabled = false
        menu.addItem(header)
        for info in [panelItem, displayItem, linkItem, problemItem] {
            info.isEnabled = false
            menu.addItem(info)
        }

        menu.addItem(.separator())
        add(personalItem, "Switch Monitor to Personal Mac", #selector(makePersonal), to: menu, key: "1")
        add(workItem, "Switch Monitor to Work Mac", #selector(makeWork), to: menu, key: "2")
        add(refreshItem, "Refresh", #selector(refreshDesk), to: menu)

        menu.addItem(.separator())
        add(NSMenuItem(), "Arrange Displays…", #selector(arrangeDesk), to: menu)
        add(pairItem, "Pair Monitor…", #selector(pairMonitor), to: menu)
        if controlURL != nil {
            add(NSMenuItem(), "Copy Phone Control Link", #selector(copyControlURL), to: menu)
            add(NSMenuItem(), "Show Phone Certificate…", #selector(showCertificate), to: menu)
        }
        add(NSMenuItem(), "Open Desk Control Log", #selector(openLog), to: menu)

        item.button?.font = .monospacedDigitSystemFont(ofSize: 13, weight: .medium)
        item.menu = menu
    }

    private func add(_ entry: NSMenuItem, _ title: String, _ action: Selector, to menu: NSMenu, key: String = "") {
        entry.title = title
        entry.target = self
        entry.action = action
        // Shows the global shortcut beside the item.
        entry.keyEquivalent = key
        entry.keyEquivalentModifierMask = [.control, .option, .command]
        menu.addItem(entry)
    }

    func render() {
        let panel = switcher.panelSide

        item.button?.title = switcher.activity == nil ? "▣ \(panel?.short ?? "?")" : "▣ …"
        item.button?.toolTip = panel.map { "Monitor switched to the \($0.title)" } ?? "Monitor owner unknown"

        panelItem.title = "Monitor: \(panel?.title ?? "unknown")"
        displayItem.title = "M70 here: \(SharedDisplay.describe())"
        linkItem.title = switcher.isLinked
            ? "Connected to the \(Config.side.other.title)"
            : "\(Config.side.other.title) offline"

        if let activity = switcher.activity {
            problemItem.title = activity
            problemItem.isHidden = false
        } else if let problem = switcher.panelError {
            problemItem.title = "⚠ \(problem)"
            problemItem.isHidden = false
        } else {
            problemItem.isHidden = true
        }

        personalItem.state = panel == .personal ? .on : .off
        workItem.state = panel == .work ? .on : .off

        let idle = switcher.activity == nil
        for entry in [personalItem, workItem, pairItem] {
            entry.isEnabled = idle
        }
        refreshItem.title = panel.map { "Refresh (re-apply \($0.title))" } ?? "Refresh"
        refreshItem.isEnabled = idle && panel != nil
    }

    // MARK: - Actions

    @objc private func makePersonal() { switcher.makePrimary(.personal) }
    @objc private func makeWork() { switcher.makePrimary(.work) }
    @objc private func refreshDesk() { switcher.refreshNow() }
    @objc private func arrangeDesk() { onArrange() }
    @objc private func pairMonitor() { switcher.pairMonitor() }
    @objc private func openLog() { NSWorkspace.shared.open(Config.logFile) }
    /// Reveals the certificate in Finder, ready to AirDrop to the phone.
    @objc private func showCertificate() {
        NSWorkspace.shared.activateFileViewerSelecting([Config.controlAuthorityFile])
    }
    @objc private func copyControlURL() {
        guard let controlURL else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(controlURL.absoluteString, forType: .string)
    }
}
