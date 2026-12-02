import SwiftUI
import AppKit
import ServiceManagement

@MainActor
final class SettingsWindowController: NSWindowController {
    init(onOpenConnections: @escaping () -> Void) {
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 720, height: 520),
            styleMask: [.titled, .closable, .miniaturizable, .resizable],
            backing: .buffered,
            defer: false
        )

        window.title = "FinderPath Settings"
        window.isReleasedWhenClosed = false
        window.contentViewController = NSHostingController(rootView: SettingsView(onOpenConnections: onOpenConnections))
        window.contentMinSize = NSSize(width: 600, height: 350)
        window.setContentSize(NSSize(width: 720, height: 520))
        window.center()

        super.init(window: window)
    }

    required init?(coder: NSCoder) {
        nil
    }

    func presentOnActiveScreen() {
        WindowPresentation.present(self)
    }
}

private enum SettingsPane: String, CaseIterable {
    case general = "General"
    case menu = "Menu Items"
    case appearance = "Appearance"
    case terminals = "Terminals"
    case connections = "Connections"
    case agents = "Agents"
    case updates = "Updates"

    var symbol: String {
        switch self {
        case .general: "gearshape"
        case .menu: "list.bullet"
        case .appearance: "paintbrush"
        case .terminals: "terminal"
        case .connections: "network"
        case .agents: "command"
        case .updates: "arrow.down.circle"
        }
    }
}

struct SettingsView: View {
    var onOpenConnections: () -> Void
    @State private var pane: SettingsPane? = .general
    @State private var confirmingReset = false
    @AppStorage(FinderPathPreferences.showPathHeaderKey) private var showPathHeader = true
    @AppStorage(FinderPathPreferences.showRefreshItemKey) private var showRefreshItem = true
    @AppStorage(FinderPathPreferences.showCopyPathItemKey) private var showCopyPathItem = true
    @AppStorage(FinderPathPreferences.showCopyCDItemKey) private var showCopyCDItem = true
    @AppStorage(FinderPathPreferences.showRecentPathsItemKey) private var showRecentPathsItem = true
    @AppStorage(FinderPathPreferences.showOpenTerminalItemKey) private var showOpenTerminalItem = true
    @AppStorage(FinderPathPreferences.showOpenGhosttyItemKey) private var showOpenGhosttyItem = true
    @AppStorage(FinderPathPreferences.showOpenWithCodexItemKey) private var showOpenWithCodexItem = true
    @AppStorage(FinderPathPreferences.showOpenWithClaudeItemKey) private var showOpenWithClaudeItem = true
    @AppStorage(FinderPathPreferences.showOpenWithHermesItemKey) private var showOpenWithHermesItem = true
    @AppStorage(FinderPathPreferences.showOpenCmuxItemKey) private var showOpenCmuxItem = true
    @AppStorage(FinderPathPreferences.showConnectToServerItemKey) private var showConnectToServerItem = true
    @AppStorage(FinderPathPreferences.showCheckForUpdatesItemKey) private var showCheckForUpdatesItem = true
    @AppStorage(FinderPathPreferences.showQuitItemKey) private var showQuitItem = true
    @AppStorage(FinderPathPreferences.pathDisplayStyleKey) private var pathDisplayStyle = "full"
    @AppStorage(FinderPathPreferences.menuHeaderTitleKey) private var menuHeaderTitle = "Current Finder Path"
    @AppStorage(FinderPathPreferences.menuHeaderWidthKey) private var menuHeaderWidth = 380.0
    @AppStorage(FinderPathPreferences.pathLineBreakKey) private var pathLineBreak = "middle"
    @AppStorage(FinderPathPreferences.pathFontSizeKey) private var pathFontSize = 12.0
    @AppStorage(FinderPathPreferences.statusIconKey) private var statusIcon = "folder"
    @AppStorage(FinderPathPreferences.showStatusTitleKey) private var showStatusTitle = false
    @AppStorage(FinderPathPreferences.statusTitleKey) private var statusTitle = "FP"
    @AppStorage(FinderPathPreferences.cdQuoteStyleKey) private var cdQuoteStyle = "single"
    @AppStorage(FinderPathPreferences.remoteConnectionTerminalKey) private var remoteConnectionTerminal = "ghostty"
    @AppStorage(FinderPathPreferences.codexExecutableKey) private var codexExecutable = "codex"
    @AppStorage(FinderPathPreferences.claudeExecutableKey) private var claudeExecutable = "claude"
    @AppStorage(FinderPathPreferences.hermesExecutableKey) private var hermesExecutable = "hermes"
    @AppStorage(FinderPathPreferences.hideUnavailableAgentItemsKey) private var hideUnavailableAgentItems = true
    @AppStorage(FinderPathPreferences.showTerminalsSectionKey) private var showTerminalsSection = true
    @AppStorage(FinderPathPreferences.rightClickOpensTerminalsKey) private var rightClickOpensTerminals = true
    @AppStorage(FinderPathPreferences.hoverShowsTerminalsKey) private var hoverShowsTerminals = true
    @AppStorage(FinderPathPreferences.allowExternalLaunchURLsKey) private var allowExternalLaunchURLs = false
    @AppStorage(FinderPathPreferences.terminalFontSizeKey) private var terminalFontSize = 12.0
    @AppStorage(FinderPathPreferences.terminalScrollbackLimitKey) private var terminalScrollbackLimit = 2000
    @AppStorage(FinderPathPreferences.terminalShellOverrideKey) private var terminalShellOverride = ""
    @AppStorage(FinderPathPreferences.terminalOptionAsMetaKey) private var terminalOptionAsMeta = false
    @AppStorage(FinderPathPreferences.updateManifestURLKey) private var updateManifestURL = FinderPathPreferences.defaultUpdateManifestURL
    @State private var codexAvailability: AgentAvailability?
    @State private var claudeAvailability: AgentAvailability?
    @State private var hermesAvailability: AgentAvailability?
    @State private var isCheckingForUpdates = false
    @State private var agentAvailabilityCheckTask: Task<Void, Never>?
    @State private var launchAtLoginStatus: SMAppService.Status = .notRegistered
    @State private var launchAtLoginError: String?

    // Wait for a pause in typing before probing the shell so editing the
    // executable fields does not spawn a zsh process per keystroke.
    private static let agentCheckDebounceNanoseconds: UInt64 = 300_000_000

    var body: some View {
        HStack(spacing: 0) {
            List(SettingsPane.allCases, id: \.self, selection: $pane) { item in
                Label(item.rawValue, systemImage: item.symbol)
            }
            .listStyle(.sidebar)
            .frame(width: 150)
            .accessibilityLabel("Settings sections")

            Divider()

            Form {
                switch pane ?? .general {
                case .general: generalSettings
                case .menu: menuSettings
                case .appearance: appearanceSettings
                case .terminals: terminalsSettings
                case .connections: connectionsSettings
                case .agents: agentsSettings
                case .updates: updatesSettings
                }
            }
            .formStyle(.grouped)
            .id(pane)
        }
        .frame(minWidth: 600, idealWidth: 720, minHeight: 350, idealHeight: 520)
        .alert("Reset app settings?", isPresented: $confirmingReset) {
            Button("Cancel", role: .cancel) {}
            Button("Reset", role: .destructive) { FinderPathPreferences.resetSettings() }
        } message: {
            Text("Restore the default menu, appearance, terminal, connection, launcher and update preferences.")
        }
        .onAppear { refreshLaunchAtLoginStatus() }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            refreshLaunchAtLoginStatus()
        }
    }

    private var manifestURLIsValid: Bool {
        let value = updateManifestURL.trimmingCharacters(in: .whitespacesAndNewlines)
        return value.isEmpty || URL(string: value).map(UpdateChecker.isHTTPSWebURL) == true
    }

    private func sizeSlider(_ title: String, value: Binding<Double>, in range: ClosedRange<Double>,
                            step: Double, defaultValue: Double) -> some View {
        let bounded = Binding(
            get: { FinderPathPreferences.boundedSize(value.wrappedValue, in: range, defaultValue: defaultValue) },
            set: { value.wrappedValue = $0 }
        )
        return LabeledContent(title) {
            HStack {
                Slider(value: bounded, in: range, step: step)
                    .accessibilityLabel(title)
                Text("\(Int(bounded.wrappedValue)) pt")
                    .foregroundStyle(.secondary)
                    .monospacedDigit()
                    .frame(width: 54, alignment: .trailing)
            }
        }
    }

    @ViewBuilder private var generalSettings: some View {
        Section("General") {
            Toggle("Launch FinderPath at login", isOn: Binding(
                get: { launchAtLoginStatus == .enabled || launchAtLoginStatus == .requiresApproval },
                set: { setLaunchAtLogin($0) }
            ))

            if launchAtLoginStatus == .requiresApproval {
                Text("FinderPath is registered to launch at login and needs approval in System Settings.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                Button("Open Login Items Settings") {
                    SMAppService.openSystemSettingsLoginItems()
                }
            }

            Toggle("Allow shortcut URLs to launch terminal apps", isOn: $allowExternalLaunchURLs)

            Text("Trusted keyboard tools can use finderpath://open-ghostty and finderpath://open-cmux to open the current folder. The Connect to Server shortcut is always available.")
                .font(.footnote)
                .foregroundStyle(.secondary)

            if let launchAtLoginError {
                Text(launchAtLoginError)
                    .font(.footnote)
                    .foregroundStyle(.red)
            }
        }

        Section("Menu Bar") {
            LabeledContent("Click", value: "Path menu")
            LabeledContent("Right-click", value: rightClickOpensTerminals ? "Terminal panel" : "Path menu")
        }

        Section {
            Button("Reset App Settings…") { confirmingReset = true }
        }
    }

    @ViewBuilder private var menuSettings: some View {
        Section("Menu Items") {
            Toggle("Show current path header", isOn: $showPathHeader)
            Toggle("Show Refresh", isOn: $showRefreshItem)
            Toggle("Show Copy Path", isOn: $showCopyPathItem)
            Toggle("Show Copy cd Command", isOn: $showCopyCDItem)
            Toggle("Show Recent Paths", isOn: $showRecentPathsItem)
            Toggle("Show Open in cmux", isOn: $showOpenCmuxItem)
            Toggle("Show Open in Ghostty", isOn: $showOpenGhosttyItem)
            Toggle("Show Open in Terminal", isOn: $showOpenTerminalItem)
            Toggle("Show Open with Codex", isOn: $showOpenWithCodexItem)
            Toggle("Show Open with Claude", isOn: $showOpenWithClaudeItem)
            Toggle("Show Open with Hermes", isOn: $showOpenWithHermesItem)
            Toggle("Show Connect to Server", isOn: $showConnectToServerItem)
            Toggle("Show Check for Updates", isOn: $showCheckForUpdatesItem)
            Toggle("Show Quit", isOn: $showQuitItem)
        }
    }

    @ViewBuilder private var appearanceSettings: some View {
        Section("Path Header") {
            TextField("Header title", text: $menuHeaderTitle)

            Picker("Path display", selection: $pathDisplayStyle) {
                Text("Full").tag("full")
                Text("Home as ~").tag("home")
                Text("Compact").tag("compact")
            }
            .pickerStyle(.segmented)

            Picker("Long path truncation", selection: $pathLineBreak) {
                Text("Start").tag("head")
                Text("Middle").tag("middle")
                Text("End").tag("tail")
            }
            .pickerStyle(.segmented)

            sizeSlider("Header width", value: $menuHeaderWidth, in: 300...560, step: 20, defaultValue: 380)

            sizeSlider("Path font size", value: $pathFontSize, in: 10...15, step: 1, defaultValue: 12)
        }

        Section("Menu Bar Icon") {
            Picker("Icon", selection: $statusIcon) {
                Label("Folder", systemImage: "folder").tag("folder")
                Label("Folder Badge", systemImage: "folder.badge.gearshape").tag("folder.badge.gearshape")
                Label("Terminal", systemImage: "terminal").tag("terminal")
                Label("Path", systemImage: "point.topleft.down.curvedto.point.bottomright.up").tag("point.topleft.down.curvedto.point.bottomright.up")
            }
            .pickerStyle(.menu)

            Toggle("Show short title", isOn: $showStatusTitle)

            if showStatusTitle {
                TextField("Short title (up to 8 characters)", text: $statusTitle)
                    .onChange(of: statusTitle) { title in
                        if title.count > 8 { statusTitle = String(title.prefix(8)) }
                    }
            }
        }
    }

    @ViewBuilder private var terminalsSettings: some View {
        Section("Copy cd Command") {
            Picker("cd quoting", selection: $cdQuoteStyle) {
                Text("Double quotes").tag("double")
                Text("Single quotes").tag("single")
            }
            .pickerStyle(.segmented)
        }

        Section("Terminals") {
            Toggle("Show Terminals menu section", isOn: $showTerminalsSection)
            Toggle("Right-click opens terminals", isOn: $rightClickOpensTerminals)
            Toggle("Hovering shows open terminals", isOn: $hoverShowsTerminals)

            sizeSlider("Terminal font size", value: $terminalFontSize, in: 9...24, step: 1, defaultValue: 12)

            ScrollbackField(limit: $terminalScrollbackLimit)

            Text("New terminals keep between 100 and 20,000 lines of scrollback.")
                .font(.footnote)
                .foregroundStyle(.secondary)

            TextField("Shell override", text: $terminalShellOverride)

            Toggle("Use Option as Meta key", isOn: $terminalOptionAsMeta)

            Text("New terminals use your login shell unless you enter a shell path. Option as Meta sends an Escape prefix.")
                .font(.footnote)
                .foregroundStyle(.secondary)
        }
    }

    @ViewBuilder private var connectionsSettings: some View {
        Section("Remote Connections") {
            Picker("Run SSH connections in", selection: $remoteConnectionTerminal) {
                Text("Ghostty").tag("ghostty")
                Text("macOS Terminal").tag("terminal")
            }
            .pickerStyle(.segmented)

            Button("Connect to Server…", action: onOpenConnections)
        }
    }

    @ViewBuilder private var agentsSettings: some View {
        Section("Agent Launchers") {
            TextField("Codex command or path", text: $codexExecutable)
            TextField("Claude command or path", text: $claudeExecutable)
            TextField("Hermes command or path", text: $hermesExecutable)
            Toggle("Hide unavailable agent actions", isOn: $hideUnavailableAgentItems)

            AgentStatusRow(name: "Codex", availability: codexAvailability)
            AgentStatusRow(name: "Claude", availability: claudeAvailability)
            AgentStatusRow(name: "Hermes", availability: hermesAvailability)

            HStack {
                Button("Check Again") { scheduleAgentAvailabilityCheck(forceRefresh: true) }
                Spacer()
            }

            Text("Codex, Claude, and Hermes are optional. If a CLI is not installed, FinderPath can hide that menu action. A command name is looked up in \(AgentLauncher.searchLocationsSummary). Shell startup files are not read, so for a CLI installed with nvm, Volta, bun, pnpm, or a custom npm prefix, enter its full path (run `command -v claude` in Terminal to find it).")
                .font(.footnote)
                .foregroundStyle(.secondary)
        }
        .onAppear { scheduleAgentAvailabilityCheck() }
        .onChange(of: codexExecutable) { _ in scheduleAgentAvailabilityCheck(debounce: true) }
        .onChange(of: claudeExecutable) { _ in scheduleAgentAvailabilityCheck(debounce: true) }
        .onChange(of: hermesExecutable) { _ in scheduleAgentAvailabilityCheck(debounce: true) }
        .onDisappear { agentAvailabilityCheckTask?.cancel() }
    }

    @ViewBuilder private var updatesSettings: some View {
        Section("Updates") {
            LabeledContent("Installed version", value: AppVersion.current)

            TextField("Update manifest URL", text: $updateManifestURL)
                .textFieldStyle(.roundedBorder)

            if !manifestURLIsValid {
                Text("Enter an HTTPS address without a username or password.")
                    .font(.footnote)
                    .foregroundStyle(.red)
            }

            HStack {
                Button(isCheckingForUpdates ? "Checking..." : "Check for Updates Now", action: checkForUpdatesFromSettings)
                    .disabled(isCheckingForUpdates || !manifestURLIsValid)
                Spacer()
            }

            Text("Leave the field empty to use FinderPath’s GitHub releases, or enter the HTTPS address of a custom update manifest.")
                .font(.footnote)
                .foregroundStyle(.secondary)
        }
    }

    private func refreshLaunchAtLoginStatus() {
        launchAtLoginStatus = SMAppService.mainApp.status
    }

    // Readback updates only the status, never the custom binding's setter.
    // A pending registration still needs unregistering when switched off.
    private func setLaunchAtLogin(_ isEnabled: Bool) {
        let service = SMAppService.mainApp
        let status = service.status
        defer { refreshLaunchAtLoginStatus() }
        launchAtLoginError = nil
        if isEnabled && (status == .enabled || status == .requiresApproval) { return }
        if !isEnabled && (status == .notRegistered || status == .notFound) { return }

        do {
            if isEnabled {
                try service.register()
            } else {
                try service.unregister()
            }
        } catch {
            launchAtLoginError = "Could not \(isEnabled ? "enable" : "disable") launch at login: \(error.localizedDescription)"
        }
    }

    // Probes the configured executables off the main thread, replacing any
    // check that is still pending. With debounce, waits for typing to pause
    // first so text-field edits do not spawn a process per keystroke.
    private func scheduleAgentAvailabilityCheck(debounce: Bool = false, forceRefresh: Bool = false) {
        agentAvailabilityCheckTask?.cancel()
        codexAvailability = nil
        claudeAvailability = nil
        hermesAvailability = nil
        let codexCommand = FinderPathPreferences.codexExecutable
        let claudeCommand = FinderPathPreferences.claudeExecutable
        let hermesCommand = FinderPathPreferences.hermesExecutable

        agentAvailabilityCheckTask = Task {
            if debounce {
                try? await Task.sleep(nanoseconds: Self.agentCheckDebounceNanoseconds)
                guard !Task.isCancelled else { return }
            }

            async let codex = AgentLauncher.checkAvailability(for: codexCommand, forceRefresh: forceRefresh)
            async let claude = AgentLauncher.checkAvailability(for: claudeCommand, forceRefresh: forceRefresh)
            async let hermes = AgentLauncher.checkAvailability(for: hermesCommand, forceRefresh: forceRefresh)
            let (codexResult, claudeResult, hermesResult) = await (codex, claude, hermes)

            guard !Task.isCancelled else { return }
            codexAvailability = codexResult
            claudeAvailability = claudeResult
            hermesAvailability = hermesResult
        }
    }

    private func checkForUpdatesFromSettings() {
        isCheckingForUpdates = true
        let currentVersion = AppVersion.current
        UpdateChecker.check(manifestURL: FinderPathPreferences.updateManifestURL) { result in
            Task { @MainActor in
                isCheckingForUpdates = false
                UpdatePrompt.present(
                    result: result,
                    currentVersion: currentVersion,
                    userInitiated: true
                )
            }
        }
    }
}

struct ScrollbackField: View {
    @Binding var limit: Int
    @State private var draft: String
    @FocusState private var isEditing: Bool

    init(limit: Binding<Int>) {
        _limit = limit
        _draft = State(initialValue: String(FinderPathPreferences.boundedScrollback(limit.wrappedValue)))
    }

    var body: some View {
        LabeledContent("Scrollback limit") {
            HStack {
                TextField("Lines", text: $draft)
                    .focused($isEditing)
                    .multilineTextAlignment(.trailing)
                    .frame(width: 80)
                    .onSubmit { commit() }
                Stepper("Scrollback limit", value: Binding(
                    get: { FinderPathPreferences.boundedScrollback(limit) },
                    set: {
                        limit = $0
                        draft = String($0)
                    }
                ), in: FinderPathPreferences.scrollbackRange, step: 100)
                .labelsHidden()
            }
        }
        .onChange(of: isEditing) { if !$0 { commit() } }
        .onChange(of: limit) { draft = String(FinderPathPreferences.boundedScrollback($0)) }
        .onDisappear { if isEditing { commit() } }
    }

    private func commit() {
        let value = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        let grouped = try? Int(value, format: .number, lenient: false)
        let parsed = Int(value) ?? grouped.flatMap { $0.formatted() == value ? $0 : nil }
        limit = FinderPathPreferences.boundedScrollback(parsed ?? limit)
        draft = String(limit)
    }
}

struct AgentStatusRow: View {
    let name: String
    let availability: AgentAvailability?

    var body: some View {
        LabeledContent("\(name) status") {
            if let availability {
                VStack(alignment: .trailing, spacing: 2) {
                    Label(
                        availability.isInstalled ? "Installed" : "Not Found",
                        systemImage: availability.isInstalled ? "checkmark.circle.fill" : "exclamationmark.triangle.fill"
                    )
                    .foregroundStyle(availability.isInstalled ? Color.green : Color.secondary)

                    Text(availability.resolvedPath ?? availability.executable)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .textSelection(.enabled)
                }
            } else {
                Text("Checking…").foregroundStyle(.secondary)
            }
        }
    }
}

@MainActor
final class WelcomeWindowController: NSWindowController, NSWindowDelegate {
    private static let contentSize = NSSize(width: 560, height: 560)

    /// The guide counts as completed once it has been dismissed, however it was
    /// dismissed. Writing the flag only from the Get Started / Skip buttons
    /// meant closing the window with the red title-bar button left it false, so
    /// the guide reappeared on every launch, forever.
    func windowWillClose(_ notification: Notification) {
        UserDefaults.standard.set(true, forKey: FinderPathPreferences.completedWelcomeKey)
    }

    init() {
        let window = NSWindow(
            contentRect: NSRect(origin: .zero, size: Self.contentSize),
            styleMask: [.titled, .closable],
            backing: .buffered,
            defer: false
        )

        window.title = "Welcome to FinderPath"
        window.isReleasedWhenClosed = false
        window.minSize = Self.contentSize

        super.init(window: window)

        window.delegate = self
        window.contentViewController = NSHostingController(
            rootView: WelcomeView(onFinish: { [weak window] in window?.close() })
        )
        window.setContentSize(Self.contentSize)
    }

    required init?(coder: NSCoder) {
        nil
    }

    // Show the window centered on the screen the user is actually looking at and
    // guaranteed fully on-screen, then bring it to the front. NSWindow.center()
    // picks an arbitrary screen on multi-display setups, which flung the setup
    // window onto a monitor the user wasn't looking at — the window opened, but
    // appeared "broken" because it was nowhere in sight.
    func presentOnActiveScreen() {
        WindowPresentation.present(self)
    }
}

struct WelcomeView: View {
    var onFinish: () -> Void = {}

    @AppStorage(FinderPathPreferences.completedWelcomeKey) private var completedWelcome = false
    @State private var finderResult: FinderPathQueryResult?
    @State private var isCheckingFinder = false

    private var finderPath: String { finderResult?.path ?? "" }

    private var finderAccessGranted: Bool {
        finderResult?.failure == nil
            && !finderPath.isEmpty
            && !finderPath.hasPrefix("Finder AppleScript error:")
    }

    private var finderAccessDenied: Bool {
        finderResult?.failure == .permissionDenied
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            HStack(spacing: 16) {
                Image(systemName: "folder.fill")
                    .font(.system(size: 44, weight: .semibold))
                    .foregroundStyle(.tint)
                VStack(alignment: .leading, spacing: 4) {
                    Text("Welcome to FinderPath").font(.title).bold()
                    Text("Your Finder path in the menu bar.")
                        .foregroundStyle(.secondary)
                }
            }

            Divider()

            stepRow(
                index: 1,
                title: "Look for the menu bar icon",
                detail: "FinderPath has no Dock icon. Click the folder icon near the clock to open the menu.")

            stepRow(
                index: 2,
                title: "Allow Finder access",
                detail: "FinderPath needs permission to read the frontmost Finder folder path.")

            HStack {
                Button {
                    checkFinderAccess()
                } label: {
                    Label(finderResult == nil ? "Check Finder Access" : "Check Again",
                          systemImage: "arrow.clockwise")
                }
                .controlSize(.large)
                .disabled(isCheckingFinder)

                Spacer()
                statusBadge
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            if finderAccessDenied {
                VStack(alignment: .leading, spacing: 6) {
                    Text("macOS is blocking FinderPath from reading the Finder path. Turn on Finder for FinderPath under Automation, then try again.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Button("Open Automation Settings…") {
                        FinderBridge.openAutomationSettings()
                    }
                }
            } else if !finderPath.isEmpty && !finderAccessGranted {
                Text(finderPath)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .textSelection(.enabled)
            }

            HStack {
                Spacer()
                Button(finderAccessGranted ? "Get Started" : "Skip for Now") {
                    completedWelcome = true
                    onFinish()
                }
                .controlSize(.large)
                .keyboardShortcut(.defaultAction)
            }
        }
        .padding(28)
        .frame(width: 560, height: 560, alignment: .leading)
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.didBecomeKeyNotification)) { note in
            guard let window = note.object as? NSWindow, window.windowController is WelcomeWindowController else { return }
            checkFinderAccess()
        }
        .onAppear { checkFinderAccess() }
    }

    private func stepRow(index: Int, title: String, detail: String) -> some View {
        HStack(alignment: .top, spacing: 12) {
            ZStack {
                Circle().fill(.tint.opacity(0.15)).frame(width: 28, height: 28)
                Text("\(index)").font(.headline).foregroundStyle(.tint)
            }
            .fixedSize()

            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.headline)
                Text(detail).font(.subheadline).foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    @ViewBuilder
    private var statusBadge: some View {
        if isCheckingFinder {
            Label("Checking Finder access…", systemImage: "ellipsis.circle")
                .foregroundStyle(.secondary)
        } else if finderAccessGranted {
            Label("Finder access on", systemImage: "checkmark.seal.fill")
                .foregroundStyle(.green)
        } else if finderAccessDenied {
            Label("Finder access denied", systemImage: "xmark.octagon.fill")
                .foregroundStyle(.red)
        } else if finderResult?.failure == .timedOut {
            Label("Finder is not responding", systemImage: "clock.badge.exclamationmark")
                .foregroundStyle(.orange)
        } else if finderResult?.failure == .queryFailed {
            Label("Finder check failed", systemImage: "exclamationmark.triangle.fill")
                .foregroundStyle(.orange)
        } else {
            Label("Waiting for permission…", systemImage: "ellipsis.circle")
                .foregroundStyle(.secondary)
        }
    }

    private func checkFinderAccess() {
        guard !isCheckingFinder else { return }
        isCheckingFinder = true
        Task { @MainActor in
            finderResult = await FinderBridge.fetchCurrentPath()
            isCheckingFinder = false
        }
    }
}

@MainActor
enum UpdatePrompt {
    static func present(result: UpdateCheckResult, currentVersion: String, userInitiated: Bool) {
        let alert = NSAlert()
        alert.alertStyle = .informational

        var downloadURL: URL?
        var installManifest: UpdateManifest?
        switch result {
        case .upToDate(let latest):
            alert.messageText = "FinderPath is up to date."
            alert.informativeText = "You are running version \(currentVersion). Latest available is \(latest)."
            alert.addButton(withTitle: "OK")

        case .updateAvailable(let manifest):
            alert.messageText = "A new version of FinderPath is available."
            var detail = "Installed: \(currentVersion)\nLatest: \(manifest.latestVersion)"
            if let notes = manifest.releaseNotes, !notes.isEmpty {
                detail += "\n\n\(notes)"
            }
            alert.informativeText = detail
            if manifest.archiveURL != nil,
               UpdateInstaller.installerHostIsEligible(bundleIdentifier: Bundle.main.bundleIdentifier) {
                installManifest = manifest
                alert.addButton(withTitle: "Install and Relaunch")
                alert.addButton(withTitle: "Later")
            } else if let url = manifest.downloadURL ?? manifest.archiveURL, UpdateChecker.isHTTPSWebURL(url) {
                downloadURL = url
                alert.addButton(withTitle: "Download")
                alert.addButton(withTitle: "Later")
            } else {
                alert.addButton(withTitle: "OK")
            }

        case .failed(let message):
            guard userInitiated else { return }
            alert.alertStyle = .warning
            alert.messageText = "Could not check for updates."
            alert.informativeText = message
            alert.addButton(withTitle: "OK")
        }

        NSApp.activate(ignoringOtherApps: true)
        let response = alert.runModal()

        guard response == .alertFirstButtonReturn else { return }
        if let installManifest {
            beginInstall(manifest: installManifest)
        } else if let downloadURL {
            NSWorkspace.shared.open(downloadURL)
        }
    }

    private static func beginInstall(manifest: UpdateManifest) {
        UpdateInstaller.install(manifest: manifest) { result in
            switch result {
            case .success:
                // The relaunch helper waits for this process to exit, then
                // reopens the freshly installed copy.
                NSApp.terminate(nil)
            case .failure(let error):
                presentInstallFailure(error, manifest: manifest)
            }
        }
    }

    private static func presentInstallFailure(_ error: UpdateInstaller.InstallError, manifest: UpdateManifest) {
        let alert = NSAlert()
        alert.alertStyle = .warning

        switch error {
        case .verificationFailed:
            alert.messageText = "The update failed security verification."
            alert.informativeText = "\(error.localizedDescription)\n\nFinderPath will not open an external download after a security-verification failure."
        case .downloadRejected, .extractionFailed, .appNotFoundInArchive:
            alert.messageText = "The update package was rejected."
            alert.informativeText = "\(error.localizedDescription)\n\nThe package was not verified, so FinderPath will not open a browser fallback."
        default:
            alert.messageText = "The update could not be installed."
            alert.informativeText = error.localizedDescription
        }

        let browserRecoveryURL: URL?
        switch error.browserRecoveryPolicy {
        case .offerManifestDownload:
            browserRecoveryURL = manifest.downloadURL
        case .unavailable:
            browserRecoveryURL = nil
        }

        if browserRecoveryURL != nil {
            alert.addButton(withTitle: "Download in Browser")
            alert.addButton(withTitle: "Cancel")
        } else {
            alert.addButton(withTitle: "OK")
        }

        NSApp.activate(ignoringOtherApps: true)
        let response = alert.runModal()

        if response == .alertFirstButtonReturn, let url = browserRecoveryURL {
            NSWorkspace.shared.open(url)
        }
    }
}
