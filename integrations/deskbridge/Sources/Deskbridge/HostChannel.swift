import Foundation

/// What Deskflow shows in its Desk Control menu.
struct HostStatus: Codable, Equatable, Sendable {
    var side: String
    var panel: String?
    var linked: Bool
    var display: String
    var paired: Bool
    var busy: Bool
    var activity: String?
    var problem: String?
    /// Contains the phone enrollment secret. It only travels over the private pipe.
    var phoneURL: String?
}

/// The pipe to the Deskflow app that started this process: one `status {json}`
/// line out per change, one command word per line in.
@MainActor
final class HostChannel {
    private var last: HostStatus?

    func publish(_ status: HostStatus) {
        guard status != last, let json = try? JSONEncoder().encode(status) else { return }
        last = status
        var line = Data("status ".utf8)
        line.append(json)
        line.append(0x0A)
        try? FileHandle.standardOutput.write(contentsOf: line)
    }

    /// `onClose` runs when standard input ends, which means Deskflow is gone.
    nonisolated func listen(
        onCommand: @escaping @Sendable (String) -> Void,
        onClose: @escaping @Sendable () -> Void
    ) {
        Thread.detachNewThread {
            while let line = readLine(strippingNewline: true) {
                onCommand(line)
            }
            onClose()
        }
    }
}
