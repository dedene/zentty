import AppKit
import ApplicationServices
import OSLog
import UserNotifications

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    private enum RestoreSnapshot {
        static let debounceNanoseconds: UInt64 = 350_000_000
        static let setAsideToastMessage = "Couldn’t reopen your workspace. It was set aside."
        static let setAsideFailedToastMessage = "Couldn’t reopen your workspace. It’s still saved."
        /// Nothing else tells the user their workspace didn't come back.
        static let setAsideToastDuration: TimeInterval = 6
    }

    private static let logger = Logger(subsystem: "be.zenjoy.zentty", category: "SessionRestore")
    private static let notificationReplyLogger = Logger(subsystem: "be.zenjoy.zentty", category: "NotificationReply")
    private static var isHostedTestMode: Bool {
        CommandLine.arguments.contains("-ApplePersistenceIgnoreState")
            || ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] != nil
    }

    /// The real config file means the real app: its restore state lives with
    /// the other per-Mac state. A config store pointed elsewhere (tests, tools)
    /// keeps restore state beside it, so it never touches the user's session.
    private static func sessionStateDirectoryURL(for configStore: AppConfigStore) -> URL {
        let home = FileManager.default.homeDirectoryForCurrentUser
        guard configStore.fileURL == AppConfigStore.defaultFileURL(homeDirectoryURL: home) else {
            return configStore.fileURL.deletingLastPathComponent()
        }
        return RuntimeStateRelocation.restoreStoreDirectory(
            from: ZenttyBuildFlavor.current.configDirectoryURL(homeDirectoryURL: home),
            to: ZenttyBuildFlavor.current.stateDirectoryURL(homeDirectoryURL: home)
        )
    }

    /// How the quit sheet's answer reaches AppKit, which sits in `.terminateLater`
    /// until it does.
    var replyToQuitPrompt: (Bool) -> Void = { NSApp.reply(toApplicationShouldTerminate: $0) }

    private enum QuitConfirmation {
        case required
        case alreadyGiven
    }

    /// Spent by the next `applicationShouldTerminate`, whatever it decides.
    private var quitConfirmation = QuitConfirmation.required

    private let shouldOpenMainWindow: Bool
    private let configStore: AppConfigStore
    private let runtimeRegistryFactory: () -> PaneRuntimeRegistry
    private let appUpdateController: AppUpdateControlling
    private let sessionRestoreStore: SessionRestoreStore
    private let sessionRestorePersistence: SessionRestoreSnapshotPersistence
    private let sessionScrollback: SessionScrollbackCoordinator
    private let windowFrameDefaults: UserDefaults
    private let notificationStore = NotificationStore()
    private lazy var paneNotificationCoordinator = PaneNotificationCoordinator(
        notificationStore: notificationStore,
        configStore: configStore
    )
    private var windowControllers: [ObjectIdentifier: MainWindowController] = [:]
    private var onePasswordPromptFocusCoordinator: OnePasswordPromptFocusCoordinator?
    private var aboutWindowController: AboutWindowController?
    private var licensesWindowController: LicensesWindowController?
    private var taskManagerWindowController: TaskManagerWindowController?
    private var menuBarStatusController: MenuBarStatusController?
    private var lastKeyWindowControllerID: ObjectIdentifier?
    private var configObserverID: UUID?
    private var nextWindowIndex = 0
    private var pendingSnapshotSaveTask: Task<Void, Never>?
    private var snapshotSaveGeneration: UInt64 = 0
    private var isLaunchingWorkspace = false
    private var hasFinishedLaunching = false
    /// Folders LaunchServices asked us to open before launch finished. A cold
    /// `open -a Zentty <dir>` delivers them ahead of
    /// `applicationDidFinishLaunching`, which opens them once windows can exist.
    private var pendingExternalOpenDirectories: [String] = []
    private let isSessionRestoreEnabled: Bool
    private let restoreErrorReporter: ((String) -> Void)?

    init(
        shouldOpenMainWindow: Bool = true,
        runtimeRegistryFactory: @escaping () -> PaneRuntimeRegistry = { PaneRuntimeRegistry() },
        configStore: AppConfigStore = AppConfigStore(),
        appUpdateController: AppUpdateControlling? = nil,
        sessionRestoreStore: SessionRestoreStore? = nil,
        sessionRestoreEnabled: Bool? = nil,
        restoreErrorReporter: ((String) -> Void)? = nil,
        windowFrameDefaults: UserDefaults
    ) {
        self.shouldOpenMainWindow = shouldOpenMainWindow
        self.runtimeRegistryFactory = runtimeRegistryFactory
        self.configStore = configStore
        self.appUpdateController = appUpdateController
            ?? makeDefaultAppUpdateController(configStore: configStore)
        let resolvedSessionRestoreStore = sessionRestoreStore
            ?? SessionRestoreStore(stateDirectoryURL: Self.sessionStateDirectoryURL(for: configStore))
        self.sessionRestoreStore = resolvedSessionRestoreStore
        self.sessionRestorePersistence = SessionRestoreSnapshotPersistence(store: resolvedSessionRestoreStore)
        self.sessionScrollback = SessionScrollbackCoordinator(
            stateDirectoryURL: resolvedSessionRestoreStore.snapshotURL.deletingLastPathComponent()
        )
        self.windowFrameDefaults = windowFrameDefaults
        self.isSessionRestoreEnabled = sessionRestoreEnabled
            ?? !Self.isHostedTestMode
        self.restoreErrorReporter = restoreErrorReporter
        super.init()
    }

    convenience init(
        shouldOpenMainWindow: Bool = true,
        runtimeRegistryFactory: @escaping () -> PaneRuntimeRegistry = { PaneRuntimeRegistry() },
        configStore: AppConfigStore = AppConfigStore(),
        appUpdateController: AppUpdateControlling? = nil,
        sessionRestoreStore: SessionRestoreStore? = nil,
        sessionRestoreEnabled: Bool? = nil,
        restoreErrorReporter: ((String) -> Void)? = nil
    ) {
        self.init(
            shouldOpenMainWindow: shouldOpenMainWindow,
            runtimeRegistryFactory: runtimeRegistryFactory,
            configStore: configStore,
            appUpdateController: appUpdateController,
            sessionRestoreStore: sessionRestoreStore,
            sessionRestoreEnabled: sessionRestoreEnabled,
            restoreErrorReporter: restoreErrorReporter,
            windowFrameDefaults: .standard
        )
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        if NSApp.delegate !== self {
            NSApp.delegate = self
        }
        appUpdateController.start()
        AppMenuBuilder.installIfNeeded(on: NSApp, config: configStore.current)
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(windowDidBecomeKey(_:)),
            name: NSWindow.didBecomeKeyNotification,
            object: nil
        )
        CleanCopyPipeline.isAutoCleanEnabled = configStore.current.clipboard.alwaysCleanCopies
        CleanCopyPipeline.options = CleanCopyOptions.from(configStore.current.clipboard)
        configObserverID = configStore.addObserver { [weak self] config in
            Task { @MainActor in
                guard let self else { return }
                CleanCopyPipeline.isAutoCleanEnabled = config.clipboard.alwaysCleanCopies
                CleanCopyPipeline.options = CleanCopyOptions.from(config.clipboard)
                AppMenuBuilder.installIfNeeded(on: NSApp, config: config)
                self.applyAuxiliaryWindowTheme()
                self.applyMenuBarStatusConfig(config)
                if self.isSessionRestoreEnabled {
                    self.handleRestorePreferenceChange(config.restore)
                    self.applySessionScrollbackPreference(config.restore)
                }
            }
        }
        UNUserNotificationCenter.current().delegate = self
        applyMenuBarStatusConfig(configStore.current)
        onePasswordPromptFocusCoordinator = makeOnePasswordPromptFocusCoordinator()
        onePasswordPromptFocusCoordinator?.start()

        // Grandfather existing on-disk hook installs into the consent model
        // before any restore spawns agents, so upgrading users are not prompted
        // for hooks they already have. Skip when the config file couldn't be
        // parsed: the migration persists, and we must not overwrite a config we
        // couldn't read (it self-heals once the file is valid again).
        if configStore.didLoadFromValidFile {
            AgentIntegrationGrandfather.migrateIfNeeded(configStore: configStore)
        }

        // Wire the consent coordinator so the IPC handshake can prompt before a
        // persistent agent's hooks are written to the user's config.
        AgentConsentCoordinator.shared.configure(configStore: configStore) { tool, completion in
            AgentIntegrationConsentPanel.present(tool: tool, completion: completion)
        }

        // Agent History reads its consent off-main and starts indexing a few seconds after
        // launch. Never in the inert test host: tests must not index the user's agent history.
        if !Self.isHostedTestMode {
            AgentHistoryController.shared.configure(
                configStore: configStore,
                paths: AgentHistoryPaths.resolve(configFileURL: configStore.fileURL)
            )
            AgentHistoryController.shared.scheduleStartAfterLaunch()
        }

        guard shouldOpenMainWindow else { return }

        var launchAction = SessionRestoreStore.LaunchAction.startFresh
        if isSessionRestoreEnabled {
            configureSessionScrollback()
            sessionRestoreStore.observeDeferredSetAside { [weak self] snapshotURL in
                Task { @MainActor in self?.announceSetAsideSnapshot(at: snapshotURL) }
            }
            var launchDecision: SessionRestoreStore.LaunchDecision?
            do {
                launchAction = try sessionRestoreStore.beginLaunch(
                    restorePreferenceEnabled: configStore.current.restore.restoreWorkspaceOnLaunch
                )
                if case .restore(let decision) = launchAction {
                    launchDecision = decision
                    ZenttyBreadcrumbs.record(
                        category: "zentty.launch.restore",
                        message: "prepared",
                        data: [
                            "windowCount": decision.envelope.workspace.windows.count,
                        ]
                    )
                }
            } catch {
                reportRestoreError("Failed to prepare restore launch", error: error)
            }

            if let launchDecision, launchWorkspace(launchDecision.envelope) {
                ZenttyBreadcrumbs.record(
                    category: "zentty.launch.restore",
                    message: "launched",
                    data: [
                        "windowCount": launchDecision.envelope.workspace.windows.count,
                        "success": true,
                    ]
                )
            } else {
                if launchDecision != nil {
                    ZenttyBreadcrumbs.record(
                        category: "zentty.launch.restore",
                        message: "failed",
                        data: ["success": false]
                    )
                    reportRestoreError("Prepared restore snapshot could not be launched; deleting snapshot")
                    do {
                        try sessionRestoreStore.deleteSnapshot()
                    } catch {
                        reportRestoreError("Failed to delete unusable restore snapshot", error: error)
                    }
                }

                showDefaultLaunchWindowIfNeeded()
            }
        } else {
            showDefaultLaunchWindowIfNeeded()
        }

        // Folders from a cold `open -a Zentty <dir>` open after any restored
        // workspace so the requested window ends up in front.
        hasFinishedLaunching = true
        let externalDirectories = pendingExternalOpenDirectories
        pendingExternalOpenDirectories = []
        openWindows(atDirectories: externalDirectories)
        switch launchAction {
        case .startFresh, .restore:
            break
        case .setAside(let snapshotURL):
            announceSetAsideSnapshot(at: snapshotURL)
        case .setAsideFailed:
            announceFailedSetAside()
        }

        if !Self.isHostedTestMode {
            NSApp.activate(ignoringOtherApps: true)
        }
        if isSessionRestoreEnabled {
            scheduleWorkspaceSnapshotSave()
        }
    }

    /// The toast is one line, so the path goes to the log. It lands in the
    /// newest window, which is the one in front after a launch.
    private func announceSetAsideSnapshot(at snapshotURL: URL) {
        ZenttyBreadcrumbs.record(
            category: "zentty.launch.restore",
            message: "set aside",
            data: ["success": false]
        )
        reportRestoreError("Set restore snapshot aside after repeated incomplete launches: \(snapshotURL.path)")
        orderedWindowControllers.last?.showFailureToast(
            message: RestoreSnapshot.setAsideToastMessage,
            staysFor: RestoreSnapshot.setAsideToastDuration
        )
    }

    /// The snapshot stays where it is, and every save tries the rename again.
    private func announceFailedSetAside() {
        ZenttyBreadcrumbs.record(
            category: "zentty.launch.restore",
            message: "set aside failed",
            data: ["success": false]
        )
        reportRestoreError("Could not set restore snapshot aside; keeping it until the rename works")
        orderedWindowControllers.last?.showFailureToast(
            message: RestoreSnapshot.setAsideFailedToastMessage,
            staysFor: RestoreSnapshot.setAsideToastDuration
        )
    }

    /// The home-directory window a launch opens when nothing was restored.
    /// Skipped when the launch came from opening a folder: that folder's
    /// window takes its place instead of appearing next to a stray one.
    private func showDefaultLaunchWindowIfNeeded() {
        guard pendingExternalOpenDirectories.isEmpty else {
            return
        }
        let windowController = makeWindowController()
        windowController.showWindow(nil)
    }

    func application(_ application: NSApplication, open urls: [URL]) {
        guard shouldOpenMainWindow else {
            return
        }
        let directories = ExternalOpenDirectories.resolve(urls)
        guard !directories.isEmpty else {
            return
        }
        guard hasFinishedLaunching else {
            pendingExternalOpenDirectories.append(contentsOf: directories)
            return
        }
        openWindows(atDirectories: directories)
        NSApp.activate(ignoringOtherApps: true)
    }

    private func openWindows(atDirectories directories: [String]) {
        for directory in directories {
            let windowController = makeWindowController(initialWorkingDirectory: directory)
            windowController.showWindow(nil)
        }
    }

    @objc
    func newWindow(_ sender: Any?) {
        let windowController = makeWindowController()
        windowController.showWindow(nil)
    }

    @objc
    func showSettingsWindow(_ sender: Any?) {
        keyWindowController?.showSettingsWindow(sender)
    }

    @objc
    func showTaskManager(_ sender: Any?) {
        let appearance = resolvedAboutAppearance
        let theme = resolvedAboutTheme
        let controller = taskManagerWindowController ?? TaskManagerWindowController(
            paneSourcesProvider: { [weak self] in
                self?.orderedWindowControllersForDiscovery().flatMap { $0.taskManagerPaneSources() } ?? []
            },
            focusPaneHandler: { [weak self] windowID, worklaneID, paneID in
                self?.windowController(with: windowID)?.navigateToPane(worklaneID: worklaneID, paneID: paneID)
            },
            closePaneHandler: { [weak self] windowID, paneID in
                self?.windowController(with: windowID)?.closePane(id: paneID)
            },
            appearance: appearance,
            theme: theme
        )
        taskManagerWindowController = controller
        controller.applyAppearance(appearance)
        controller.applyTheme(theme)
        controller.show(sender: sender)
    }

    @objc
    func toggleSidebarMenuItem(_ sender: Any?) {
        keyWindowController?.toggleSidebar(sender)
    }

    @objc
    func toggleMainWindowFullScreen(_ sender: Any?) {
        windowControllers.values
            .first(where: { $0.window.isKeyWindow })?
            .window.toggleFullScreen(sender)
    }

    @objc
    func focusNextWaitingAgentPane(_ sender: Any?) {
        _ = menuBarStatusController?.focusNextWaitingPane()
    }

#if DEBUG
    @objc
    func toggleAgentIconInspector(_ sender: Any?) {
        guard let controller = menuBarStatusController else {
            // The menu bar status item is disabled in Settings, so there is no
            // dropdown to inspect. Enable "Show menu bar status item" first.
            NSSound.beep()
            return
        }
        controller.toggleIconInspector()
        if let item = sender as? NSMenuItem {
            item.state = controller.isIconInspectorEnabled ? .on : .off
        }
    }
#endif

    @objc
    func toggleTerminalFrameMeter(_ sender: Any?) {
        TerminalFrameMeter.shared.isEnabled.toggle()
        if let item = sender as? NSMenuItem {
            item.state = TerminalFrameMeter.shared.isEnabled ? .on : .off
        }
    }

    @objc
    func showAboutWindow(_ sender: Any?) {
        let appearance = resolvedAboutAppearance
        let theme = resolvedAboutTheme
        let controller = aboutWindowController ?? AboutWindowController(
            onLicensesRequested: { [weak self] in
                self?.showLicensesWindow(nil)
            },
            appearance: appearance,
            theme: theme
        )
        aboutWindowController = controller
        controller.applyAppearance(appearance)
        controller.applyTheme(theme)
        controller.show(sender: sender)
    }

    @objc
    func checkForUpdates(_ sender: Any?) {
        appUpdateController.checkForUpdates()
    }

    @objc
    private func showLicensesWindow(_ sender: Any?) {
        let appearance = resolvedAboutAppearance
        let controller = licensesWindowController ?? LicensesWindowController(appearance: appearance)
        licensesWindowController = controller
        controller.applyAppearance(appearance)
        controller.show(sender: sender)
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        let confirmation = quitConfirmation
        quitConfirmation = .required
        guard confirmation == .required,
              configStore.current.confirmations.confirmBeforeQuitting,
              let blockingController = windowControllers.values.first(where: \.anyPaneRequiresQuitConfirmation)
        else {
            return .terminateNow
        }

        // AppleScript / brew / other external quitters should not be blocked by idle
        // session-history alone. Still confirm when a process is actively running.
        if QuitConfirmationPolicy.shouldBypassPromptForExternalQuit(
            isExternalQuitRequest: isExternalApplicationQuitRequest,
            anyPaneHasRunningProcess: windowControllers.values.contains(
                where: \.anyPaneHasRunningProcessForQuitConfirmation
            )
        ) {
            return .terminateNow
        }

        let alert = NSAlert()
        alert.messageText = "Quit Zentty?"
        alert.informativeText = "All windows, panes, and running processes will be terminated."
        alert.alertStyle = .warning
        let quitButton = alert.addButton(withTitle: "Quit")
        quitButton.keyEquivalent = "\r"
        let cancelButton = alert.addButton(withTitle: "Cancel")
        cancelButton.keyEquivalent = "\u{1b}"
        let presentationController = quitConfirmationPresentationController(blockingController: blockingController)
        alert.window.appearance = presentationController.terminalAppearance
        let restoreToggle = makeRestoreToggleButton()
        alert.accessoryView = restoreToggle

        let window = presentationController.window
        if window.isVisible {
            if !window.isKeyWindow {
                window.makeKeyAndOrderFront(nil)
            }
            alert.beginSheetModal(for: window) { [weak self] response in
                if response == .alertFirstButtonReturn {
                    self?.persistRestorePreferenceIfNeeded(from: restoreToggle)
                }
                self?.replyToQuitPrompt(response == .alertFirstButtonReturn)
            }
            return .terminateLater
        }

        let response = alert.runModal()
        if response == .alertFirstButtonReturn {
            persistRestorePreferenceIfNeeded(from: restoreToggle)
            return .terminateNow
        }

        return .terminateCancel
    }

    /// The person already agreed to end the last window's panes in its Close
    /// Window sheet, so the quit that follows must not ask a second time.
    func acceptNextQuitWithoutPrompt() {
        quitConfirmation = .alreadyGiven
    }

    /// True when quit was requested by another process (osascript, brew, etc.), not Cmd+Q/menu.
    private var isExternalApplicationQuitRequest: Bool {
        QuitConfirmationPolicy.isExternalApplicationQuitRequest(
            appleEvent: NSAppleEventManager.shared().currentAppleEvent,
            currentPID: getpid()
        )
    }

    private func quitConfirmationPresentationController(
        blockingController: MainWindowController
    ) -> MainWindowController {
        if let keyController = windowControllers.values.first(where: { controller in
            controller.window.isKeyWindow && controller.window.isVisible && !controller.window.isMiniaturized
        }) {
            return keyController
        }

        if let lastKeyWindowControllerID,
           let lastKeyController = windowControllers[lastKeyWindowControllerID],
           lastKeyController.window.isVisible,
           !lastKeyController.window.isMiniaturized {
            return lastKeyController
        }

        return blockingController
    }

    func applicationWillTerminate(_ notification: Notification) {
        NotificationCenter.default.removeObserver(self, name: NSWindow.didBecomeKeyNotification, object: nil)
        if isSessionRestoreEnabled {
            snapshotSaveGeneration &+= 1
            let generation = snapshotSaveGeneration
            pendingSnapshotSaveTask?.cancel()
            persistWorkspaceSnapshot(reason: .cleanExit, generation: generation, synchronously: true)
            try? sessionRestoreStore.markCleanExit()
        }
        for controller in windowControllers.values {
            controller.tearDownRuntime()
        }
        windowControllers.removeAll()
        // Stopped only after the panes are gone. `stop()` now deletes the
        // runtime directory synchronously, and that directory holds the
        // ephemeral agent home overlays (CODEX_HOME, KIMI_CODE_HOME, …) that
        // those panes' processes are still using — removing it first would pull
        // state out from under live agents. Tearing down first also lets an
        // agent's final hook events still be delivered.
        AgentIPCServer.shared.stop()
        if !Self.isHostedTestMode {
            AgentHistoryController.shared.stop()
        }
        if let configObserverID {
            configStore.removeObserver(configObserverID)
        }
        menuBarStatusController?.stop()
        menuBarStatusController = nil
        NSApp.dockTile.badgeLabel = nil
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        if !flag {
            newWindow(nil)
        }
        return true
    }

    private func makeWindowController(initialWorkingDirectory: String? = nil) -> MainWindowController {
        let controller = makeWindowController(
            windowID: makeWindowID(),
            initialWorkspaceState: nil,
            initialWorkingDirectory: initialWorkingDirectory
        )
        scheduleWorkspaceSnapshotSave()
        return controller
    }

    private func makeWindowController(
        windowID: WindowID,
        initialWorkspaceState: WindowWorkspaceState?,
        initialWorkingDirectory: String? = nil,
        runtimeRegistry: PaneRuntimeRegistry? = nil,
        initialPaneLayoutFrame: NSRect? = nil
    ) -> MainWindowController {
        let index = nextWindowIndex
        nextWindowIndex += 1
        let controller = MainWindowController(
            windowID: windowID,
            runtimeRegistry: runtimeRegistry ?? runtimeRegistryFactory(),
            configStore: configStore,
            appUpdateStateStore: appUpdateController.updateStateStore,
            notificationStore: notificationStore,
            windowIndex: index,
            initialPaneLayoutFrame: initialPaneLayoutFrame,
            initialWorkspaceState: initialWorkspaceState,
            initialWorkingDirectory: initialWorkingDirectory
        )
        let id = ObjectIdentifier(controller)
        windowControllers[id] = controller
        if lastKeyWindowControllerID == nil {
            lastKeyWindowControllerID = id
        }
        controller.onWindowDidClose = { [weak self] closedController in
            self?.handleWindowDidClose(closedController)
        }
        controller.onWindowAppearanceDidChange = { [weak self] _, _ in
            guard let self else { return }
            self.applyAuxiliaryWindowTheme()
        }
        controller.onCheckForUpdatesRequested = { [weak self] in
            self?.checkForUpdates(nil)
        }
        controller.onNavigateToNotificationRequested = { [weak self] windowID, worklaneID, paneID in
            self?.navigateToNotification(windowID: windowID, worklaneID: worklaneID, paneID: paneID)
        }
        controller.onMovePaneToNewWindowRequested = { [weak self] sourceController, paneID in
            self?.movePaneToNewWindow(from: sourceController, paneID: paneID)
        }
        controller.moveToWorklaneCatalogProvider = { [weak self] sourceController, paneID in
            self?.buildMoveToWorklaneCatalog(sourceController: sourceController, paneID: paneID)
        }
        controller.onMovePaneToWorklaneRequested = { [weak self] sourceController, request in
            self?.movePaneToWorklane(from: sourceController, request: request)
        }
        controller.onMovePaneToNewWorklaneInThisWindowRequested = { [weak self] sourceController, paneID in
            self?.movePaneToNewWorklaneInThisWindow(from: sourceController, paneID: paneID)
        }
        controller.onWorkspaceStateDidChange = { [weak self] in
            self?.scheduleWorkspaceSnapshotSave()
        }
        wireAgentHistory(into: controller)
        PaneEventMonitor.shared.attach(windowID: controller.windowID, store: controller.worklaneStore)
        sessionScrollback.observe(controller.worklaneStore)
        syncMenuBarStatusSources()
        return controller
    }

    private func movePaneToNewWindow(from sourceController: MainWindowController, paneID requestedPaneID: PaneID?) {
        guard let paneID = requestedPaneID,
              sourceController.canMovePaneToNewWindow(paneID: paneID)
        else {
            return
        }

        let sourceFrame = sourceController.window.frame
        let destinationWindowID = makeWindowID()
        guard let extracted = sourceController.splitOutPaneForNewWindow(
            paneID: paneID,
            destinationWindowID: destinationWindowID
        ) else {
            return
        }

        let destinationRegistry = runtimeRegistryFactory()
        if let runtime = extracted.runtime {
            destinationRegistry.adoptRuntime(runtime, for: extracted.result.movedPaneID)
        }

        let destinationController = makeWindowController(
            windowID: destinationWindowID,
            initialWorkspaceState: extracted.result.destinationWorkspaceState,
            runtimeRegistry: destinationRegistry
        )
        destinationController.showSplitOutWindow(cascadingFrom: sourceFrame)
        if let destinationWorklaneID = extracted.result.destinationWorkspaceState.activeWorklaneID {
            destinationController.focusPane(id: extracted.result.movedPaneID, in: destinationWorklaneID)
        }

        if extracted.result.sourceWindowShouldClose {
            sourceController.closeWindowBypassingConfirmation()
        }
        scheduleWorkspaceSnapshotSave()
    }

    private func buildMoveToWorklaneCatalog(
        sourceController: MainWindowController,
        paneID: PaneID
    ) -> WorklaneDestinationCatalog? {
        guard let sourceWorklaneID = sourceController.worklaneID(containing: paneID),
              !sourceController.isFloatingPane(paneID) else {
            return nil
        }
        let ordered = orderedControllers(sourceFirst: sourceController)

        var groups: [WorklaneDestinationGroup] = []
        for controller in ordered {
            let exclude: WorklaneID? = (controller === sourceController) ? sourceWorklaneID : nil
            let summaries = controller.availableWorklaneSummaries(excluding: exclude)
            if !summaries.isEmpty {
                groups.append(WorklaneDestinationGroup(windowID: controller.windowID, summaries: summaries))
            }
        }

        let canCreateNewWorklane = sourceController.livePaneCount(in: sourceWorklaneID) > 1
        return WorklaneDestinationCatalog(groups: groups, canCreateNewWorklane: canCreateNewWorklane)
    }

    private func orderedControllers(sourceFirst: MainWindowController) -> [MainWindowController] {
        let sortedAll = windowControllers.values.sorted { $0.windowOrder < $1.windowOrder }
        return [sourceFirst] + sortedAll.filter { $0 !== sourceFirst }
    }

    private func movePaneToWorklane(
        from source: MainWindowController,
        request: MovePaneToWorklaneRequest
    ) {
        if source.windowID == request.destinationWindowID {
            source.transferPaneToWorklaneInThisWindow(
                paneID: request.sourcePaneID,
                targetWorklaneID: request.destinationWorklaneID
            )
            scheduleWorkspaceSnapshotSave()
            return
        }

        guard let destination = windowControllers.values.first(where: { $0.windowID == request.destinationWindowID }),
              destination.containsWorklane(request.destinationWorklaneID) else {
            return
        }

        guard let extracted = source.extractPaneForCrossWindowTransfer(paneID: request.sourcePaneID) else {
            return
        }

        guard destination.acceptCrossWindowPane(
            payload: extracted.payload,
            runtime: extracted.runtime,
            targetWorklaneID: request.destinationWorklaneID
        ) else {
            return
        }

        if extracted.payload.sourceWindowShouldClose {
            source.closeWindowBypassingConfirmation()
        }
        scheduleWorkspaceSnapshotSave()
    }

    private func movePaneToNewWorklaneInThisWindow(
        from source: MainWindowController,
        paneID: PaneID
    ) {
        source.transferPaneToNewWorklaneInThisWindow(paneID: paneID)
        scheduleWorkspaceSnapshotSave()
    }

    private func makeWindowID() -> WindowID {
        WindowID("wd_\(UUID().uuidString.lowercased())")
    }

    private func handleWindowDidClose(_ controller: MainWindowController) {
        let controllerID = ObjectIdentifier(controller)
        windowControllers.removeValue(forKey: controllerID)
        PaneEventMonitor.shared.detach(windowID: controller.windowID)
        if lastKeyWindowControllerID == controllerID {
            lastKeyWindowControllerID = nil
        }
        notificationStore.resolveAll(windowID: controller.windowID)
        applyAuxiliaryWindowTheme()
        if windowControllers.isEmpty {
            controller.requestApplicationTermination()
        } else {
            syncMenuBarStatusSources()
            scheduleWorkspaceSnapshotSave()
        }
    }

    private var keyWindowController: MainWindowController? {
        windowControllers.values.first { $0.window.isKeyWindow }
            ?? windowControllers.values.first
    }

    private var aboutThemeSourceController: MainWindowController? {
        if let keyController = windowControllers.values.first(where: { $0.window.isKeyWindow }) {
            return keyController
        }

        if let lastKeyWindowControllerID, let lastKeyController = windowControllers[lastKeyWindowControllerID] {
            return lastKeyController
        }

        return windowControllers.values.first
    }

    private var resolvedAboutAppearance: NSAppearance? {
        aboutThemeSourceController?.terminalAppearance ?? NSApp.effectiveAppearance
    }

    private var resolvedAboutTheme: ZenttyTheme {
        aboutThemeSourceController?.currentWindowTheme
            ?? ZenttyTheme.fallback(for: resolvedAboutAppearance)
    }

    private func applyAuxiliaryWindowTheme() {
        let appearance = resolvedAboutAppearance
        let theme = resolvedAboutTheme
        aboutWindowController?.applyAppearance(appearance)
        aboutWindowController?.applyTheme(theme)
        licensesWindowController?.applyAppearance(appearance)
        taskManagerWindowController?.applyAppearance(appearance)
        taskManagerWindowController?.applyTheme(theme)
    }

    private func makeRestoreToggleButton() -> NSButton {
        let button = NSButton(checkboxWithTitle: "Restore worklanes on next launch", target: nil, action: nil)
        button.state = configStore.current.restore.restoreWorkspaceOnLaunch ? .on : .off
        return button
    }

    private func persistRestorePreferenceIfNeeded(from button: NSButton) {
        let shouldRestore = button.state == .on
        guard shouldRestore != configStore.current.restore.restoreWorkspaceOnLaunch else {
            return
        }

        try? configStore.update { config in
            config.restore.restoreWorkspaceOnLaunch = shouldRestore
        }
    }

    private func handleRestorePreferenceChange(_ restore: AppConfig.Restore) {
        guard isSessionRestoreEnabled else {
            return
        }

        if restore.restoreWorkspaceOnLaunch {
            scheduleWorkspaceSnapshotSave()
        } else {
            snapshotSaveGeneration &+= 1
            pendingSnapshotSaveTask?.cancel()
            sessionRestorePersistence.persistAsync(.deleteSnapshot, generation: snapshotSaveGeneration)
        }
    }

    private func scheduleWorkspaceSnapshotSave() {
        guard isSessionRestoreEnabled else {
            return
        }

        guard !isLaunchingWorkspace else {
            return
        }

        snapshotSaveGeneration &+= 1
        let generation = snapshotSaveGeneration
        pendingSnapshotSaveTask?.cancel()
        pendingSnapshotSaveTask = Task { @MainActor [weak self] in
            guard let self else {
                return
            }

            try? await Task.sleep(nanoseconds: RestoreSnapshot.debounceNanoseconds)
            guard !Task.isCancelled else {
                return
            }

            guard generation == self.snapshotSaveGeneration else {
                return
            }

            self.persistWorkspaceSnapshot(reason: .liveSnapshot, generation: generation, synchronously: false)
        }
    }

    private func persistWorkspaceSnapshot(
        reason: SessionRestoreEnvelope.SaveReason,
        generation: UInt64,
        synchronously: Bool
    ) {
        let request = workspaceSnapshotPersistenceRequest(reason: reason, synchronously: synchronously)
        if synchronously {
            sessionRestorePersistence.persistSynchronously(request, generation: generation)
        } else {
            sessionRestorePersistence.persistAsync(request, generation: generation)
        }
    }

    /// A synchronous save is the one on quit: saved pane output is captured
    /// only once the snapshot is known to be kept, and its disk work finishes
    /// before the process exits.
    private func workspaceSnapshotPersistenceRequest(
        reason: SessionRestoreEnvelope.SaveReason,
        synchronously: Bool
    ) -> SessionRestorePersistenceRequest {
        if !configStore.current.restore.restoreWorkspaceOnLaunch {
            sessionScrollback.discardAll(synchronously: synchronously)
            return .deleteSnapshot
        }

        let envelope = currentSessionRestoreEnvelope(reason: reason)
        guard var envelope else {
            return .none
        }

        let defaultWorkingDirectory = ProcessInfo.processInfo.environment["HOME"] ?? NSHomeDirectory()
        guard WorkspaceRecipeMeaningfulness.isMeaningful(envelope.workspace, defaultWorkingDirectory: defaultWorkingDirectory) else {
            sessionScrollback.discardAll(synchronously: synchronously)
            return .deleteSnapshot
        }

        envelope.workspace = sessionScrollback.prepareForSave(envelope.workspace, finalSave: synchronously)
        return .saveSnapshot(envelope)
    }

    private func configureSessionScrollback() {
        let restoreStore = sessionRestoreStore
        sessionScrollback.preservedFileNamesProvider = { restoreStore.setAsideScrollbackFileNames() }
        sessionScrollback.sourcesProvider = { [weak self] in
            self?.orderedWindowControllers.map { controller in
                let store = controller.worklaneStore
                return SessionScrollbackCoordinator.CaptureSource(
                    paneIDs: store.worklanes.flatMap { $0.persistentPanes.map(\.id) },
                    busyPaneIDs: Self.busyPaneIDs(in: store),
                    read: { [weak store] paneID in store?.styledScrollbackProvider?(paneID) }
                )
            } ?? []
        }
        sessionScrollback.onReferencesChanged = { [weak self] in
            self?.scheduleWorkspaceSnapshotSave()
        }
        applySessionScrollbackPreference(configStore.current.restore)
        if !sessionScrollback.isEnabled {
            // Turned off in config.toml while Zentty was not running.
            sessionScrollback.discardAll()
        }
    }

    private static func busyPaneIDs(in store: WorklaneStore) -> Set<PaneID> {
        var busy = Set<PaneID>()
        for worklane in store.worklanes {
            for (paneID, state) in worklane.auxiliaryStateByPaneID
            where state.shellActivityState == .commandRunning || state.isWorking {
                busy.insert(paneID)
            }
        }
        return busy
    }

    /// Saved pane output only exists alongside a restorable workspace.
    private func applySessionScrollbackPreference(_ restore: AppConfig.Restore) {
        sessionScrollback.setEnabled(restore.restoreWorkspaceOnLaunch && restore.restoreScrollback)
    }

    private func currentSessionRestoreEnvelope(reason: SessionRestoreEnvelope.SaveReason) -> SessionRestoreEnvelope? {
        let controllers = orderedWindowControllers
        guard !controllers.isEmpty else {
            return nil
        }

        let activeWindowID = keyWindowController?.windowID.rawValue
            ?? lastKeyWindowControllerID.flatMap { windowControllers[$0]?.windowID.rawValue }

        return SessionRestoreEnvelope(
            reason: reason,
            workspace: WorkspaceRecipe(
                schemaVersion: WorkspaceRecipe.currentSchemaVersion,
                windows: controllers.map(\.workspaceRecipeWindow),
                activeWindowID: activeWindowID
            ),
            restoreDraftWindows: controllers.compactMap(\.sessionRestoreDraftWindow)
        )
    }

    private var orderedWindowControllers: [MainWindowController] {
        windowControllers.values.sorted { lhs, rhs in
            lhs.window.windowNumber < rhs.window.windowNumber
        }
    }

    private func applyMenuBarStatusConfig(_ config: AppConfig) {
        if config.menuBar.showStatusItem {
            let controller = menuBarStatusController ?? MenuBarStatusController(
                configStore: configStore,
                focusPaneHandler: { [weak self] windowID, worklaneID, paneID in
                    self?.focusPaneFromMenuBar(windowID: windowID, worklaneID: worklaneID, paneID: paneID)
                },
                openSettingsHandler: { [weak self] in
                    self?.showAgentsSettingsFromMenuBar()
                }
            )
            menuBarStatusController = controller
            controller.start()
            syncMenuBarStatusSources()
        } else {
            menuBarStatusController?.stop()
            menuBarStatusController = nil
        }
        menuBarStatusController?.refreshPresentation()
    }

    private func syncMenuBarStatusSources() {
        guard let menuBarStatusController else { return }
        menuBarStatusController.syncSources(agentHistoryWorklaneSources())
    }

    /// Every window's worklane store in window order: the menu bar status and Agent History's
    /// live-session index watch the same set.
    func agentHistoryWorklaneSources() -> [MenuBarWorklaneSource] {
        orderedWindowControllers.map { controller in
            MenuBarWorklaneSource(
                windowID: controller.windowID,
                windowTitle: controller.menuBarDisplayTitle,
                worklaneStore: controller.worklaneStore
            )
        }
    }

    /// Lets a window's Agent History reach every window, so a pick can jump to or fork a session
    /// running in another one.
    private func wireAgentHistory(into controller: MainWindowController) {
        controller.agentHistoryHostsProvider = { [weak self] in
            guard let self else { return [] }
            return self.orderedWindowControllers
        }
        controller.agentHistorySourcesProvider = { [weak self] in
            self?.agentHistoryWorklaneSources() ?? []
        }
        controller.agentHistoryServices = AgentHistoryPaletteServicesAdapter.make(
            controller: .shared, host: controller, configStore: configStore)
        controller.agentHistorySettingsBackend = AgentHistoryController.shared
    }

    private func makeOnePasswordPromptFocusCoordinator() -> OnePasswordPromptFocusCoordinator {
        OnePasswordPromptFocusCoordinator(
            hooks: .init(
                isEnabled: { [weak self] in
                    self?.configStore.current.panes.focusOnOnePasswordPrompt ?? false
                },
                isReturnEnabled: { [weak self] in
                    self?.configStore.current.panes.returnAfterOnePasswordPrompt ?? false
                },
                sources: { [weak self] in
                    self?.onePasswordPromptPaneSources() ?? []
                },
                isPaneFocused: { [weak self] source in
                    self?.windowControllers.values
                        .first(where: { $0.windowID == source.windowID })?
                        .isPaneFocused(worklaneID: source.worklaneID, paneID: source.paneID) ?? false
                },
                reveal: { [weak self] candidate in
                    self?.revealPaneForOnePasswordPrompt(candidate)
                },
                currentFocus: { [weak self] in
                    self?.currentOnePasswordPromptFocusLocation()
                },
                restoreFocus: { [weak self] location in
                    self?.restoreFocusAfterOnePasswordPrompt(location)
                }
            )
        )
    }

    private func currentOnePasswordPromptFocusLocation() -> OnePasswordPromptFocusLocation? {
        guard let controller = keyWindowController,
              let worklane = controller.worklaneStore.activeWorklane,
              let paneID = worklane.focusedPaneID else {
            return nil
        }
        return OnePasswordPromptFocusLocation(
            windowID: controller.windowID,
            worklaneID: worklane.id,
            paneID: paneID
        )
    }

    private func restoreFocusAfterOnePasswordPrompt(_ location: OnePasswordPromptFocusLocation) {
        guard let controller = windowControllers.values.first(where: { $0.windowID == location.windowID }),
              controller.containsPane(worklaneID: location.worklaneID, paneID: location.paneID) else {
            return
        }
        controller.restoreFocusAfterOnePasswordPrompt(
            worklaneID: location.worklaneID,
            paneID: location.paneID
        )
    }

    private func onePasswordPromptPaneSources() -> [OnePasswordPromptPaneSource] {
        orderedWindowControllers.flatMap { controller in
            controller.worklaneStore.worklanes.flatMap { worklane in
                worklane.allPanes.map { pane in
                    OnePasswordPromptPaneSource(
                        windowID: controller.windowID,
                        worklaneID: worklane.id,
                        paneID: pane.id,
                        rootPID: worklane.auxiliaryStateByPaneID[pane.id]?.raw.paneRootPID
                    )
                }
            }
        }
    }

    private func revealPaneForOnePasswordPrompt(_ candidate: OnePasswordPromptCandidate) {
        guard let controller = windowControllers.values.first(where: { $0.windowID == candidate.source.windowID }),
              controller.containsPane(worklaneID: candidate.source.worklaneID, paneID: candidate.source.paneID) else {
            return
        }
        controller.revealPaneForOnePasswordPrompt(
            worklaneID: candidate.source.worklaneID,
            paneID: candidate.source.paneID,
            processName: candidate.processName
        )
    }

    private func focusPaneFromMenuBar(windowID: WindowID, worklaneID: WorklaneID, paneID: PaneID) {
        guard let controller = windowControllers.values.first(where: { $0.windowID == windowID }) else {
            return
        }
        controller.navigateToPane(worklaneID: worklaneID, paneID: paneID)
    }

    private func showAgentsSettingsFromMenuBar() {
        let controller = keyWindowController ?? orderedWindowControllers.first
        controller?.showSettingsWindow(section: .agents, sender: nil)
    }

    private func launchWorkspace(_ envelope: SessionRestoreEnvelope) -> Bool {
        // Migrate once, up front, so every downstream consumer (the
        // importer below) only ever sees a current-schema recipe and never
        // needs its own schemaVersion branch.
        let workspace = WorkspaceRecipeMigration.migrate(envelope.workspace)
        let windows = workspace.windows
        guard !windows.isEmpty else {
            return false
        }

        isLaunchingWorkspace = true
        defer { isLaunchingWorkspace = false }

        let config = configStore.current
        var launchedControllers: [MainWindowController] = []

        for (windowIndex, recipeWindow) in windows.enumerated() {
            let paneLayoutSeedFrame = MainWindowController.legacyAutosavedFrameForRestore(
                windowIndex: windowIndex,
                defaults: windowFrameDefaults
            )
                ?? MainWindowController.validatedPaneLayoutSeedFrameForRestore(recipeWindow.frame)
                ?? MainWindowController.defaultFrameForRestore()
            let layoutContext = MainWindowController.initialPaneLayoutContextForRestore(
                initialFrame: paneLayoutSeedFrame,
                config: config,
                recipeSidebar: recipeWindow.sidebar
            )
            var importedState = WorkspaceRecipeImporter.makeWorklanes(
                from: recipeWindow,
                restoreDraftWindow: envelope.restoreDraftWindow(forWindowID: recipeWindow.id),
                windowID: WindowID(recipeWindow.id),
                layoutContext: layoutContext,
                processEnvironment: ProcessInfo.processInfo.environment,
                agentTeamsEnabled: config.agentTeams.enabled
            )
            sessionScrollback.prepareRestoredPanes(in: &importedState, from: recipeWindow)
            let controller = makeWindowController(
                windowID: WindowID(recipeWindow.id),
                initialWorkspaceState: importedState,
                initialPaneLayoutFrame: paneLayoutSeedFrame
            )
            launchedControllers.append(controller)
        }

        guard !launchedControllers.isEmpty else {
            return false
        }

        let activeControllerID = workspace.activeWindowID
        let activeController = activeControllerID.flatMap { activeID in
            launchedControllers.first { $0.windowID.rawValue == activeID }
        } ?? launchedControllers.first

        for controller in launchedControllers {
            controller.showWindow(nil)
        }

        activeController?.window.makeKeyAndOrderFront(nil)
        return true
    }

    @objc
    private func windowDidBecomeKey(_ notification: Notification) {
        guard let window = notification.object as? NSWindow else {
            return
        }

        guard let controller = windowControllers.values.first(where: { $0.window === window }) else {
            return
        }

        lastKeyWindowControllerID = ObjectIdentifier(controller)
        applyAuxiliaryWindowTheme()
    }

    func windowController(containingWorklane worklaneID: WorklaneID) -> MainWindowController? {
        windowControllers.values.first { $0.containsWorklane(worklaneID) }
    }

    func windowController(containingPane paneID: PaneID) -> MainWindowController? {
        windowControllers.values.first { $0.containsPane(paneID) }
    }

    /// The window holding the pane when no other live pane has the same ID. A restored session
    /// can repeat a pane ID, and then the ID alone does not say which pane is meant.
    func windowController(containingOnlyPane paneID: PaneID) -> MainWindowController? {
        let owners = windowControllers.values.flatMap { controller in
            controller.discoveryWorkspaceState.worklanes
                .flatMap(\.allPanes)
                .filter { $0.id == paneID }
                .map { _ in controller }
        }
        return owners.count == 1 ? owners[0] : nil
    }

    func orderedWindowControllersForDiscovery() -> [MainWindowController] {
        windowControllers.values.sorted { lhs, rhs in
            lhs.windowOrder < rhs.windowOrder
        }
    }

    private func notificationTargetController(
        windowID: WindowID?,
        worklaneID: WorklaneID,
        paneID: PaneID
    ) -> MainWindowController? {
        windowID.flatMap(windowController(with:))
            .flatMap { controller in
                controller.containsPane(worklaneID: worklaneID, paneID: paneID) ? controller : nil
            }
            ?? windowController(containingPane: paneID)
            ?? windowControllers.values.first {
                $0.containsPane(worklaneID: worklaneID, paneID: paneID)
            }
    }

    func navigateToNotification(windowID: WindowID?, worklaneID: WorklaneID, paneID: PaneID) {
        guard let target = notificationTargetController(
            windowID: windowID,
            worklaneID: worklaneID,
            paneID: paneID
        ) else { return }
        let resolvedWorklaneID = target.worklaneID(containing: paneID) ?? worklaneID
        target.navigateToPane(worklaneID: resolvedWorklaneID, paneID: paneID)
    }

    /// Answers an agent notification's inline Reply. A stale reply types
    /// nothing and opens the pane instead, so the user sees what changed.
    func replyToNotification(
        _ reply: String,
        token: String?,
        windowID: WindowID?,
        worklaneID: WorklaneID,
        paneID: PaneID
    ) {
        let target = notificationTargetController(windowID: windowID, worklaneID: worklaneID, paneID: paneID)
        let outcome = target?.deliverAgentNotificationReply(reply, paneID: paneID, token: token)
            ?? .stale(.paneGone)
        switch outcome {
        case .delivered(let resolvedWorklaneID):
            if let target {
                notificationStore.resolve(windowID: target.windowID, worklaneID: resolvedWorklaneID, paneID: paneID)
            }
        case .emptyReply:
            Self.notificationReplyLogger.info(
                "Ignored empty notification reply for pane \(paneID.rawValue, privacy: .public)"
            )
        case .stale(let reason):
            Self.notificationReplyLogger.notice(
                "Notification reply not typed into pane \(paneID.rawValue, privacy: .public): \(reason.rawValue, privacy: .public); jumping to pane"
            )
            navigateToNotification(windowID: windowID, worklaneID: worklaneID, paneID: paneID)
        }
    }

    func deliverPaneNotification(_ request: PaneNotificationRequest) {
        paneNotificationCoordinator.deliver(request)
    }

    @discardableResult
    func createGridWindow(
        inheritingFrom sourceController: MainWindowController,
        sourcePaneID: PaneID,
        rows: Int,
        columns: Int,
        command: String?,
        includeSource: Bool,
        focus: GridFocus
    ) throws -> GridApplicationResult? {
        let destinationWindowID = makeWindowID()
        guard let workspaceState = sourceController.gridWindowWorkspaceState(
            inheritingFrom: sourcePaneID,
            destinationWindowID: destinationWindowID
        ),
              let destinationWorklaneID = workspaceState.activeWorklaneID,
              let destinationPaneID = workspaceState.worklanes
                .first(where: { $0.id == destinationWorklaneID })?
                .focusedPaneID else {
            return nil
        }

        let destinationController = makeWindowController(
            windowID: destinationWindowID,
            initialWorkspaceState: workspaceState
        )
        destinationController.showSplitOutWindow(cascadingFrom: sourceController.window.frame)
        destinationController.focusPane(id: destinationPaneID, in: destinationWorklaneID)
        let result = try destinationController.applyGrid(
            sourcePaneID: destinationPaneID,
            rows: rows,
            columns: columns,
            command: command,
            includeSource: includeSource,
            focus: focus
        )
        if includeSource, let command {
            _ = destinationController.submitCommand(command, to: result.sourcePaneID)
        }
        scheduleWorkspaceSnapshotSave()
        return result
    }

    func windowController(with windowID: WindowID) -> MainWindowController? {
        windowControllers.values.first { $0.windowID == windowID }
    }

    private func reportRestoreError(_ message: String, error: Error? = nil) {
        if let error {
            let errorDescription = String(describing: error)
            Self.logger.error("\(message, privacy: .public): \(errorDescription, privacy: .public)")
            restoreErrorReporter?("\(message): \(errorDescription)")
        } else {
            Self.logger.error("\(message, privacy: .public)")
            restoreErrorReporter?(message)
        }
    }

    var windowControllerCount: Int {
        windowControllers.count
    }

    func isLastRegisteredWindow(_ controller: MainWindowController) -> Bool {
        windowControllers.count == 1 && windowControllers[ObjectIdentifier(controller)] != nil
    }

    #if DEBUG
    var aboutWindow: NSWindow? {
        aboutWindowController?.window
    }

    var licensesWindow: NSWindow? {
        licensesWindowController?.window
    }

    var windowControllersForTesting: [MainWindowController] {
        windowControllers.values.sorted { lhs, rhs in
            lhs.window.windowNumber < rhs.window.windowNumber
        }
    }

    var settingsWindow: NSWindow? {
        keyWindowController?.settingsWindow
    }

    var firstWindowController: MainWindowController? {
        windowControllers.values.first
    }
    #endif
}

extension AppDelegate: NSMenuItemValidation {
    func validateMenuItem(_ menuItem: NSMenuItem) -> Bool {
        if menuItem.action == #selector(checkForUpdates(_:)) {
            return appUpdateController.canCheckForUpdates
        }

        if menuItem.action == #selector(toggleTerminalFrameMeter(_:)) {
            menuItem.state = TerminalFrameMeter.shared.isEnabled ? .on : .off
            return true
        }

        if menuItem.action == #selector(toggleMainWindowFullScreen(_:)) {
            guard let controller = windowControllers.values.first(where: { $0.window.isKeyWindow }) else {
                return false
            }
            menuItem.title = controller.window.styleMask.contains(.fullScreen)
                ? "Exit Full Screen"
                : "Enter Full Screen"
            return true
        }

        return true
    }
}

extension AppDelegate: UNUserNotificationCenterDelegate {
    nonisolated func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        didReceive response: UNNotificationResponse
    ) async {
        typealias Key = AgentNotificationIdentifiers.UserInfoKey
        let userInfo = response.notification.request.content.userInfo
        let actionIdentifier = response.actionIdentifier
        guard let worklaneRaw = userInfo[Key.worklaneID] as? String,
              let paneRaw = userInfo[Key.paneID] as? String else {
            return
        }
        let windowIDRaw = userInfo[Key.windowID] as? String
        let replyToken = userInfo[Key.replyToken] as? String
        let replyText = actionIdentifier == AgentNotificationIdentifiers.Action.reply
            ? (response as? UNTextInputNotificationResponse)?.userText
            : nil
        let shouldJump = actionIdentifier == UNNotificationDefaultActionIdentifier
            || actionIdentifier == AgentNotificationIdentifiers.Action.jump

        await MainActor.run {
            let windowID = windowIDRaw.map(WindowID.init)
            let worklaneID = WorklaneID(worklaneRaw)
            let paneID = PaneID(paneRaw)
            if let replyText {
                self.replyToNotification(
                    replyText,
                    token: replyToken,
                    windowID: windowID,
                    worklaneID: worklaneID,
                    paneID: paneID
                )
            } else if shouldJump {
                self.navigateToNotification(
                    windowID: windowID,
                    worklaneID: worklaneID,
                    paneID: paneID
                )
            }
        }
    }

    nonisolated func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        willPresent notification: UNNotification
    ) async -> UNNotificationPresentationOptions {
        [.banner, .sound]
    }
}

enum QuitConfirmationPolicy {
    /// External quit (osascript / brew / other process) should skip the confirm sheet
    /// when the app only has idle session history — not when a process is still running.
    static func shouldBypassPromptForExternalQuit(
        isExternalQuitRequest: Bool,
        anyPaneHasRunningProcess: Bool
    ) -> Bool {
        isExternalQuitRequest && !anyPaneHasRunningProcess
    }

    static func isExternalSender(senderPID: pid_t, currentPID: pid_t) -> Bool {
        senderPID != 0 && senderPID != currentPID
    }

    static func isExternalApplicationQuitRequest(
        appleEvent: NSAppleEventDescriptor?,
        currentPID: pid_t
    ) -> Bool {
        guard let appleEvent,
              appleEvent.eventClass == AEEventClass(kCoreEventClass),
              appleEvent.eventID == AEEventID(kAEQuitApplication)
        else {
            return false
        }

        guard let senderPIDDescriptor = appleEvent.attributeDescriptor(forKeyword: keySenderPIDAttr) else {
            return false
        }

        return isExternalSender(senderPID: senderPIDDescriptor.int32Value, currentPID: currentPID)
    }
}
