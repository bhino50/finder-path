import Combine
import Foundation

struct RemoteServer: Equatable {
    let name: String
    let target: String
}

enum RemoteServers {
    // Parses the user's curated server list (stored as plain text in preferences).
    // One server per line, in the form `Name = ssh-target`, for example:
    //   Dev Server = dev.example.com
    // The target can be a ~/.ssh/config alias or a `user@host` string. A line with
    // no `=` is used as both the display name and the target. Pasted commands like
    // `ssh user@host` are normalized to `user@host`. Blank lines and lines starting
    // with `#` are ignored.
    static func parse(_ text: String) -> [RemoteServer] {
        var servers: [RemoteServer] = []

        for rawLine in text.split(whereSeparator: \.isNewline) {
            let line = rawLine.trimmingCharacters(in: .whitespaces)
            guard !line.isEmpty, !line.hasPrefix("#") else { continue }

            guard let separatorIndex = line.firstIndex(of: "=") else {
                let target = normalizedTarget(line)
                guard !target.isEmpty, isValidTarget(target) else { continue }
                servers.append(RemoteServer(name: target, target: target))
                continue
            }

            let name = line[..<separatorIndex].trimmingCharacters(in: .whitespaces)
            let target = normalizedTarget(String(line[line.index(after: separatorIndex)...]))
            guard !target.isEmpty, isValidTarget(target) else { continue }

            servers.append(RemoteServer(name: name.isEmpty ? target : name, target: target))
        }

        return servers
    }

    static func serialize(_ servers: [RemoteServer]) -> String {
        servers.compactMap { server in
            let target = normalizedTarget(server.target)
            guard !target.isEmpty, isValidTarget(target) else { return nil }

            let name = sanitizedName(server.name)
            return "\(name.isEmpty ? target : name) = \(target)"
        }.joined(separator: "\n")
    }

    /// The storage format is line-oriented `Name = target` text, so a display
    /// name is not free-form. An unsanitized name containing the separator, a
    /// newline, or a leading comment marker did not survive the round trip:
    /// `parse` splits on the FIRST '=', so "Dev = Prod" produced a line whose
    /// target failed validation and the server the user had just added
    /// silently vanished — or, with a newline, came back as a second phantom
    /// entry pointing at a different host.
    static func sanitizedName(_ rawName: String) -> String {
        var name = rawName
            .split(whereSeparator: \.isNewline)
            .joined(separator: " ")
            .replacingOccurrences(of: "=", with: "-")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        // A leading '#' would make `parse` treat the whole line as a comment.
        // Markers can hide behind whitespace ("# # Dev"), so keep stripping
        // until neither leads. An empty result falls back to the target.
        while name.hasPrefix("#") {
            name = String(name.dropFirst()).trimmingCharacters(in: .whitespacesAndNewlines)
        }
        return name
    }

    // Saved SSH targets are limited to hostname / user@host / ssh-config alias
    // shapes so an entry can never smuggle whitespace, shell syntax, or ssh
    // option flags into the connect command.
    private static let validTargetPattern = "^[A-Za-z0-9._@:-]+$"
    private static let alphanumericPattern = "[A-Za-z0-9]"

    static func isValidTarget(_ target: String) -> Bool {
        let atSignCount = target.reduce(into: 0) { count, character in
            if character == "@" { count += 1 }
        }

        return !target.isEmpty
            && !target.hasPrefix("-")
            && !target.hasPrefix("@")
            && !target.hasSuffix("@")
            && atSignCount <= 1
            && target.range(of: validTargetPattern, options: .regularExpression) != nil
            && target.range(of: alphanumericPattern, options: .regularExpression) != nil
    }

    static func normalizedTarget(_ rawTarget: String) -> String {
        let trimmedTarget = rawTarget.trimmingCharacters(in: .whitespacesAndNewlines)
        let parts = trimmedTarget.split(whereSeparator: { $0 == " " || $0 == "\t" })

        guard parts.first?.lowercased() == "ssh" else {
            return strippedMatchingQuotes(trimmedTarget)
        }

        let argumentParts = Array(parts.dropFirst())
        let hostParts = argumentParts.first == "--" ? Array(argumentParts.dropFirst()) : argumentParts

        guard hostParts.count == 1 else {
            return trimmedTarget
        }

        return strippedMatchingQuotes(String(hostParts[0]))
    }

    static func connectionTarget(_ rawTarget: String, userOverride: String) -> String? {
        let target = normalizedTarget(rawTarget)
        guard isValidTarget(target) else { return nil }
        let user = userOverride.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !user.isEmpty else { return target }
        guard let hostname = target.split(separator: "@").last else { return nil }
        let result = "\(user)@\(hostname)"
        return isValidTarget(result) ? result : nil
    }

    private static func strippedMatchingQuotes(_ value: String) -> String {
        guard value.count >= 2,
              let first = value.first,
              let last = value.last,
              first == last,
              first == "\"" || first == "'" else {
            return value
        }

        return String(value.dropFirst().dropLast())
    }
}

nonisolated struct TailscaleDevice: Identifiable, Hashable, Sendable {
    let name: String
    let address: String
    let os: String
    let online: Bool

    var id: String { address.isEmpty ? name : address }
    var isLinux: Bool { os.lowercased() == "linux" }
}

/// Resolve the selection against the rows currently displayed. Keeping a second
/// cached target can connect to an old hostname after a Tailscale refresh, or to
/// a device that the user has hidden with the platform filter.
enum RemoteConnectionSelection {
    static func target(
        for selection: String?,
        servers: [RemoteServer],
        visibleDevices: [TailscaleDevice]
    ) -> String? {
        guard let selection else { return nil }
        if selection.hasPrefix("srv:"),
           let index = Int(selection.dropFirst(4)),
           servers.indices.contains(index) {
            return servers[index].target
        }
        if selection.hasPrefix("ts:"),
           let device = visibleDevices.first(where: { $0.id == String(selection.dropFirst(3)) }) {
            // Peer display names can contain spaces. Use the address if the
            // label is unusable as an SSH hostname.
            if !device.name.contains("@"), RemoteServers.isValidTarget(device.name) {
                return device.name
            }
            return RemoteServers.isValidTarget(device.address) ? device.address : nil
        }
        return nil
    }
}

/// Counts presentations of the Connect to Server window. Its controller is
/// created once and reused for the app's lifetime, and SwiftUI does not re-run
/// onAppear when that window is ordered back in, so reopening it days later
/// kept showing the first launch's Tailscale state. The view keys its refresh
/// on `generation` instead. Zero means the hosting view is installed but the
/// window has not been shown yet.
@MainActor
final class RemoteConnectionPresentation: ObservableObject {
    @Published private(set) var generation: UInt64 = 0

    var hasBeenPresented: Bool { generation > 0 }

    func markPresented() {
        generation &+= 1
    }
}

nonisolated enum TailscaleFailure: Equatable, Sendable {
    case executableNotFound
    case timedOut(command: String)
    case commandFailed(command: String, exitStatus: Int32, detail: String?)
    case launchFailed(command: String, detail: String)
    case malformedStatus
    case outputLimitExceeded(command: String)

    var userMessage: String {
        switch self {
        case .executableNotFound:
            return "Tailscale CLI was not found."
        case .timedOut(let command):
            let hint = command.hasSuffix(" up")
                ? " If this node needs to sign in again, open the Tailscale app."
                : ""
            return "\(command) timed out.\(hint)"
        case .commandFailed(let command, let exitStatus, let detail):
            let prefix = "\(command) failed with exit status \(exitStatus)."
            guard let detail, !detail.isEmpty else { return prefix }
            return "\(prefix) \(detail)"
        case .launchFailed(let command, let detail):
            return "Could not run \(command): \(detail)"
        case .malformedStatus:
            return "Tailscale returned malformed status JSON."
        case .outputLimitExceeded(let command):
            return "\(command) returned more data than FinderPath can safely process."
        }
    }
}

nonisolated enum TailscaleCommandOutcome: Equatable, Sendable {
    case success
    case failure(TailscaleFailure)
}

nonisolated struct TailscaleStatus: Equatable, Sendable {
    enum Backend: String, Sendable {
        case running = "Running"
        case stopped = "Stopped"
        case starting = "Starting"
        case needsLogin = "NeedsLogin"
        case needsMachineAuth = "NeedsMachineAuth"
        case inUseOtherUser = "InUseOtherUser"
        case noState = "NoState"
        case unavailable

        var canToggleVPN: Bool { self == .running || self == .stopped }
    }

    let backend: Backend
    let selfAddress: String?
    let devices: [TailscaleDevice]
    let failure: TailscaleFailure?

    static let unavailable = TailscaleStatus(
        backend: .unavailable,
        selfAddress: nil,
        devices: [],
        failure: nil
    )

    static func failed(_ failure: TailscaleFailure) -> TailscaleStatus {
        TailscaleStatus(
            backend: .unavailable,
            selfAddress: nil,
            devices: [],
            failure: failure
        )
    }

    var isRunning: Bool { backend == .running }
}

nonisolated enum TailscaleBridge {
    static let appExecutablePath = "/Applications/Tailscale.app/Contents/MacOS/Tailscale"
    static let statusCommand = "tailscale status --json"

    // How long a fetched status stays fresh. Reopening the Connect to Server
    // window within this interval reuses the cached result instead of
    // respawning the tailscale CLI.
    private static let statusCacheMaxAge: TimeInterval = 8
    private static let statusProcessLimits = BoundedProcessRunner.Limits(
        timeout: 10,
        terminationGrace: 1,
        maximumStandardOutputBytes: 2 * 1_024 * 1_024,
        maximumStandardErrorBytes: 64 * 1_024
    )
    private static let commandProcessLimits = BoundedProcessRunner.Limits(
        timeout: 20,
        terminationGrace: 1,
        maximumStandardOutputBytes: 64 * 1_024,
        maximumStandardErrorBytes: 64 * 1_024
    )

    private static let statusCache = TailscaleStatusCache {
        await TailscaleBridge.fetchStatus()
    }

    /// Discovery must be bounded too: a PATH entry on a disconnected volume
    /// can stall before the CLI's own process timeout ever starts. Reuse the
    /// launcher's time-limited subprocess and regular-file validation.
    static func executablePath(
        command: String = "tailscale",
        fallbackPaths: [String] = [appExecutablePath]
    ) async -> String? {
        await AgentLauncher.checkAvailability(
            for: command,
            defaultExecutable: "tailscale",
            fallbackPaths: fallbackPaths
        ).resolvedPath
    }

    // Async API for UI code. The blocking CLI work runs on a background
    // thread, and recent results are cached so the Connect to Server window
    // paints immediately. Pass forceRefresh for the manual refresh control.
    static func status(forceRefresh: Bool = false) async -> TailscaleStatus {
        await statusCache.status(forceRefresh: forceRefresh, maxAge: statusCacheMaxAge)
    }

    static func up() async -> TailscaleCommandOutcome {
        await runCommand(arguments: ["up"])
    }

    static func down() async -> TailscaleCommandOutcome {
        await runCommand(arguments: ["down"])
    }

    fileprivate static func fetchStatus() async -> TailscaleStatus {
        guard let path = await executablePath() else {
            return .failed(.executableNotFound)
        }

        let outcome = await Task.detached(priority: .userInitiated) {
            BoundedProcessRunner.run(
                executable: path,
                arguments: ["status", "--json"],
                limits: statusProcessLimits
            )
        }.value
        return status(from: outcome, command: statusCommand)
    }

    /// Converts the process layer's fully typed result into user-visible
    /// Tailscale state. Keeping this boundary pure makes every failure and
    /// output-cap path deterministic rather than requiring a locally installed
    /// and authenticated Tailscale daemon in the test suite.
    static func status(
        from outcome: BoundedProcessRunner.Outcome,
        command: String = statusCommand
    ) -> TailscaleStatus {
        let output: BoundedProcessRunner.CapturedOutput
        switch outcome {
        case .executableNotFound:
            return .failed(.executableNotFound)
        case .launchFailed(let message):
            return .failed(.launchFailed(command: command, detail: message))
        case .timedOut:
            return .failed(.timedOut(command: command))
        case .exited(let status, let captured):
            guard status == 0 else {
                return .failed(.commandFailed(
                    command: command,
                    exitStatus: status,
                    detail: commandDetail(from: captured)
                ))
            }
            output = captured
        }

        guard !output.standardOutputWasTruncated else {
            return .failed(.outputLimitExceeded(command: command))
        }
        return decodeStatus(output.standardOutput)
    }

    /// Decodes only the documented fields FinderPath consumes and supplies
    /// stable defaults for optional peer metadata. A missing BackendState is a
    /// malformed response because the UI cannot safely infer daemon state.
    static func decodeStatus(_ data: Data) -> TailscaleStatus {
        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let backendState = json["BackendState"] as? String else {
            return .failed(.malformedStatus)
        }

        let backend = TailscaleStatus.Backend(rawValue: backendState) ?? .unavailable

        let selfNode = json["Self"] as? [String: Any]
        let selfAddress = (selfNode?["TailscaleIPs"] as? [String])?.first

        var devices: [TailscaleDevice] = []
        if let peers = json["Peer"] as? [String: [String: Any]] {
            for peer in peers.values {
                // Prefer the MagicDNS short name (first label of DNSName): it resolves over
                // the tailnet and matches ~/.ssh/config aliases, so `ssh <name>` uses the
                // right user/key. The raw HostName can be uppercased or differ from the
                // alias, so it often resolves to neither.
                let shortName = (peer["DNSName"] as? String)
                    .flatMap { $0.split(separator: ".").first }
                    .map(String.init)
                let address = (peer["TailscaleIPs"] as? [String])?.first ?? ""
                let hostName = peer["HostName"] as? String
                let name = shortName ?? (hostName?.isEmpty == false ? hostName : nil) ?? address
                let os = (peer["OS"] as? String) ?? ""
                let online = (peer["Online"] as? Bool) ?? false
                devices.append(TailscaleDevice(name: name, address: address, os: os, online: online))
            }
        }

        devices.sort { lhs, rhs in
            if lhs.online != rhs.online { return lhs.online && !rhs.online }
            return lhs.name.localizedCaseInsensitiveCompare(rhs.name) == .orderedAscending
        }

        return TailscaleStatus(
            backend: backend,
            selfAddress: selfAddress,
            devices: devices,
            failure: nil
        )
    }

    // Both executable discovery and the command run have bounded workers;
    // neither performs potentially stalled filesystem work on the caller.
    private static func runCommand(arguments: [String]) async -> TailscaleCommandOutcome {
        guard let path = await executablePath() else {
            return .failure(.executableNotFound)
        }

        let command = "tailscale \(arguments.joined(separator: " "))"
        let outcome = await Task.detached(priority: .userInitiated) {
            BoundedProcessRunner.run(
                executable: path,
                arguments: arguments,
                limits: commandProcessLimits
            )
        }.value
        return commandOutcome(from: outcome, command: command)
    }

    static func commandOutcome(
        from outcome: BoundedProcessRunner.Outcome,
        command: String
    ) -> TailscaleCommandOutcome {
        switch outcome {
        case .executableNotFound:
            return .failure(.executableNotFound)
        case .launchFailed(let message):
            return .failure(.launchFailed(command: command, detail: message))
        case .timedOut:
            return .failure(.timedOut(command: command))
        case .exited(let status, let output):
            guard status == 0 else {
                return .failure(.commandFailed(
                    command: command,
                    exitStatus: status,
                    detail: commandDetail(from: output)
                ))
            }
            return .success
        }
    }

    private static func commandDetail(
        from output: BoundedProcessRunner.CapturedOutput
    ) -> String? {
        let source: Data
        let sourceWasTruncated: Bool
        if !output.standardError.isEmpty {
            source = output.standardError
            sourceWasTruncated = output.standardErrorWasTruncated
        } else {
            source = output.standardOutput
            sourceWasTruncated = output.standardOutputWasTruncated
        }

        guard var text = String(data: source, encoding: .utf8)?
            .trimmingCharacters(in: .whitespacesAndNewlines),
              !text.isEmpty else {
            return nil
        }

        let maximumCharacters = 500
        let shortened = text.count > maximumCharacters || sourceWasTruncated
        text = String(text.prefix(maximumCharacters))
        return shortened ? text + "…" : text
    }
}

// Serializes Tailscale status fetches and briefly caches the latest result so
// repeated lookups within a few seconds do not respawn the CLI. A forced
// refresh supersedes every older request: callers awaiting an older result are
// redirected to the newest generation so stale UI tasks cannot overwrite a
// manually refreshed status after it appears.
actor TailscaleStatusCache {
    typealias Fetcher = @Sendable () async -> TailscaleStatus

    private struct InFlightRequest {
        let generation: UInt64
        let task: Task<TailscaleStatus, Never>
    }

    private let fetcher: Fetcher
    private var cachedStatus: TailscaleStatus?
    private var fetchedAt = Date.distantPast
    private var generation: UInt64 = 0
    private var inFlightRequest: InFlightRequest?

    init(fetcher: @escaping Fetcher) {
        self.fetcher = fetcher
    }

    func status(forceRefresh: Bool, maxAge: TimeInterval) async -> TailscaleStatus {
        if !forceRefresh, let request = inFlightRequest {
            let status = await request.task.value
            return await resolve(status, for: request.generation)
        }

        if !forceRefresh,
           let cachedStatus,
           Date().timeIntervalSince(fetchedAt) < maxAge {
            return cachedStatus
        }

        generation &+= 1
        let requestGeneration = generation
        let fetcher = self.fetcher
        let task = Task.detached(priority: .userInitiated) {
            await fetcher()
        }
        inFlightRequest = InFlightRequest(generation: requestGeneration, task: task)

        let fresh = await task.value
        return await resolve(fresh, for: requestGeneration)
    }

    private func resolve(
        _ status: TailscaleStatus,
        for requestGeneration: UInt64
    ) async -> TailscaleStatus {
        guard requestGeneration == generation else {
            if let newestRequest = inFlightRequest {
                let newestStatus = await newestRequest.task.value
                return await resolve(newestStatus, for: newestRequest.generation)
            }
            // The newer generation already committed while this task was
            // resuming on the actor. Never leak the obsolete result back out.
            return cachedStatus ?? status
        }

        cachedStatus = status
        fetchedAt = Date()
        if inFlightRequest?.generation == requestGeneration {
            inFlightRequest = nil
        }
        return status
    }
}

nonisolated enum ShellCommand {
    static func argument(_ value: String, quoteStyle: String = "single") -> String {
        switch quoteStyle {
        case "double":
            // Interactive zsh/bash expand history inside double quotes. A
            // backslash is not portable here, so preserve the literal filename
            // with the existing single-quote encoder when it contains a bang.
            if value.unicodeScalars.contains("!") { return argument(value) }
            let escaped = value
                .replacingOccurrences(of: "\\", with: "\\\\", options: .literal)
                .replacingOccurrences(of: "\"", with: "\\\"", options: .literal)
                .replacingOccurrences(of: "$", with: "\\$", options: .literal)
                .replacingOccurrences(of: "`", with: "\\`", options: .literal)

            return "\"\(escaped)\""
        default:
            return "'\(value.replacingOccurrences(of: "'", with: "'\\''", options: .literal))'"
        }
    }

    /// Quotes text typed into whatever login shell the user runs, so sh,
    /// bash, zsh, fish, and tcsh all read back the same value. Ordinary
    /// characters go inside single quotes. The three that one of those shells
    /// still treats specially there (`'`, fish's `\`, and tcsh's history `!`)
    /// are backslash-escaped outside the quotes, where all of them read `\x`
    /// as a literal x. Scalars, not Characters, are scanned so a combining
    /// mark cannot hide a quote. tcsh still rejects a newline inside quotes.
    static func portableArgument(_ value: String) -> String {
        guard !value.isEmpty else { return "''" }
        var quoted = ""
        var run = String.UnicodeScalarView()
        func closeRun() {
            guard !run.isEmpty else { return }
            quoted += "'\(String(run))'"
            run = String.UnicodeScalarView()
        }
        for scalar in value.unicodeScalars {
            switch scalar {
            case "'", "\\", "!":
                closeRun()
                quoted += "\\\(scalar)"
            default:
                run.append(scalar)
            }
        }
        closeRun()
        return quoted
    }
}
