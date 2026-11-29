import XCTest
@testable import Zentty

@MainActor
final class PassiveServerDetectionTests: XCTestCase {
    func test_snapshot_includesPaneRootPIDInScannerContext() throws {
        let store = WorklaneStore()
        let paneID = try XCTUnwrap(store.activeWorklane?.paneStripState.focusedPaneID)

        applyPaneContext(path: "/tmp/project", paneID: paneID, to: store)
        applyRootPID(4242, paneID: paneID, to: store)

        let snapshot = PassiveServerDetectionSnapshot(worklanes: store.worklanes)

        let context = try XCTUnwrap(snapshot.contexts.single)
        let pane = try XCTUnwrap(context.scanner.panes.single)
        XCTAssertEqual(pane.paneID, paneID)
        XCTAssertEqual(pane.workingDirectory, "/tmp/project")
        XCTAssertNil(pane.repositoryRoot)
        XCTAssertEqual(pane.shellPID, 4242)
    }

    func test_snapshot_includesRepositoryRootInScannerContext() throws {
        let store = WorklaneStore()
        let paneID = try XCTUnwrap(store.activeWorklane?.paneStripState.focusedPaneID)

        applyPaneContext(path: "/tmp/project/frontend", paneID: paneID, to: store)
        store.updateGitContext(
            paneID: paneID,
            gitContext: PaneGitContext(
                workingDirectory: "/tmp/project/frontend",
                repositoryRoot: "/tmp/project",
                reference: .branch("main")
            )
        )

        let snapshot = PassiveServerDetectionSnapshot(worklanes: store.worklanes)

        let context = try XCTUnwrap(snapshot.contexts.single)
        let pane = try XCTUnwrap(context.scanner.panes.single)
        XCTAssertEqual(pane.workingDirectory, "/tmp/project/frontend")
        XCTAssertEqual(pane.repositoryRoot, "/tmp/project")
    }

    func test_snapshot_continuesPollingWhileLocalPaneCommandIsRunning() throws {
        let store = WorklaneStore()
        let paneID = try XCTUnwrap(store.activeWorklane?.paneStripState.focusedPaneID)

        applyPaneContext(path: "/tmp/project", paneID: paneID, to: store)
        applyShellActivity(.commandRunning, paneID: paneID, to: store)

        let snapshot = PassiveServerDetectionSnapshot(worklanes: store.worklanes)

        XCTAssertTrue(snapshot.shouldContinuePolling)
    }

    func test_snapshot_stopsPollingWhenLocalPaneReturnsToPrompt() throws {
        let store = WorklaneStore()
        let paneID = try XCTUnwrap(store.activeWorklane?.paneStripState.focusedPaneID)

        applyPaneContext(path: "/tmp/project", paneID: paneID, to: store)
        applyShellActivity(.promptIdle, paneID: paneID, to: store)

        let snapshot = PassiveServerDetectionSnapshot(worklanes: store.worklanes)

        XCTAssertFalse(snapshot.shouldContinuePolling)
    }

    func test_snapshot_excludesRemotePaneFromPassiveDetection() throws {
        let store = WorklaneStore()
        let paneID = try XCTUnwrap(store.activeWorklane?.paneStripState.focusedPaneID)

        applyPaneContext(scope: .remote, path: "/tmp/project", paneID: paneID, to: store)
        applyShellActivity(.commandRunning, paneID: paneID, to: store)

        let snapshot = PassiveServerDetectionSnapshot(worklanes: store.worklanes)

        XCTAssertTrue(snapshot.contexts.isEmpty)
        XCTAssertFalse(snapshot.shouldContinuePolling)
    }

    func test_snapshot_tracksWorklanesWithoutPassiveDetectionContexts() throws {
        let localStore = WorklaneStore()
        let localWorklaneID = localStore.worklanes[0].id
        let localPaneID = try XCTUnwrap(localStore.activeWorklane?.paneStripState.focusedPaneID)
        applyPaneContext(path: "/tmp/project", paneID: localPaneID, to: localStore)

        let remoteStore = WorklaneStore()
        let remotePaneID = try XCTUnwrap(remoteStore.activeWorklane?.paneStripState.focusedPaneID)
        applyPaneContext(scope: .remote, path: "/tmp/remote-project", paneID: remotePaneID, to: remoteStore)

        let remoteWorklane = WorklaneState(
            id: WorklaneID("worklane-remote"),
            title: "Remote",
            paneStripState: remoteStore.worklanes[0].paneStripState,
            auxiliaryStateByPaneID: remoteStore.worklanes[0].auxiliaryStateByPaneID
        )

        let snapshot = PassiveServerDetectionSnapshot(worklanes: [localStore.worklanes[0], remoteWorklane])

        XCTAssertEqual(snapshot.contexts.map(\.worklaneID), [localWorklaneID])
        XCTAssertEqual(snapshot.worklaneIDsWithoutContexts, [WorklaneID("worklane-remote")])
    }

    func test_snapshot_propagatesLocalAgentPIDsAcrossWorklanesAndPanesWithoutShellContext() throws {
        let agentStore = WorklaneStore()
        let agentPaneID = try XCTUnwrap(agentStore.activeWorklane?.paneStripState.focusedPaneID)
        var agentWorklane = agentStore.worklanes[0]
        // Intentionally omit shellContext so this pane is absent from scanner.panes,
        // verifying its local agent PIDs still exclude sockets in other worklanes.
        var agentRaw = PaneRawState()
        agentRaw.foregroundAgentSnapshot = PaneForegroundAgentSnapshot(
            agent: PaneForegroundAgent(tool: .claudeCode, pid: 2001, launchPIDs: [2001]),
            foregroundPIDs: [2001]
        )
        agentRaw.agentMetadata = PaneAgentMetadata(tool: .claudeCode, sessionID: "root", pid: 2002)
        agentWorklane.auxiliaryStateByPaneID[agentPaneID] = PaneAuxiliaryState(raw: agentRaw)

        let peerStore = WorklaneStore()
        let peerPaneID = try XCTUnwrap(peerStore.activeWorklane?.paneStripState.focusedPaneID)
        applyPaneContext(path: "/tmp/project", paneID: peerPaneID, to: peerStore)
        let peerWorklane = WorklaneState(
            id: WorklaneID("worklane-peer"),
            title: "Peer",
            paneStripState: peerStore.worklanes[0].paneStripState,
            auxiliaryStateByPaneID: peerStore.worklanes[0].auxiliaryStateByPaneID
        )

        let snapshot = PassiveServerDetectionSnapshot(worklanes: [agentWorklane, peerWorklane])

        let peerContext = try XCTUnwrap(snapshot.contexts.first { $0.worklaneID == WorklaneID("worklane-peer") })
        XCTAssertEqual(peerContext.scanner.excludedAgentPIDs, [2001, 2002])
    }

    func test_snapshot_ignoresRemoteAndSSHPaneAgentPIDs() throws {
        let sshStore = WorklaneStore()
        let sshPaneID = try XCTUnwrap(sshStore.activeWorklane?.paneStripState.focusedPaneID)
        applyPaneContext(scope: .local, path: "/tmp/project", paneID: sshPaneID, to: sshStore)
        var sshWorklane = sshStore.worklanes[0]
        sshWorklane.auxiliaryStateByPaneID[sshPaneID]?.raw.foregroundSSHDestination = SSHDestination(
            target: "prod"
        )
        sshWorklane.auxiliaryStateByPaneID[sshPaneID]?.raw.agentMetadata = PaneAgentMetadata(
            tool: .claudeCode,
            sessionID: "remote-ssh",
            pid: 7777
        )

        let remoteStore = WorklaneStore()
        let remotePaneID = try XCTUnwrap(remoteStore.activeWorklane?.paneStripState.focusedPaneID)
        applyPaneContext(scope: .remote, path: "/srv/app", paneID: remotePaneID, to: remoteStore)
        var remoteWorklane = WorklaneState(
            id: WorklaneID("worklane-remote"),
            title: "Remote",
            paneStripState: remoteStore.worklanes[0].paneStripState,
            auxiliaryStateByPaneID: remoteStore.worklanes[0].auxiliaryStateByPaneID
        )
        remoteWorklane.auxiliaryStateByPaneID[remotePaneID]?.raw.agentMetadata = PaneAgentMetadata(
            tool: .claudeCode,
            sessionID: "remote-shell",
            pid: 8888
        )

        XCTAssertTrue(sshWorklane.auxiliaryStateByPaneID[sshPaneID]?.raw.agentProcessIDs.isEmpty == true)
        XCTAssertTrue(remoteWorklane.auxiliaryStateByPaneID[remotePaneID]?.raw.agentProcessIDs.isEmpty == true)

        let snapshot = PassiveServerDetectionSnapshot(worklanes: [sshWorklane, remoteWorklane])
        let sshContext = try XCTUnwrap(snapshot.contexts.single)
        XCTAssertTrue(sshContext.scanner.excludedAgentPIDs.isEmpty)
    }

    func test_dockerCadenceRunsImmediatelyThenEveryConfiguredRunningPoll() {
        var cadence = PassiveServerDetectionDockerCadence(pollEveryRunningScanCount: 3)

        XCTAssertTrue(cadence.shouldDiscoverDocker())
        XCTAssertFalse(cadence.shouldDiscoverDocker())
        XCTAssertFalse(cadence.shouldDiscoverDocker())
        XCTAssertTrue(cadence.shouldDiscoverDocker())
        XCTAssertFalse(cadence.shouldDiscoverDocker())
    }

    func test_dockerCadenceRetriesOnNextScanAfterLosingToAnInFlightQuery() {
        var cadence = PassiveServerDetectionDockerCadence(pollEveryRunningScanCount: 3)
        XCTAssertTrue(cadence.shouldDiscoverDocker())

        cadence.recordDockerOutcome(.skipped(.queryInFlight))

        XCTAssertTrue(cadence.needsDockerRetry, "the loop must stay alive for the retry")
        XCTAssertTrue(cadence.shouldDiscoverDocker())
        cadence.recordDockerOutcome(.containers([]))
        XCTAssertFalse(cadence.needsDockerRetry)

        // Back on the regular cadence, counted from the retry.
        XCTAssertFalse(cadence.shouldDiscoverDocker())
        cadence.recordDockerOutcome(nil)
        XCTAssertFalse(cadence.shouldDiscoverDocker())
        cadence.recordDockerOutcome(nil)
        XCTAssertTrue(cadence.shouldDiscoverDocker())
    }

    func test_dockerCadenceBoundsConsecutiveInFlightRetries() {
        var cadence = PassiveServerDetectionDockerCadence(pollEveryRunningScanCount: 3, maximumInFlightRetries: 2)
        XCTAssertTrue(cadence.shouldDiscoverDocker())

        cadence.recordDockerOutcome(.skipped(.queryInFlight))
        XCTAssertTrue(cadence.shouldDiscoverDocker())
        cadence.recordDockerOutcome(.skipped(.queryInFlight))
        XCTAssertTrue(cadence.shouldDiscoverDocker())
        cadence.recordDockerOutcome(.skipped(.queryInFlight))

        XCTAssertFalse(cadence.needsDockerRetry, "retries must stop after the maximum")
        XCTAssertFalse(cadence.shouldDiscoverDocker())

        // An answer resets the budget for the next time a poll loses a race.
        XCTAssertFalse(cadence.shouldDiscoverDocker())
        XCTAssertTrue(cadence.shouldDiscoverDocker())
        cadence.recordDockerOutcome(.unavailable)
        XCTAssertFalse(cadence.shouldDiscoverDocker())
        XCTAssertFalse(cadence.shouldDiscoverDocker())
        XCTAssertTrue(cadence.shouldDiscoverDocker())
        cadence.recordDockerOutcome(.skipped(.queryInFlight))
        XCTAssertTrue(cadence.needsDockerRetry)
    }

    func test_dockerCadenceDoesNotRetryOtherOutcomes() {
        for outcome: DockerContainerPollOutcome in [.skipped(.backingOff), .failed, .unavailable, .containers([])] {
            var cadence = PassiveServerDetectionDockerCadence(pollEveryRunningScanCount: 3)
            XCTAssertTrue(cadence.shouldDiscoverDocker())

            cadence.recordDockerOutcome(outcome)

            XCTAssertFalse(cadence.needsDockerRetry, "\(outcome)")
            XCTAssertFalse(cadence.shouldDiscoverDocker(), "\(outcome)")
        }
    }

    func test_resultTrackerAppliesInitialEmptyScannerResult() {
        var tracker = PassiveServerDetectionResultTracker()

        XCTAssertTrue(tracker.shouldApplyScannerResult(worklaneID: WorklaneID("worklane-main"), servers: []))
        XCTAssertFalse(tracker.shouldApplyScannerResult(worklaneID: WorklaneID("worklane-main"), servers: []))
    }

    func test_resultTrackerSkipsUnchangedScannerResultIgnoringUpdatedAt() throws {
        let store = WorklaneStore()
        let paneID = try XCTUnwrap(store.activeWorklane?.paneStripState.focusedPaneID)
        var tracker = PassiveServerDetectionResultTracker()

        let first = try detectedServer(origin: "http://localhost:3000", paneID: paneID, updatedAt: Date(timeIntervalSince1970: 100))
        let later = try detectedServer(origin: "http://localhost:3000", paneID: paneID, updatedAt: Date(timeIntervalSince1970: 200))

        XCTAssertTrue(tracker.shouldApplyScannerResult(worklaneID: WorklaneID("worklane-main"), servers: [first]))
        XCTAssertFalse(tracker.shouldApplyScannerResult(worklaneID: WorklaneID("worklane-main"), servers: [later]))
    }

    func test_resultTrackerAppliesWhenScannerResultChanges() throws {
        let store = WorklaneStore()
        let paneID = try XCTUnwrap(store.activeWorklane?.paneStripState.focusedPaneID)
        var tracker = PassiveServerDetectionResultTracker()

        let first = try detectedServer(origin: "http://localhost:3000", paneID: paneID, updatedAt: Date(timeIntervalSince1970: 100))
        let changed = try detectedServer(origin: "http://localhost:5173", paneID: paneID, updatedAt: Date(timeIntervalSince1970: 200))

        XCTAssertTrue(tracker.shouldApplyScannerResult(worklaneID: WorklaneID("worklane-main"), servers: [first]))
        XCTAssertTrue(tracker.shouldApplyScannerResult(worklaneID: WorklaneID("worklane-main"), servers: [changed]))
    }

    private func applyPaneContext(
        scope: PaneShellContextScope = .local,
        path: String,
        paneID: PaneID,
        to store: WorklaneStore
    ) {
        store.applyAgentStatusPayload(payload(
            paneID: paneID,
            signalKind: .paneContext,
            paneContext: PaneShellContext(
                scope: scope,
                path: path,
                home: "/tmp",
                user: "peter",
                host: "mac"
            )
        ))
    }

    private func applyRootPID(_ pid: Int32, paneID: PaneID, to store: WorklaneStore) {
        store.applyAgentStatusPayload(payload(
            paneID: paneID,
            signalKind: .paneRootPID,
            pid: pid,
            pidEvent: .attach
        ))
    }

    private func applyShellActivity(
        _ state: PaneShellActivityState,
        paneID: PaneID,
        to store: WorklaneStore
    ) {
        store.applyAgentStatusPayload(payload(
            paneID: paneID,
            signalKind: .shellState,
            shellActivityState: state
        ))
    }

    private func payload(
        paneID: PaneID,
        signalKind: AgentSignalKind,
        shellActivityState: PaneShellActivityState? = nil,
        pid: Int32? = nil,
        pidEvent: AgentPIDSignalEvent? = nil,
        paneContext: PaneShellContext? = nil
    ) -> AgentStatusPayload {
        AgentStatusPayload(
            worklaneID: WorklaneID("worklane-main"),
            paneID: paneID,
            signalKind: signalKind,
            state: nil,
            shellActivityState: shellActivityState,
            pid: pid,
            pidEvent: pidEvent,
            paneContext: paneContext,
            origin: .shell,
            toolName: nil,
            text: nil,
            artifactKind: nil,
            artifactLabel: nil,
            artifactURL: nil
        )
    }

    private func detectedServer(
        origin: String,
        paneID: PaneID?,
        updatedAt: Date
    ) throws -> DetectedServer {
        let url = try XCTUnwrap(URL(string: origin))
        return DetectedServer(
            id: "scanner:\(origin)",
            origin: origin,
            url: url,
            display: origin,
            worklaneID: WorklaneID("worklane-main"),
            paneID: paneID,
            source: .scanner,
            ports: [try XCTUnwrap(url.port)],
            confidence: .cwd,
            updatedAt: updatedAt
        )
    }
}

private extension Array {
    var single: Element? {
        count == 1 ? self[0] : nil
    }
}
