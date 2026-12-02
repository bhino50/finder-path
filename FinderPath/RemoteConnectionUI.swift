import SwiftUI
import AppKit

@MainActor
final class RemoteConnectionWindowController: NSWindowController {
    private let presentation: RemoteConnectionPresentation

    init() {
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 460, height: 580),
            styleMask: [.titled, .closable, .miniaturizable, .resizable],
            backing: .buffered,
            defer: false
        )

        let presentation = RemoteConnectionPresentation()
        window.title = "Connect to Server"
        window.isReleasedWhenClosed = false
        window.contentViewController = NSHostingController(
            rootView: RemoteConnectionView(presentation: presentation)
        )
        window.contentMinSize = NSSize(width: 420, height: 400)
        window.setContentSize(NSSize(width: 460, height: 580))
        window.center()

        self.presentation = presentation
        super.init(window: window)
    }

    required init?(coder: NSCoder) {
        nil
    }

    func presentOnActiveScreen() {
        // Bump before showing so the view refreshes Tailscale status on every
        // open, not only the first one; the status cache absorbs quick reopens.
        presentation.markPresented()
        WindowPresentation.present(self)
    }
}

struct RemoteConnectionView: View {
    @ObservedObject var presentation: RemoteConnectionPresentation

    @AppStorage(FinderPathPreferences.remoteServersKey) private var remoteServersText = ""
    @AppStorage(FinderPathPreferences.remoteConnectionTerminalKey) private var remoteConnectionTerminal = "ghostty"
    // Persisted, not @State: this view is rebuilt on every launch, so a
    // transient toggle silently re-hid every non-Linux device after each
    // restart — and FinderPath launches at login.
    @AppStorage(FinderPathPreferences.showAllTailscaleDevicesKey) private var showAllDevices = true

    @State private var selection: String?
    @State private var user = ""
    @State private var tailscale = TailscaleStatus.unavailable
    @State private var isLoadingTailscale = false
    @State private var isTogglingVPN = false
    @State private var tailscaleRefreshGeneration: UInt64 = 0
    @State private var isConfirmingVPNDisconnect = false
    @State private var isAddingServer = false
    @State private var newServerName = ""
    @State private var newServerTarget = ""
    @State private var addServerError: String?
    @State private var errorMessage: String?

    private var servers: [RemoteServer] {
        RemoteServers.parse(remoteServersText)
    }

    private var visibleDevices: [TailscaleDevice] {
        tailscale.devices.filter { device in
            guard !device.address.isEmpty else { return false }
            return showAllDevices || device.isLinux
        }
    }

    private var selectedServerIndex: Int? {
        guard let selection, selection.hasPrefix("srv:") else { return nil }
        guard let index = Int(selection.dropFirst(4)), servers.indices.contains(index) else { return nil }
        return index
    }

    private var selectedTarget: String? {
        RemoteConnectionSelection.target(
            for: selection,
            servers: servers,
            visibleDevices: visibleDevices
        )
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            tailscaleHeader

            Divider()

            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    deviceSection
                    serverSection
                }
                .padding(.vertical, 2)
            }
            .frame(maxHeight: .infinity)

            Divider()

            footer
        }
        .padding(20)
        .frame(minWidth: 420, minHeight: 400)
        .task(id: presentation.generation) {
            // The hosting view appears as soon as the controller installs it,
            // before the window is shown; the first presentation does the
            // initial load, so skip that install-time appearance.
            guard presentation.hasBeenPresented else { return }
            await refreshTailscale()
        }
        .onChange(of: showAllDevices) { _ in
            if selectedTarget == nil { selectRow(nil) }
        }
        .onChange(of: remoteServersText) { _ in
            // Saved rows use list indices. A changed list must not silently
            // retarget a selection to whichever server now occupies that index.
            if selection?.hasPrefix("srv:") == true { selectRow(nil) }
        }
        .alert("Connection problem", isPresented: Binding(
            get: { errorMessage != nil },
            set: { if !$0 { errorMessage = nil } }
        )) {
            Button("OK", role: .cancel) { errorMessage = nil }
        } message: {
            Text(errorMessage ?? "")
        }
        .confirmationDialog(
            "Disconnect Tailscale?",
            isPresented: $isConfirmingVPNDisconnect,
            titleVisibility: .visible
        ) {
            Button("Disconnect", role: .destructive) { setVPNEnabled(false) }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("FinderPath will run `tailscale down`, which disconnects this Mac from your tailnet.")
        }
        .sheet(isPresented: $isAddingServer) { addServerSheet }
    }

    private var tailscaleHeader: some View {
        HStack(spacing: 10) {
            Image(systemName: "shield.lefthalf.filled")
                .font(.title3)
                .foregroundStyle(tailscale.isRunning ? Color.green : Color.secondary)

            VStack(alignment: .leading, spacing: 1) {
                Text("Tailscale").font(.headline)
                Text(tailscaleStatusText).font(.caption).foregroundStyle(.secondary)
            }

            Spacer()

            if isLoadingTailscale && tailscale.backend == .unavailable {
                // First load: the window paints right away while the CLI check
                // runs in the background.
                ProgressView()
                    .controlSize(.small)
            } else if tailscale.backend == .unavailable {
                Text(tailscaleUnavailableBadgeText).font(.caption).foregroundStyle(.secondary)
            } else if tailscale.backend.canToggleVPN {
                Button(tailscale.isRunning ? "Disconnect" : "Connect") {
                    if tailscale.isRunning {
                        isConfirmingVPNDisconnect = true
                    } else {
                        setVPNEnabled(true)
                    }
                }
                    .disabled(isTogglingVPN || isLoadingTailscale)
            }
        }
    }

    private var tailscaleStatusText: String {
        switch tailscale.backend {
        case .running:
            return tailscale.selfAddress.map { "Connected · \($0)" } ?? "Connected"
        case .stopped:
            return "Disconnected"
        case .starting:
            return "Connecting…"
        case .noState:
            return "Waiting for Tailscale"
        case .needsLogin:
            return "Needs login — open the Tailscale app"
        case .needsMachineAuth:
            return "Waiting for a tailnet administrator to approve this Mac"
        case .inUseOtherUser:
            return "Tailscale is in use by another user"
        case .unavailable:
            if isLoadingTailscale { return "Checking Tailscale status…" }
            guard let failure = tailscale.failure else { return "Tailscale status unavailable" }
            switch failure {
            case .executableNotFound:
                return "Tailscale CLI not found"
            case .timedOut:
                return "Tailscale status check timed out"
            case .commandFailed(_, let exitStatus, _):
                return "Tailscale status command failed (exit \(exitStatus))"
            case .launchFailed:
                return "FinderPath could not launch Tailscale"
            case .malformedStatus:
                return "Tailscale returned invalid status data"
            case .outputLimitExceeded:
                return "Tailscale status response was too large"
            }
        }
    }

    private var tailscaleUnavailableBadgeText: String {
        switch tailscale.failure {
        case .executableNotFound:
            return "Not installed"
        case .timedOut:
            return "Timed out"
        case .commandFailed:
            return "Command failed"
        case .launchFailed:
            return "Launch failed"
        case .malformedStatus:
            return "Invalid response"
        case .outputLimitExceeded:
            return "Response too large"
        case nil:
            return "Unavailable"
        }
    }

    private var deviceSection: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text("Tailscale Devices").font(.subheadline.weight(.semibold))
                Spacer()
                Toggle("Show all", isOn: $showAllDevices)
                    .toggleStyle(.checkbox)
                    .font(.caption)
                Button {
                    Task { await refreshTailscale(forceRefresh: true) }
                } label: {
                    Image(systemName: "arrow.clockwise")
                }
                .buttonStyle(.borderless)
                .accessibilityLabel("Refresh Tailscale devices")
                .help("Refresh Tailscale devices")
                .disabled(isLoadingTailscale)
            }

            if visibleDevices.isEmpty {
                Text(deviceEmptyText).font(.caption).foregroundStyle(.secondary)
            } else {
                ForEach(visibleDevices) { device in
                    connectionRow(
                        id: "ts:\(device.id)",
                        title: device.name,
                        subtitle: [device.address, device.os].filter { !$0.isEmpty && $0 != device.name }
                            .joined(separator: " · "),
                        online: device.online
                    )
                }
            }
        }
    }

    private var deviceEmptyText: String {
        if isLoadingTailscale { return "Loading devices…" }
        if let failure = tailscale.failure { return failure.userMessage }
        if tailscale.backend == .unavailable { return "Tailscale status is unavailable." }
        return showAllDevices ? "No devices found." : "No Linux devices found. Enable \"Show all\" to see every device."
    }

    private var serverSection: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text("My Servers").font(.subheadline.weight(.semibold))
                Spacer()
                Button { beginAddServer() } label: { Image(systemName: "plus") }
                    .buttonStyle(.borderless)
                    .accessibilityLabel("Add server")
                    .help("Add server")
                Button { removeSelectedServer() } label: { Image(systemName: "minus") }
                    .buttonStyle(.borderless)
                    .accessibilityLabel("Remove selected server")
                    .help("Remove selected server")
                    .disabled(selectedServerIndex == nil)
            }

            if servers.isEmpty {
                Text("No servers yet. Click + to add one (e.g. Dev Server = dev.example.com).")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            } else {
                ForEach(Array(servers.enumerated()), id: \.offset) { index, server in
                    connectionRow(
                        id: "srv:\(index)",
                        title: server.name,
                        subtitle: server.target,
                        online: nil
                    )
                }
            }
        }
    }

    private func connectionRow(id: String, title: String, subtitle: String, online: Bool?) -> some View {
        Button {
            selectRow(id)
        } label: {
            HStack(spacing: 8) {
                if let online {
                    Circle()
                        .fill(online ? Color.green : Color.secondary.opacity(0.4))
                        .frame(width: 8, height: 8)
                        .accessibilityHidden(true)
                } else {
                    Image(systemName: "server.rack")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .frame(width: 8)
                        .accessibilityHidden(true)
                }

                VStack(alignment: .leading, spacing: 1) {
                    Text(title).font(.body)
                    if !subtitle.isEmpty {
                        Text(subtitle).font(.caption).foregroundStyle(.secondary)
                    }
                }

                Spacer()
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .padding(.vertical, 5)
        .padding(.horizontal, 8)
        .background(
            RoundedRectangle(cornerRadius: 6)
                .fill(selection == id ? Color.accentColor.opacity(0.18) : Color.clear)
        )
        .onTapGesture(count: 2) {
            selectRow(id)
            connect()
        }
        .accessibilityLabel(title)
        .accessibilityValue(accessibilityValue(subtitle: subtitle, online: online))
        .accessibilityHint("Select this server, then use Connect. Double-click to connect immediately.")
        // Selection was conveyed only by an 18%-opacity tint, which assistive
        // technology cannot see — yet Connect is gated on it.
        .accessibilityAddTraits(selection == id ? [.isSelected] : [])
    }

    private var footer: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("User").frame(width: 48, alignment: .leading)
                TextField(defaultSSHUser ?? "optional (e.g. admin)", text: $user)
                    .textFieldStyle(.roundedBorder)
                    .accessibilityLabel("SSH user")
                    .help("Enter a user for this connection, or leave it blank to use the server default.")
            }

            HStack {
                Text("Open in").frame(width: 48, alignment: .leading)
                Picker("Terminal", selection: $remoteConnectionTerminal) {
                    Text("Ghostty").tag("ghostty")
                    Text("macOS Terminal").tag("terminal")
                }
                .pickerStyle(.segmented)
                .labelsHidden()
            }

            HStack {
                Spacer()
                Button("Connect") { connect() }
                    .keyboardShortcut(.defaultAction)
                    .disabled(selectedTarget == nil)
            }
        }
    }

    private func accessibilityValue(subtitle: String, online: Bool?) -> String {
        guard let online else { return subtitle }
        let status = online ? "Online" : "Offline"
        return subtitle.isEmpty ? status : "\(status), \(subtitle)"
    }

    private var defaultSSHUser: String? {
        guard let selectedTarget, let at = selectedTarget.firstIndex(of: "@") else { return nil }
        return String(selectedTarget[..<at])
    }

    private func selectRow(_ id: String?) {
        if let selection, selection != id { user = "" }
        selection = id
    }

    private var addServerSheet: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Add Server").font(.headline)
            TextField("Name (e.g. Dev Server)", text: $newServerName)
                .textFieldStyle(.roundedBorder)
            TextField("SSH target (e.g. dev.example.com or user@host)", text: $newServerTarget)
                .textFieldStyle(.roundedBorder)
            if let addServerError {
                Text(addServerError)
                    .font(.caption)
                    .foregroundStyle(.red)
            }
            HStack {
                Spacer()
                // `role: .cancel` plus the shortcut is what binds Escape to the
                // sheet; without a cancel action the sheet was mouse-only.
                Button("Cancel", role: .cancel) { isAddingServer = false }
                    .keyboardShortcut(.cancelAction)
                Button("Add") { commitAddServer() }
                    .keyboardShortcut(.defaultAction)
                    .disabled(newServerTarget.trimmingCharacters(in: .whitespaces).isEmpty)
            }
        }
        .padding(20)
        .frame(width: 360)
    }

    private func beginAddServer() {
        newServerName = ""
        newServerTarget = ""
        addServerError = nil
        isAddingServer = true
    }

    private func commitAddServer() {
        let name = newServerName.trimmingCharacters(in: .whitespaces)
        let target = RemoteServers.normalizedTarget(newServerTarget)
        guard !target.isEmpty else { return }

        guard RemoteServers.isValidTarget(target) else {
            addServerError = "Enter just a host, alias, or user@host. Only letters, digits, and . _ @ : - are allowed."
            return
        }

        addServerError = nil
        var current = servers
        current.append(RemoteServer(name: name.isEmpty ? target : name, target: target))
        remoteServersText = RemoteServers.serialize(current)
        isAddingServer = false
    }

    private func removeSelectedServer() {
        guard let index = selectedServerIndex else { return }

        var current = servers
        guard current.indices.contains(index) else { return }
        current.remove(at: index)
        remoteServersText = RemoteServers.serialize(current)
        selectRow(nil)
    }

    private func connect() {
        guard let selectedTarget, !selectedTarget.isEmpty else { return }

        guard let host = RemoteServers.connectionTarget(selectedTarget, userOverride: user) else {
            errorMessage = "Enter just a host, alias, or user@host. Only letters, digits, and . _ @ : - are allowed."
            return
        }

        let terminal = TerminalBridge.RemoteTerminal(rawValue: remoteConnectionTerminal) ?? .ghostty
        TerminalBridge.openSSH(host: host, using: terminal) { error in
            guard let error else { return }
            Task { @MainActor in errorMessage = error }
        }
    }

    private func setVPNEnabled(_ enabled: Bool) {
        guard !isTogglingVPN else { return }
        isTogglingVPN = true
        Task {
            // Preserve the explicit action shown to the user even if an
            // in-flight refresh changes the backend state during confirmation.
            let outcome = enabled ? await TailscaleBridge.up() : await TailscaleBridge.down()
            if case .failure(let failure) = outcome {
                errorMessage = failure.userMessage
            }
            await refreshTailscale(forceRefresh: true)
            isTogglingVPN = false
        }
    }

    private func refreshTailscale(forceRefresh: Bool = false) async {
        tailscaleRefreshGeneration &+= 1
        let refreshGeneration = tailscaleRefreshGeneration
        isLoadingTailscale = true
        let refreshedStatus = await TailscaleBridge.status(forceRefresh: forceRefresh)
        // A forced refresh after `up`/`down` supersedes any status request that
        // was already in flight. Ignoring the older completion prevents the UI
        // from flipping back to the pre-toggle state after the fresh result.
        guard refreshGeneration == tailscaleRefreshGeneration else { return }

        tailscale = refreshedStatus
        if selectedTarget == nil { selectRow(nil) }
        isLoadingTailscale = false
    }
}
