import Foundation

/// Reads and sets which Mac the M70 is showing — entirely on the LAN.
///
/// Ownership is Deskbridge state (`~/.deskbridge/last-input`), kept in sync over
/// the peer link. The panel itself still will not report its input, so we do
/// not try to read it. Switching uses absolute Tizen remote keys instead of a
/// blind toggle: each side has a key that lands on that port regardless of
/// where the panel was.
///
/// - Work / USB-C → `KEY_PCMODE` (verified on this M70)
/// - Personal / HDMI2 → `KEY_HDMI2` (absolute select; confirm once on the panel)
enum MonitorInput {
    // MARK: - Claimed ownership

    private static var lastInputFile: URL {
        Config.supportDirectory.appendingPathComponent("last-input")
    }

    /// The side Deskbridge believes the panel is on. Survives restarts; both Macs
    /// keep this in sync over the peer link.
    static func claimed() -> Side? {
        guard let raw = try? String(contentsOf: lastInputFile, encoding: .utf8) else { return nil }
        return Side(rawValue: raw.trimmingCharacters(in: .whitespacesAndNewlines))
    }

    static func setClaimed(_ side: Side) {
        try? FileManager.default.createDirectory(at: Config.supportDirectory, withIntermediateDirectories: true)
        try? side.rawValue.write(to: lastInputFile, atomically: true, encoding: .utf8)
    }

    /// Adopt a claim announced by the other Mac (or clear nothing if it is nil).
    static func adoptClaim(_ side: Side?) {
        guard let side else { return }
        if claimed() != side {
            setClaimed(side)
            log("adopted panel claim \(side.inputSource) from the other Mac")
        }
    }

    /// Same as `claimed()` — kept so call sites that used to hit the cloud still read cleanly.
    static func read() -> Side? { claimed() }

    // MARK: - Select

    /// Point the panel at `side` with an absolute LAN key, then record the claim.
    ///
    /// - Parameter force: when true, always send the key even if we already claim
    ///   this side. Needed after a peer `take` — the other Mac may have updated the
    ///   claim before this Mac pressed anything.
    static func select(_ side: Side, force: Bool = false) async throws {
        if !force, claimed() == side {
            log("panel already claimed on \(side.inputSource)")
            return
        }

        try await TizenRemote.sendKey(side.tizenKey)
        setClaimed(side)
        log("panel set to \(side.inputSource) via \(side.tizenKey)")
    }
}

extension Side {
    /// Absolute Tizen remote key for this Mac's M70 port.
    var tizenKey: String {
        switch self {
        case .personal: return Config.tizenKeyPersonal
        case .work: return Config.tizenKeyWork
        }
    }
}

/// Local remote over the LAN. The M70 must have approved Deskbridge once (`--pair`).
enum TizenRemote {
    private final class TrustAll: NSObject, URLSessionDelegate {
        func urlSession(
            _ session: URLSession,
            didReceive challenge: URLAuthenticationChallenge,
            completionHandler: @escaping (URLSession.AuthChallengeDisposition, URLCredential?) -> Void
        ) {
            // The M70 serves a self-signed certificate on its remote-control port.
            if let trust = challenge.protectionSpace.serverTrust {
                completionHandler(.useCredential, URLCredential(trust: trust))
            } else {
                completionHandler(.performDefaultHandling, nil)
            }
        }
    }

    private static var tokenFile: URL { Config.supportDirectory.appendingPathComponent("tizen-token") }

    static var isPaired: Bool {
        (try? String(contentsOf: tokenFile, encoding: .utf8))?
            .trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false
    }

    /// Flip the panel to its other source (legacy; prefer `sendKey` with an absolute key).
    static func toggleSource() async throws {
        try await sendKey(Config.tizenToggleKey)
    }

    /// Send one remote key to the M70.
    static func sendKey(_ key: String) async throws {
        try await send(key, pairingWindow: 0)
    }

    /// One-time setup: connect and wait for the approval prompt on the monitor, then
    /// keep the token it hands back. Nothing is pressed.
    ///
    /// The M70 hangs up on an unapproved connection rather than holding it open, so
    /// this reconnects until the prompt is answered or the window runs out.
    static func pair() async throws {
        let deadline = Date().addingTimeInterval(90)
        var lastError: Error?
        while Date() < deadline {
            do {
                try await send(nil, pairingWindow: 25)
                if isPaired { return }
            } catch {
                lastError = error
            }
            try? await Task.sleep(nanoseconds: 2_000_000_000)
        }
        throw lastError ?? Failure("The monitor never approved the connection.")
    }

    /// - Parameter pairingWindow: how long to wait for the on-screen approval when no
    ///   token is saved yet. Zero gives up at once so a hotkey never stalls behind a
    ///   prompt nobody is looking at.
    private static func send(_ key: String?, pairingWindow: TimeInterval) async throws {
        guard isPaired || pairingWindow > 0 else {
            throw Failure("Not paired with the monitor yet. Choose Pair Monitor in the Desk Control menu.")
        }
        // Keep this name: the monitor's saved approval is tied to it.
        let name = Data("Deskbridge".utf8).base64EncodedString()
        var url = "wss://\(Config.tizenHost):8002/api/v2/channels/samsung.remote.control?name=\(name)"
        if let saved = try? String(contentsOf: tokenFile, encoding: .utf8).trimmingCharacters(in: .whitespacesAndNewlines),
           !saved.isEmpty {
            url += "&token=\(saved)"
        }
        guard let endpoint = URL(string: url) else { throw Failure("Bad Tizen URL.") }

        let delegate = TrustAll()
        let session = URLSession(configuration: .ephemeral, delegate: delegate, delegateQueue: nil)
        defer { session.invalidateAndCancel() }

        let socket = session.webSocketTask(with: endpoint)
        socket.resume()
        defer { socket.cancel(with: .normalClosure, reason: nil) }

        let hadToken = isPaired

        // The monitor sends a few frames; the one that matters is
        // ms.channel.connect. On first pairing it carries a token, and reusing that
        // token is what stops the "allow this device?" prompt appearing every time.
        var allowed = false
        let deadline = Date().addingTimeInterval(hadToken ? 6 : pairingWindow)
        while !allowed, Date() < deadline {
            guard case let .string(text) = try await socket.receive(),
                  let payload = try? JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any],
                  payload["event"] as? String == "ms.channel.connect"
            else { continue }

            if let token = newToken(in: payload) {
                try? FileManager.default.createDirectory(at: Config.supportDirectory, withIntermediateDirectories: true)
                try? token.write(to: tokenFile, atomically: true, encoding: .utf8)
                allowed = true
            } else if hadToken {
                allowed = true
            }
        }
        guard allowed else {
            throw Failure("The monitor did not accept the connection. Approve the prompt on the monitor.")
        }
        guard let key else { return }

        let command: [String: Any] = [
            "method": "ms.remote.control",
            "params": [
                "Cmd": "Click",
                "DataOfCmd": key,
                "Option": "false",
                "TypeOfRemote": "SendRemoteKey"
            ]
        ]
        let body = try JSONSerialization.data(withJSONObject: command)
        try await socket.send(.string(String(decoding: body, as: UTF8.self)))
        // The panel needs a moment to act on the key before the socket closes.
        try? await Task.sleep(nanoseconds: 800_000_000)
    }

    private static func newToken(in payload: [String: Any]) -> String? {
        guard let data = payload["data"] as? [String: Any] else { return nil }
        if let token = data["token"] as? String { return token }
        for client in data["clients"] as? [[String: Any]] ?? [] {
            if let token = (client["attributes"] as? [String: Any])?["token"] as? String { return token }
        }
        return nil
    }
}
