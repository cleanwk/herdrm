import Foundation
import HerdrKit
import SwiftUI

enum ConnectionState: Equatable {
    case idle
    case connecting
    case connected(version: String)
    case failed(String)
}

/// Global pane identity: pane ids like "w1:p1" collide across devices.
struct PaneRef: Hashable {
    let deviceID: UUID
    let paneID: String
}

struct SpaceRef: Hashable {
    let deviceID: UUID
    let workspaceID: String
}

struct TabRef: Hashable {
    let deviceID: UUID
    let tabID: String
}

/// Live state for one device's herdr session.
struct DeviceSessionState {
    var connection: ConnectionState = .idle
    var agents: [AgentInfo] = []
    var workspaces: [WorkspaceInfo] = []
    var tabs: [TabInfo] = []
    var panes: [PaneInfo] = []
    var layouts: [PaneLayoutSnapshot] = []
    var agentKinds: [String] = []
    var installedAgentKinds: [String] = []
}

struct SSHAuthenticationRequest: Identifiable {
    let deviceID: UUID
    let target: String

    var id: UUID { deviceID }
}

@MainActor
final class AppModel: ObservableObject {
    @Published var devices: [Device]
    /// All devices stay connected in parallel; this only filters the sidebar.
    @Published var deviceFilter: UUID?
    @Published var sessions: [UUID: DeviceSessionState] = [:]
    @Published var selectedSpace: SpaceRef?
    @Published var selectedTab: TabRef?
    @Published var selectedPane: PaneRef?

    @Published var showAddDevice = false
    @Published var showNewAgent = false
    @Published var showNewSpace = false
    @Published var showSearch = false
    /// In-window device panel (NSPopover crashes in ViewBridge on macOS 26+ betas).
    @Published var showDevicePanel = false
    @Published var deviceToEdit: Device?
    @Published var sshAuthenticationRequest: SSHAuthenticationRequest?
    @Published var spaceToRename: SpaceEntry?
    @Published var tabToRename: TabEntry?
    /// Transient action failures: shown as an alert, never by tearing down sessions.
    @Published var actionError: String?

    /// A pending destructive close, confirmed via alert before running.
    struct CloseRequest {
        let title: String
        let message: String
        let perform: () -> Void
    }
    @Published var closeRequest: CloseRequest?

    private let store = DeviceStore()
    private var services: [UUID: HerdrService] = [:]
    private var sessionTasks: [UUID: Task<Void, Never>] = [:]
    private var refreshDebounces: [UUID: Task<Void, Never>] = [:]
    private var previousStatuses: [UUID: [String: AgentStatus]] = [:]

    init() {
        devices = DeviceStore().load()
    }

    // MARK: - Derived state

    func device(_ id: UUID) -> Device? {
        devices.first { $0.id == id }
    }

    func session(_ id: UUID) -> DeviceSessionState {
        sessions[id] ?? DeviceSessionState()
    }

    var filteredDevice: Device? {
        deviceFilter.flatMap(device)
    }

    private var devicesInScope: [Device] {
        if let filtered = filteredDevice { return [filtered] }
        return devices
    }

    /// Aggregate connection state for the current scope (footer dot, hints).
    var connection: ConnectionState {
        let states = devicesInScope.map { session($0.id).connection }
        if let failed = states.first(where: { if case .failed = $0 { return true }; return false }) {
            return failed
        }
        if states.contains(.connecting) { return .connecting }
        if !states.isEmpty, states.allSatisfy({ if case .connected = $0 { return true }; return false }) {
            return .connected(version: "")
        }
        return states.isEmpty ? .idle : .connecting
    }

    struct AgentEntry: Identifiable {
        let device: Device
        let agent: AgentInfo

        var id: String { "\(device.id.uuidString)-\(agent.paneID)" }
        var ref: PaneRef { PaneRef(deviceID: device.id, paneID: agent.paneID) }
    }

    struct SpaceEntry: Identifiable {
        let device: Device
        let workspace: WorkspaceInfo

        var id: String { "\(device.id.uuidString)-\(workspace.workspaceID)" }
        var ref: SpaceRef { SpaceRef(deviceID: device.id, workspaceID: workspace.workspaceID) }
    }

    struct TabEntry: Identifiable {
        let device: Device
        let tab: TabInfo

        var id: String { "\(device.id.uuidString)-\(tab.tabID)" }
        var ref: TabRef { TabRef(deviceID: device.id, tabID: tab.tabID) }
    }

    var visibleSpaces: [SpaceEntry] {
        devicesInScope.flatMap { device in
            session(device.id).workspaces.map { SpaceEntry(device: device, workspace: $0) }
        }
    }

    /// Agents across the scope, filtered by selected space, status-bucket sorted.
    var visibleAgents: [AgentEntry] {
        var entries = devicesInScope.flatMap { device in
            session(device.id).agents.map { AgentEntry(device: device, agent: $0) }
        }
        if let space = selectedSpace {
            entries = entries.filter {
                $0.device.id == space.deviceID && $0.agent.workspaceID == space.workspaceID
            }
        }
        return entries.sorted {
            if $0.agent.status.sortBucket != $1.agent.status.sortBucket {
                return $0.agent.status.sortBucket < $1.agent.status.sortBucket
            }
            return ($0.agent.revision ?? 0) > ($1.agent.revision ?? 0)
        }
    }

    var scopeAgentCount: Int {
        devicesInScope.reduce(0) { $0 + session($1.id).agents.count }
    }

    var selectedEntry: AgentEntry? {
        guard let selected = selectedPane, let device = device(selected.deviceID) else { return nil }
        guard let agent = session(selected.deviceID).agents.first(where: { $0.paneID == selected.paneID })
        else { return nil }
        return AgentEntry(device: device, agent: agent)
    }

    func agentCount(in entry: SpaceEntry) -> Int {
        session(entry.device.id).agents.filter { $0.workspaceID == entry.workspace.workspaceID }.count
    }

    func spaceName(deviceID: UUID, workspaceID: String) -> String {
        session(deviceID).workspaces.first { $0.workspaceID == workspaceID }?.label ?? workspaceID
    }

    func paneInfo(_ ref: PaneRef) -> PaneInfo? {
        session(ref.deviceID).panes.first { $0.paneID == ref.paneID }
    }

    func paneTitle(_ ref: PaneRef) -> String {
        if let pane = paneInfo(ref) { return pane.title }
        if let agent = session(ref.deviceID).agents.first(where: { $0.paneID == ref.paneID }) {
            return agent.title
        }
        return ref.paneID
    }

    /// Workspace shown in the detail pane: the sidebar space filter, or the
    /// workspace that owns the selected pane/agent.
    var presentedSpace: SpaceRef? {
        if let selectedSpace { return selectedSpace }
        if let pane = selectedPane, let info = paneInfo(pane) {
            return SpaceRef(deviceID: pane.deviceID, workspaceID: info.workspaceID)
        }
        if let entry = selectedEntry {
            return SpaceRef(deviceID: entry.device.id, workspaceID: entry.agent.workspaceID)
        }
        return nil
    }

    var presentedSpaceEntry: SpaceEntry? {
        guard let space = presentedSpace, let device = device(space.deviceID),
              let workspace = session(space.deviceID).workspaces.first(where: { $0.workspaceID == space.workspaceID })
        else { return nil }
        return SpaceEntry(device: device, workspace: workspace)
    }

    func tabs(in space: SpaceRef) -> [TabInfo] {
        let listed = session(space.deviceID).tabs
            .filter { $0.workspaceID == space.workspaceID }
            .sorted { ($0.number ?? 0) < ($1.number ?? 0) }
        if !listed.isEmpty { return listed }

        let grouped = Dictionary(
            grouping: session(space.deviceID).panes.filter { $0.workspaceID == space.workspaceID },
            by: { $0.tabID ?? $0.paneID }
        )
        return grouped.keys.sorted().enumerated().map { index, tabID in
            let panes = grouped[tabID] ?? []
            return TabInfo(
                tabID: tabID,
                workspaceID: space.workspaceID,
                number: index + 1,
                label: panes.first?.title ?? tabID,
                focused: panes.contains { $0.focused == true },
                paneCount: panes.count,
                agentStatusRaw: panes.map(\.status).sorted { $0.sortBucket < $1.sortBucket }.first?.rawValue
            )
        }
    }

    var presentedTab: TabInfo? {
        guard let space = presentedSpace else { return nil }
        let tabs = tabs(in: space)
        if let selectedTab, selectedTab.deviceID == space.deviceID,
           let match = tabs.first(where: { $0.tabID == selectedTab.tabID }) {
            return match
        }
        return tabs.first { $0.focused == true } ?? tabs.first
    }

    var presentedTabEntry: TabEntry? {
        guard let tab = presentedTab, let space = presentedSpace, let device = device(space.deviceID)
        else { return nil }
        return TabEntry(device: device, tab: tab)
    }

    func panes(in tab: TabRef) -> [PaneInfo] {
        session(tab.deviceID).panes.filter { $0.tabID == tab.tabID }
    }

    func layout(for tab: TabRef) -> PaneLayoutSnapshot {
        let state = session(tab.deviceID)
        if let match = state.layouts.first(where: { $0.tabID == tab.tabID }), !match.panes.isEmpty {
            return match
        }
        let paneIDs = panes(in: tab).map(\.paneID)
        let workspaceID = state.tabs.first { $0.tabID == tab.tabID }?.workspaceID
            ?? state.panes.first { $0.tabID == tab.tabID }?.workspaceID
            ?? ""
        return .synthesized(
            workspaceID: workspaceID,
            tabID: tab.tabID,
            paneIDs: paneIDs,
            focusedPaneID: selectedPane?.deviceID == tab.deviceID ? selectedPane?.paneID : nil
        )
    }

    /// Show device badges only when more than one device is configured.
    var showsDeviceBadges: Bool {
        devices.count > 1
    }

    // MARK: - Selection

    func selectSpace(_ ref: SpaceRef?) {
        selectedSpace = ref
        guard let ref else { return }
        if let entry = selectedEntry,
           entry.device.id == ref.deviceID && entry.agent.workspaceID == ref.workspaceID {
            selectedTab = TabRef(deviceID: entry.device.id, tabID: entry.agent.tabID)
            return
        }
        focusFirstTab(in: ref)
    }

    func selectAgent(_ entry: AgentEntry) {
        selectedPane = entry.ref
        selectedTab = TabRef(deviceID: entry.device.id, tabID: entry.agent.tabID)
        if let space = selectedSpace,
           space.deviceID != entry.device.id || space.workspaceID != entry.agent.workspaceID {
            selectedSpace = nil
        }
    }

    func selectTab(_ ref: TabRef, focusRemote: Bool = true) {
        selectedTab = ref
        if let tab = session(ref.deviceID).tabs.first(where: { $0.tabID == ref.tabID }) {
            if let space = selectedSpace,
               space.deviceID != ref.deviceID || space.workspaceID != tab.workspaceID {
                selectedSpace = SpaceRef(deviceID: ref.deviceID, workspaceID: tab.workspaceID)
            }
        }
        let layout = layout(for: ref)
        let paneID = layout.focusedPaneID
            ?? layout.panes.first?.paneID
            ?? panes(in: ref).first?.paneID
        if let paneID {
            selectedPane = PaneRef(deviceID: ref.deviceID, paneID: paneID)
        }
        guard focusRemote, let device = device(ref.deviceID) else { return }
        Task {
            try? await service(for: device).focusTab(tabID: ref.tabID)
        }
    }

    func selectPane(_ ref: PaneRef) {
        selectedPane = ref
        if let info = paneInfo(ref), let tabID = info.tabID {
            selectedTab = TabRef(deviceID: ref.deviceID, tabID: tabID)
        }
    }

    private func focusFirstTab(in space: SpaceRef) {
        let tabs = tabs(in: space)
        let active = session(space.deviceID).workspaces
            .first { $0.workspaceID == space.workspaceID }?.activeTabID
        let tabID = active
            ?? tabs.first { $0.focused == true }?.tabID
            ?? tabs.first?.tabID
        if let tabID {
            selectTab(TabRef(deviceID: space.deviceID, tabID: tabID), focusRemote: false)
        } else {
            selectedTab = nil
            selectedPane = visibleAgents.first?.ref
        }
    }

    func setDeviceFilter(_ id: UUID?) {
        deviceFilter = id
        if let id, let space = selectedSpace, space.deviceID != id {
            selectedSpace = nil
        }
        if let id, let tab = selectedTab, tab.deviceID != id {
            selectedTab = nil
        }
        if let id, let entry = selectedEntry, entry.device.id != id {
            selectedPane = visibleAgents.first?.ref
            if let pane = selectedPane, let tabID = paneInfo(pane)?.tabID
                ?? session(pane.deviceID).agents.first(where: { $0.paneID == pane.paneID })?.tabID {
                selectedTab = TabRef(deviceID: pane.deviceID, tabID: tabID)
            }
        }
    }

    /// Jump target used by notification clicks.
    func reveal(_ ref: PaneRef) {
        if let filter = deviceFilter, filter != ref.deviceID {
            deviceFilter = nil
        }
        selectedSpace = nil
        selectedPane = ref
        if let info = paneInfo(ref), let tabID = info.tabID {
            selectedTab = TabRef(deviceID: ref.deviceID, tabID: tabID)
        } else if let agent = session(ref.deviceID).agents.first(where: { $0.paneID == ref.paneID }) {
            selectedTab = TabRef(deviceID: ref.deviceID, tabID: agent.tabID)
        }
    }

    private func reconcileSelection(deviceID: UUID) {
        if let space = selectedSpace, space.deviceID == deviceID,
           !session(deviceID).workspaces.contains(where: { $0.workspaceID == space.workspaceID }) {
            selectedSpace = nil
        }
        if let tab = selectedTab, tab.deviceID == deviceID,
           !session(deviceID).tabs.contains(where: { $0.tabID == tab.tabID }) {
            selectedTab = nil
        }
        let paneStillExists: Bool = {
            guard let selected = selectedPane, selected.deviceID == deviceID else { return true }
            return session(deviceID).panes.contains(where: { $0.paneID == selected.paneID })
                || session(deviceID).agents.contains(where: { $0.paneID == selected.paneID })
        }()
        if !paneStillExists {
            selectedPane = nil
        }
        if selectedTab == nil, let space = presentedSpace, space.deviceID == deviceID {
            focusFirstTab(in: space)
        } else if selectedPane == nil, let tab = selectedTab, tab.deviceID == deviceID {
            let paneID = layout(for: tab).visiblePanes.first?.paneID ?? panes(in: tab).first?.paneID
            if let paneID {
                selectedPane = PaneRef(deviceID: deviceID, paneID: paneID)
            }
        } else if selectedPane == nil {
            selectedPane = visibleAgents.first?.ref
        }
        if selectedTab == nil, let pane = selectedPane, pane.deviceID == deviceID {
            if let tabID = paneInfo(pane)?.tabID ?? session(deviceID).agents.first(where: { $0.paneID == pane.paneID })?.tabID {
                selectedTab = TabRef(deviceID: deviceID, tabID: tabID)
            }
        }
    }

    // MARK: - Lifecycle

    func start() {
        NotificationManager.shared.setup(model: self)
        for device in devices {
            startSession(device)
            probeOSIfNeeded(device)
        }
    }

    func service(for device: Device) -> HerdrService {
        if let service = services[device.id] { return service }
        let service = HerdrService(device: device)
        services[device.id] = service
        return service
    }

    /// Runs one device's session: connect, snapshot, event stream, and reconnect
    /// with exponential backoff (1s → 30s) whenever the connection drops.
    private func startSession(_ device: Device) {
        sessionTasks[device.id]?.cancel()
        if sessions[device.id] == nil { sessions[device.id] = DeviceSessionState() }
        let service = service(for: device)
        sessionTasks[device.id] = Task { [weak self] in
            var backoff: Double = 1
            while !Task.isCancelled {
                guard let self else { return }
                self.sessions[device.id]?.connection = .connecting
                do {
                    let pong = try await service.connect()
                    self.sessions[device.id]?.connection = .connected(version: pong.version)
                    backoff = 1
                    // retried on every successful connect until it sticks (a fresh
                    // device's first probes can fail before its host key is known)
                    if let current = self.device(device.id) {
                        self.probeOSIfNeeded(current)
                    }
                    await self.refresh(device.id)
                    if self.sessions[device.id]?.agentKinds.isEmpty ?? true {
                        let kinds = (try? await service.agentKinds()) ?? []
                        self.sessions[device.id]?.agentKinds = kinds
                        self.sessions[device.id]?.installedAgentKinds =
                            (try? await service.installedAgentKinds(from: kinds)) ?? []
                    }
                    let stream = try await service.events()
                    for try await _ in stream {
                        self.scheduleRefresh(device.id)
                    }
                } catch {
                    self.sessions[device.id]?.connection = .failed(error.localizedDescription)
                    if let target = device.sshTarget, Self.isSSHAuthenticationFailure(error) {
                        self.sshAuthenticationRequest = SSHAuthenticationRequest(
                            deviceID: device.id,
                            target: target
                        )
                        return
                    }
                }
                guard !Task.isCancelled else { return }
                try? await Task.sleep(nanoseconds: UInt64(backoff * 1_000_000_000))
                backoff = min(backoff * 2, 30)
            }
        }
    }

    private func stopSession(_ id: UUID) {
        sessionTasks[id]?.cancel()
        sessionTasks[id] = nil
        refreshDebounces[id]?.cancel()
        refreshDebounces[id] = nil
        previousStatuses[id] = nil
        let service = services[id]
        services[id] = nil
        sessions[id] = nil
        Task { await service?.disconnect() }
    }

    func addDevice(name: String, sshTarget: String) {
        let device = Device(name: name, kind: .ssh(target: sshTarget))
        devices.append(device)
        store.save(devices)
        startSession(device)
        probeOSIfNeeded(device)
        setDeviceFilter(device.id)
    }

    func saveSSHPassword(_ password: String, for request: SSHAuthenticationRequest) {
        guard !password.isEmpty,
              let device = device(request.deviceID),
              device.sshTarget == request.target
        else { return }
        do {
            try SSHCredentialStore.setPassword(password, for: device.id)
            sshAuthenticationRequest = nil
            stopSession(device.id)
            startSession(device)
            probeOSIfNeeded(device)
        } catch {
            actionError = error.localizedDescription
        }
    }

    /// Leaves the device disconnected but recoverable; the reconnect loop stopped at the prompt.
    func cancelSSHAuthentication(for request: SSHAuthenticationRequest) {
        sshAuthenticationRequest = nil
        sessions[request.deviceID]?.connection =
            .failed("Authentication cancelled — choose Reconnect to try again")
    }

    var hasReconnectableDevice: Bool {
        devicesInScope.contains { isFailed($0.id) }
    }

    func reconnectFailedDevices() {
        for device in devicesInScope where isFailed(device.id) {
            stopSession(device.id)
            startSession(device)
            probeOSIfNeeded(device)
        }
    }

    private func isFailed(_ deviceID: UUID) -> Bool {
        if case .failed = session(deviceID).connection { return true }
        return false
    }

    /// Renames a device and/or updates its SSH target (e.g. after an IP change).
    func updateDevice(_ id: UUID, name: String, sshTarget: String) {
        guard let index = devices.firstIndex(where: { $0.id == id }), !devices[index].isLocal else { return }
        let targetChanged = devices[index].sshTarget != sshTarget
        devices[index].name = name
        if targetChanged {
            removeSSHPassword(for: id)
            devices[index].kind = .ssh(target: sshTarget)
            devices[index].osID = nil
            stopSession(id)
            startSession(devices[index])
            probeOSIfNeeded(devices[index])
        }
        store.save(devices)
    }

    func removeDevice(_ device: Device) {
        guard !device.isLocal else { return }
        removeSSHPassword(for: device.id)
        if sshAuthenticationRequest?.deviceID == device.id { sshAuthenticationRequest = nil }
        stopSession(device.id)
        devices.removeAll { $0.id == device.id }
        store.save(devices)
        if deviceFilter == device.id { deviceFilter = nil }
        if selectedSpace?.deviceID == device.id { selectedSpace = nil }
        if selectedTab?.deviceID == device.id { selectedTab = nil }
        if selectedPane?.deviceID == device.id { selectedPane = visibleAgents.first?.ref }
    }

    // MARK: - Refresh

    func refresh(_ deviceID: UUID) async {
        guard let device = device(deviceID), let service = services[deviceID] else { return }
        do {
            let snapshot = try await service.snapshot()
            notifyTransitions(
                device: device,
                from: previousStatuses[deviceID] ?? [:],
                to: snapshot.agents,
                workspaces: snapshot.workspaces
            )
            previousStatuses[deviceID] = Dictionary(
                uniqueKeysWithValues: snapshot.agents.map { ($0.paneID, $0.status) }
            )
            sessions[deviceID]?.agents = snapshot.agents
            sessions[deviceID]?.workspaces = snapshot.workspaces
            sessions[deviceID]?.tabs = snapshot.tabs ?? []
            sessions[deviceID]?.panes = snapshot.panes ?? []
            sessions[deviceID]?.layouts = snapshot.layouts ?? []
            reconcileSelection(deviceID: deviceID)
        } catch {
            sessions[deviceID]?.connection = .failed(error.localizedDescription)
        }
    }

    private func scheduleRefresh(_ deviceID: UUID) {
        refreshDebounces[deviceID]?.cancel()
        refreshDebounces[deviceID] = Task {
            try? await Task.sleep(nanoseconds: 200_000_000)
            guard !Task.isCancelled else { return }
            await self.refresh(deviceID)
        }
    }

    /// Notifies when an agent newly becomes blocked (needs input) or done (finished
    /// while unwatched). Initial snapshots don't notify — only real transitions do.
    private func notifyTransitions(
        device: Device,
        from previous: [String: AgentStatus],
        to agents: [AgentInfo],
        workspaces: [WorkspaceInfo]
    ) {
        guard !previous.isEmpty else { return }
        for agent in agents {
            guard let old = previous[agent.paneID], old != agent.status else { continue }
            guard agent.status == .blocked || agent.status == .done else { continue }
            NotificationManager.shared.post(
                agent: agent,
                status: agent.status,
                deviceID: device.id,
                deviceName: device.name,
                spaceName: workspaces.first { $0.workspaceID == agent.workspaceID }?.label ?? agent.workspaceID
            )
        }
    }

    /// Sniffs the device OS once (for the OS brand icon) and persists it.
    private func probeOSIfNeeded(_ device: Device) {
        guard device.osID == nil, let target = device.sshTarget else { return }
        Task {
            guard let os = try? await SSHTunnel.probeOS(
                target: target,
                credentialID: device.id
            ) else { return }
            if let index = self.devices.firstIndex(where: { $0.id == device.id }) {
                self.devices[index].osID = os
                self.store.save(self.devices)
            }
        }
    }

    private static func isSSHAuthenticationFailure(_ error: Error) -> Bool {
        guard let herdrError = error as? HerdrError,
              case .tunnelFailed(let reason) = herdrError
        else { return false }
        return [
            "permission denied",
            "authentication failed",
            "too many authentication failures",
            "no supported authentication methods",
        ].contains { reason.localizedCaseInsensitiveContains($0) }
    }

    private func removeSSHPassword(for deviceID: UUID) {
        do {
            try SSHCredentialStore.removePassword(for: deviceID)
        } catch {
            actionError = error.localizedDescription
        }
    }

    // MARK: - Closing

    func requestCloseSpace(_ entry: SpaceEntry) {
        closeRequest = CloseRequest(
            title: "Close space \"\(entry.workspace.label)\" on \(entry.device.name)?",
            message: "All terminals and agents in this space will be closed."
        ) { [weak self] in
            guard let self else { return }
            Task {
                do {
                    try await self.service(for: entry.device)
                        .closeWorkspace(workspaceID: entry.workspace.workspaceID)
                    if self.selectedSpace == entry.ref { self.selectedSpace = nil }
                    if self.selectedTab?.deviceID == entry.device.id {
                        self.selectedTab = nil
                    }
                    await self.refresh(entry.device.id)
                } catch {
                    self.actionError = error.localizedDescription
                }
            }
        }
    }

    func requestClosePane(_ ref: PaneRef, name: String) {
        guard let device = device(ref.deviceID) else { return }
        closeRequest = CloseRequest(
            title: "Close \"\(name)\"?",
            message: "The pane and whatever is running inside it will be terminated."
        ) { [weak self] in
            guard let self else { return }
            Task {
                do {
                    try await self.service(for: device).closePane(paneID: ref.paneID)
                    if self.selectedPane == ref { self.selectedPane = nil }
                    await self.refresh(device.id)
                } catch {
                    self.actionError = error.localizedDescription
                }
            }
        }
    }

    func requestCloseTab(_ entry: TabEntry) {
        closeRequest = CloseRequest(
            title: "Close tab \"\(entry.tab.label)\"?",
            message: "Every pane in this tab will be closed. The last tab in a space cannot be closed."
        ) { [weak self] in
            guard let self else { return }
            Task {
                do {
                    try await self.service(for: entry.device).closeTab(tabID: entry.tab.tabID)
                    if self.selectedTab == entry.ref { self.selectedTab = nil }
                    await self.refresh(entry.device.id)
                } catch {
                    self.actionError = error.localizedDescription
                }
            }
        }
    }

    // MARK: - Actions

    func renameTab(_ entry: TabEntry, label: String) {
        let label = label.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !label.isEmpty, label != entry.tab.label else { return }
        Task {
            do {
                try await service(for: entry.device).renameTab(tabID: entry.tab.tabID, label: label)
                await refresh(entry.device.id)
            } catch {
                actionError = error.localizedDescription
            }
        }
    }

    func createTab(in space: SpaceRef, label: String? = nil) {
        guard let device = device(space.deviceID) else { return }
        Task {
            do {
                let created = try await service(for: device).createTabDetails(
                    workspaceID: space.workspaceID,
                    cwd: nil,
                    label: label
                )
                await refresh(device.id)
                if let tabID = created.tabID {
                    selectedTab = TabRef(deviceID: device.id, tabID: tabID)
                }
                selectedPane = PaneRef(deviceID: device.id, paneID: created.paneID)
            } catch {
                actionError = error.localizedDescription
            }
        }
    }

    func createTabInPresentedSpace() {
        guard let space = presentedSpace else {
            showNewSpace = true
            return
        }
        createTab(in: space)
    }

    func splitPane(_ ref: PaneRef, direction: SplitDirection) {
        guard let device = device(ref.deviceID) else { return }
        Task {
            do {
                let newPane = try await service(for: device).splitPane(
                    paneID: ref.paneID,
                    direction: direction
                )
                await refresh(device.id)
                selectedPane = PaneRef(deviceID: device.id, paneID: newPane)
            } catch {
                actionError = error.localizedDescription
            }
        }
    }

    func renameSpace(_ entry: SpaceEntry, label: String) {
        let label = label.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !label.isEmpty, label != entry.workspace.label else { return }
        Task {
            do {
                try await service(for: entry.device).renameWorkspace(
                    workspaceID: entry.workspace.workspaceID,
                    label: label
                )
                await refresh(entry.device.id)
            } catch {
                actionError = error.localizedDescription
            }
        }
    }

    /// Creates a workspace rooted at the given directory ("~" expands to the device's
    /// home, local or remote), then goes straight into the New Agent sheet for it.
    func createNewSpace(device: Device, directory: String, label: String?) {
        Task {
            do {
                let service = service(for: device)
                var path = directory.trimmingCharacters(in: .whitespaces)
                if path.isEmpty { path = "~" }
                if path == "~" || path.hasPrefix("~/") {
                    let home = try await service.homeDirectory()
                    path = path == "~" ? home : "\(home)/\(path.dropFirst(2))"
                }
                let trimmedLabel = label?.trimmingCharacters(in: .whitespaces)
                let created = try await service.createWorkspace(
                    label: (trimmedLabel?.isEmpty ?? true) ? nil : trimmedLabel,
                    cwd: path
                )
                await refresh(device.id)
                selectedSpace = SpaceRef(deviceID: device.id, workspaceID: created.workspaceID)
                showNewAgent = true
            } catch {
                actionError = error.localizedDescription
            }
        }
    }

    /// New Agent: a fresh tab in the space plus agent.start. Agent names are
    /// session-global in herdr, so collisions retry with a unique suffix.
    /// `bypass` appends the kind's skip-permissions flag when one is known.
    func startNewAgent(device: Device, kind: String, workspaceID: String?, bypass: Bool) {
        let args = bypass ? (HerdrService.bypassFlags(for: kind) ?? []) : []
        Task {
            let service = service(for: device)
            var createdPane: String?
            do {
                let pane = try await service.createTab(workspaceID: workspaceID, cwd: nil, label: kind)
                createdPane = pane
                do {
                    try await service.startAgent(
                        name: kind,
                        kind: kind,
                        paneID: pane,
                        args: args,
                        waitForShell: true
                    )
                } catch HerdrError.rpc(let code, _) where code == "agent_name_taken" {
                    let suffix = String(UUID().uuidString.prefix(4)).lowercased()
                    try await service.startAgent(
                        name: "\(kind)-\(suffix)",
                        kind: kind,
                        paneID: pane,
                        args: args,
                        waitForShell: true
                    )
                }
                await refresh(device.id)
                if let tabID = session(device.id).panes.first(where: { $0.paneID == pane })?.tabID {
                    selectedTab = TabRef(deviceID: device.id, tabID: tabID)
                }
                selectedPane = PaneRef(deviceID: device.id, paneID: pane)
            } catch {
                if let createdPane {
                    try? await service.closePane(paneID: createdPane)
                }
                actionError = error.localizedDescription
            }
        }
    }
}
