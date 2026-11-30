import Foundation

/// Which Mac a piece of state belongs to. There are exactly two.
enum Side: String, Codable, CaseIterable {
    case personal
    case work

    var other: Side { self == .personal ? .work : .personal }

    var title: String { self == .personal ? "Personal Mac" : "Work Mac" }

    var short: String { self == .personal ? "P" : "W" }

    /// Human label for the port this Mac is plugged into on the M70.
    var inputSource: String { self == .personal ? "HDMI2" : "USB-C" }
}

enum Config {
    // MARK: - The shared monitor

    /// EDID vendor/model of the Samsung Smart M70D. These come off the panel, so
    /// they are the same numbers on both Macs even though the cable and the
    /// CoreGraphics display UUID differ per machine.
    static let sharedDisplayVendor: UInt32 = 19501
    static let sharedDisplayModel: UInt32 = 57414
    static let sharedDisplayName = "Smart M70D"

    // MARK: - Tizen LAN remote

    /// The M70 will not report which input is on screen (DDC fails, and the local
    /// Tizen status API has no source field). Deskbridge therefore *commands*
    /// absolute inputs over the LAN remote and treats `last-input` + the peer
    /// link as ownership state.
    static let tizenHost = "192.168.1.22"
    /// Personal Mac is on HDMI2. Absolute key; confirm once that the panel obeys it.
    static let tizenKeyPersonal = "KEY_HDMI2"
    /// Work Mac is on USB-C. Verified on this M70.
    static let tizenKeyWork = "KEY_PCMODE"
    /// Legacy cycle key, kept for `--toggle` diagnostics.
    static let tizenToggleKey = "KEY_HDMI"

    // MARK: - Peer link

    static let peerPort: UInt16 = 17832
    static let peerServiceType = "_deskbridge._tcp"

    /// HTTPS control surface for an old phone used as a stream deck.
    /// It runs only on the personal Mac, which is already the inbound side.
    static let controlPort: UInt16 = 17833
    static let controlServiceType = "_deskbridge-control._tcp"

    /// Which Mac accepts the connection. The personal Mac, because the work Mac is
    /// MDM-managed: its firewall runs stealth mode and silently drops inbound
    /// packets for anything not explicitly approved, which needs admin rights there.
    /// Outbound from the work Mac is unrestricted, so it dials instead.
    static let listeningSide: Side = .personal

    // MARK: - Timing

    /// How long a new connection has to be identified before it is abandoned.
    static let linkTimeout: TimeInterval = 10
    /// How long after reconnecting the display the input command is sent again.
    static let inputRepeatDelay: TimeInterval = 2
    /// How long to wait for the other Mac to confirm it let the monitor go.
    static let releaseTimeout: TimeInterval = 8
    /// How long to wait for the other Mac to open an app or change its window.
    static let appTimeout: TimeInterval = 12
    /// How often each Mac re-checks claimed ownership and corrects its display.
    static let pollInterval: TimeInterval = 10

    // MARK: - Local files

    /// The folder name predates the merge into Deskflow and is kept so pairing,
    /// keys and pins carry over. The environment override lets the build run its
    /// TLS self-test without touching the real files.
    static let supportDirectory: URL = {
        if let override = ProcessInfo.processInfo.environment["DESKFLOW_DESK_DIR"], !override.isEmpty {
            return URL(fileURLWithPath: override, isDirectory: true)
        }
        return FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent(".deskbridge", isDirectory: true)
    }()

    static var displayIDFile: URL { supportDirectory.appendingPathComponent("display-id") }
    static var roleFile: URL { supportDirectory.appendingPathComponent("role") }
    static var logFile: URL { supportDirectory.appendingPathComponent("deskbridge.log") }
    /// Where the user dragged each display. Keyed by `side:displayID`.
    static var arrangementFile: URL { supportDirectory.appendingPathComponent("arrangement.json") }
    /// This Mac's TLS certificate and private key. Mode 0600, never in the repo.
    static var peerIdentityFile: URL { supportDirectory.appendingPathComponent("peer-identity.pem") }
    /// The phone control page's certificate and private key. Mode 0600.
    static var controlIdentityFile: URL { supportDirectory.appendingPathComponent("control-identity.pem") }
    /// The certificate to install on the phone, so it trusts the page. Public.
    static var controlAuthorityFile: URL { supportDirectory.appendingPathComponent("Deskflow Phone Certificate.cer") }
    /// Optional `latitude,longitude,Name` for the weather on the phone page.
    static var weatherPlaceFile: URL { supportDirectory.appendingPathComponent("weather-place") }
    /// SHA-256 of the other Mac's certificate, saved on first connection.
    static var peerFingerprintFile: URL { supportDirectory.appendingPathComponent("peer-fingerprint") }
    /// 256-bit bearer secret used only to enroll a phone. The browser exchanges it
    /// for a Secure, HttpOnly cookie and then removes it from the address bar.
    static var controlTokenFile: URL { supportDirectory.appendingPathComponent("control-token") }

    // MARK: - Identity

    /// Host name fragment that marks the work Mac. Anything else is the personal
    /// Mac, which is also always the Deskflow client.
    static let workHostFragment = "AI-US-MAC-KT"

    /// This machine's side. `~/.deskbridge/role` wins if it exists, so a rename
    /// or a new work laptop never needs a rebuild.
    static let side: Side = {
        if let raw = try? String(contentsOf: roleFile, encoding: .utf8),
           let override = Side(rawValue: raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()) {
            return override
        }
        let host = (Host.current().localizedName ?? ProcessInfo.processInfo.hostName)
        return host.localizedCaseInsensitiveContains(workHostFragment) ? .work : .personal
    }()

}

/// Lets `deskflow-desk-control --personal` / `--work` drive the running helper, so a
/// switch can be triggered from a shell, a Shortcut, or anything else.
let switchNotification = Notification.Name("com.kabir.deskbridge.makePrimary")

func log(_ message: String) {
    let stamp = ISO8601DateFormatter().string(from: Date())
    let line = "\(stamp) [\(Config.side.rawValue)] \(message)\n"
    FileHandle.standardError.write(Data(line.utf8))
    try? FileManager.default.createDirectory(at: Config.supportDirectory, withIntermediateDirectories: true)
    if let handle = try? FileHandle(forWritingTo: Config.logFile) {
        handle.seekToEndOfFile()
        handle.write(Data(line.utf8))
        try? handle.close()
    } else {
        try? Data(line.utf8).write(to: Config.logFile)
    }
}
