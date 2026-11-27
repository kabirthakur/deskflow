import AppKit

/// Menu bar only. The title is the Mac the M70 is currently showing, so a glance
/// at the top right answers "where is the big screen right now".
@MainActor
final class MenuBar {
    private let item = NSStatusItem.deskbridge()
    private let switcher: Switcher
    private let onArrange: () -> Void
    private let controlURL: URL?
    private let menu = NSMenu()

    private let panelItem = NSMenuItem(title: "", action: nil, keyEquivalent: "")
    private let displayItem = NSMenuItem(title: "", action: nil, keyEquivalent: "")
    private let linkItem = NSMenuItem(title: "", action: nil, keyEquivalent: "")
    private let problemItem = NSMenuItem(title: "", action: nil, keyEquivalent: "")
    private let personalItem = NSMenuItem(title: "", action: #selector(makePersonal), keyEquivalent: "")
    private let workItem = NSMenuItem(title: "", action: #selector(makeWork), keyEquivalent: "")

    init(switcher: Switcher, controlURL: URL?, onArrange: @escaping () -> Void) {
        self.switcher = switcher
        self.controlURL = controlURL
        self.onArrange = onArrange
        build()
        render()
    }

    private func build() {
        let header = NSMenuItem(title: "This Mac: \(Config.side.title)", action: nil, keyEquivalent: "")
        header.isEnabled = false
        menu.addItem(header)
        for item in [panelItem, displayItem, linkItem] {
            item.isEnabled = false
            menu.addItem(item)
        }
        problemItem.isEnabled = false
        menu.addItem(problemItem)

        menu.addItem(.separator())

        let arrange = NSMenuItem(title: "Arrange Desk…", action: #selector(arrangeDesk), keyEquivalent: "a")
        arrange.target = self
        menu.addItem(arrange)

        menu.addItem(.separator())

        personalItem.target = self
        personalItem.keyEquivalent = "1"
        personalItem.keyEquivalentModifierMask = [.control, .option, .command]
        menu.addItem(personalItem)

        workItem.target = self
        workItem.keyEquivalent = "2"
        workItem.keyEquivalentModifierMask = [.control, .option, .command]
        menu.addItem(workItem)

        menu.addItem(.separator())

        let refresh = NSMenuItem(title: "Refresh", action: #selector(refresh), keyEquivalent: "r")
        refresh.target = self
        menu.addItem(refresh)

        let logs = NSMenuItem(title: "Open Log", action: #selector(openLog), keyEquivalent: "")
        logs.target = self
        menu.addItem(logs)

        if controlURL != nil {
            let phone = NSMenuItem(title: "Copy Phone Control Link", action: #selector(copyControlURL), keyEquivalent: "")
            phone.target = self
            menu.addItem(phone)
        }

        let quit = NSMenuItem(title: "Quit Deskbridge", action: #selector(quit), keyEquivalent: "q")
        quit.target = self
        menu.addItem(quit)

        item.menu = menu
    }

    func render() {
        let panel = switcher.panelSide

        item.button?.title = switcher.activity == nil ? "▣ \(panel?.short ?? "?")" : "▣ …"
        item.button?.toolTip = panel.map { "M70 claimed by the \($0.title)" } ?? "M70 ownership unknown"

        panelItem.title = "Claimed: \(panel?.title ?? "unknown")"
        displayItem.title = "M70 here: \(SharedDisplay.describe())"
        linkItem.title = switcher.isLinked
            ? "Link: encrypted, connected to \(Config.side.other.title)"
            : "Link: \(Config.side.other.title) offline"

        if let activity = switcher.activity {
            problemItem.title = activity
            problemItem.isHidden = false
        } else if let problem = switcher.panelError {
            problemItem.title = "⚠ \(problem)"
            problemItem.isHidden = false
        } else {
            problemItem.isHidden = true
        }

        personalItem.title = "Make Personal Mac Primary"
        personalItem.state = panel == .personal ? .on : .off
        workItem.title = "Make Work Mac Primary"
        workItem.state = panel == .work ? .on : .off

        let busy = switcher.activity != nil
        personalItem.isEnabled = !busy
        workItem.isEnabled = !busy
    }

    // MARK: - Actions

    @objc private func arrangeDesk() { onArrange() }
    @objc private func makePersonal() { switcher.makePrimary(.personal) }
    @objc private func makeWork() { switcher.makePrimary(.work) }
    @objc private func refresh() { switcher.refreshNow() }
    @objc private func openLog() { NSWorkspace.shared.open(Config.logFile) }
    @objc private func copyControlURL() {
        guard let controlURL else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(controlURL.absoluteString, forType: .string)
    }
    @objc private func quit() { NSApp.terminate(nil) }
}

private extension NSStatusItem {
    static func deskbridge() -> NSStatusItem {
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        item.button?.font = .monospacedDigitSystemFont(ofSize: 13, weight: .medium)
        return item
    }
}
