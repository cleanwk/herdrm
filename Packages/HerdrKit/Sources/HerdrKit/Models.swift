import Foundation

/// Agent status buckets as reported by herdr (protocol 19).
public enum AgentStatus: String, Codable, Sendable, CaseIterable {
    case idle
    case working
    case blocked
    case done
    case unknown

    public init(wire: String?) {
        self = AgentStatus(rawValue: wire ?? "unknown") ?? .unknown
    }

    /// Console sort bucket, matching Heeler: Blocked > Done > Working > Idle > Unknown.
    public var sortBucket: Int {
        switch self {
        case .blocked: return 0
        case .done: return 1
        case .working: return 2
        case .idle: return 3
        case .unknown: return 4
        }
    }
}

public struct AgentInfo: Codable, Sendable, Identifiable, Equatable {
    public let terminalID: String?
    /// Missing while herdr is still detecting the agent in a freshly started pane.
    public let agentKindRaw: String?
    public let terminalTitle: String?
    public let terminalTitleStripped: String?
    public let agentStatusRaw: String?
    public let workspaceID: String
    public let tabID: String
    public let paneID: String
    public let focused: Bool?
    public let cwd: String?
    public let revision: Int?

    public var id: String { paneID }
    public var status: AgentStatus { AgentStatus(wire: agentStatusRaw) }
    public var agent: String { agentKindRaw ?? "agent" }
    public var title: String {
        let stripped = terminalTitleStripped ?? terminalTitle
        if let stripped, !stripped.isEmpty { return stripped }
        return agent
    }

    enum CodingKeys: String, CodingKey {
        case terminalID = "terminal_id"
        case agentKindRaw = "agent"
        case terminalTitle = "terminal_title"
        case terminalTitleStripped = "terminal_title_stripped"
        case agentStatusRaw = "agent_status"
        case workspaceID = "workspace_id"
        case tabID = "tab_id"
        case paneID = "pane_id"
        case focused
        case cwd
        case revision
    }
}

public struct WorkspaceInfo: Codable, Sendable, Identifiable, Equatable {
    public let workspaceID: String
    public let number: Int
    public let label: String
    public let focused: Bool?
    public let paneCount: Int?
    public let tabCount: Int?
    public let activeTabID: String?
    public let agentStatusRaw: String?

    public var id: String { workspaceID }
    public var status: AgentStatus { AgentStatus(wire: agentStatusRaw) }

    enum CodingKeys: String, CodingKey {
        case workspaceID = "workspace_id"
        case number
        case label
        case focused
        case paneCount = "pane_count"
        case tabCount = "tab_count"
        case activeTabID = "active_tab_id"
        case agentStatusRaw = "agent_status"
    }
}

/// A herdr tab inside a workspace. Tabs hold one or more split panes.
public struct TabInfo: Codable, Sendable, Identifiable, Equatable {
    public let tabID: String
    public let workspaceID: String
    public let number: Int?
    public let label: String
    public let focused: Bool?
    public let paneCount: Int?
    public let agentStatusRaw: String?

    public var id: String { tabID }
    public var status: AgentStatus { AgentStatus(wire: agentStatusRaw) }

    public init(
        tabID: String,
        workspaceID: String,
        number: Int?,
        label: String,
        focused: Bool?,
        paneCount: Int?,
        agentStatusRaw: String?
    ) {
        self.tabID = tabID
        self.workspaceID = workspaceID
        self.number = number
        self.label = label
        self.focused = focused
        self.paneCount = paneCount
        self.agentStatusRaw = agentStatusRaw
    }

    enum CodingKeys: String, CodingKey {
        case tabID = "tab_id"
        case workspaceID = "workspace_id"
        case number
        case label
        case focused
        case paneCount = "pane_count"
        case agentStatusRaw = "agent_status"
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        tabID = try container.decode(String.self, forKey: .tabID)
        workspaceID = try container.decode(String.self, forKey: .workspaceID)
        number = try container.decodeIfPresent(Int.self, forKey: .number)
        label = try container.decodeIfPresent(String.self, forKey: .label) ?? tabID
        focused = try container.decodeIfPresent(Bool.self, forKey: .focused)
        paneCount = try container.decodeIfPresent(Int.self, forKey: .paneCount)
        agentStatusRaw = try container.decodeIfPresent(String.self, forKey: .agentStatusRaw)
    }
}

/// Direction for `pane.split`: right is side-by-side, down is stacked.
public enum SplitDirection: String, Codable, Sendable, CaseIterable {
    case right
    case down
}

/// Cell-space rectangle used by `pane.layout` / session snapshot layouts.
public struct PaneLayoutRect: Codable, Sendable, Equatable {
    public let x: Int
    public let y: Int
    public let width: Int
    public let height: Int

    public init(x: Int, y: Int, width: Int, height: Int) {
        self.x = x
        self.y = y
        self.width = width
        self.height = height
    }

    public var isEmpty: Bool { width <= 0 || height <= 0 }

    /// Maps this cell-space rect into a pixel frame whose origin is the area's origin.
    public func scaled(in area: PaneLayoutRect, to sizeWidth: Double, sizeHeight: Double) -> (x: Double, y: Double, width: Double, height: Double) {
        guard area.width > 0, area.height > 0 else {
            return (0, 0, sizeWidth, sizeHeight)
        }
        let sx = sizeWidth / Double(area.width)
        let sy = sizeHeight / Double(area.height)
        return (
            Double(x - area.x) * sx,
            Double(y - area.y) * sy,
            Double(width) * sx,
            Double(height) * sy
        )
    }
}

public struct PaneLayoutPane: Codable, Sendable, Identifiable, Equatable {
    public let paneID: String
    public let focused: Bool?
    public let rect: PaneLayoutRect

    public var id: String { paneID }

    public init(paneID: String, focused: Bool?, rect: PaneLayoutRect) {
        self.paneID = paneID
        self.focused = focused
        self.rect = rect
    }

    enum CodingKeys: String, CodingKey {
        case paneID = "pane_id"
        case focused
        case rect
    }
}

public struct PaneLayoutSplit: Codable, Sendable, Identifiable, Equatable {
    public let id: String
    public let direction: SplitDirection
    public let ratio: Double
    public let rect: PaneLayoutRect
}

/// Geometry of every pane in a tab, as returned by `session.snapshot.layouts`
/// and `pane.layout`.
public struct PaneLayoutSnapshot: Codable, Sendable, Equatable {
    public let workspaceID: String
    public let tabID: String
    public let zoomed: Bool?
    public let area: PaneLayoutRect
    public let focusedPaneID: String?
    public let panes: [PaneLayoutPane]
    public let splits: [PaneLayoutSplit]

    enum CodingKeys: String, CodingKey {
        case workspaceID = "workspace_id"
        case tabID = "tab_id"
        case zoomed
        case area
        case focusedPaneID = "focused_pane_id"
        case panes
        case splits
    }

    public init(
        workspaceID: String,
        tabID: String,
        zoomed: Bool?,
        area: PaneLayoutRect,
        focusedPaneID: String?,
        panes: [PaneLayoutPane],
        splits: [PaneLayoutSplit]
    ) {
        self.workspaceID = workspaceID
        self.tabID = tabID
        self.zoomed = zoomed
        self.area = area
        self.focusedPaneID = focusedPaneID
        self.panes = panes
        self.splits = splits
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        workspaceID = try container.decode(String.self, forKey: .workspaceID)
        tabID = try container.decode(String.self, forKey: .tabID)
        zoomed = try container.decodeIfPresent(Bool.self, forKey: .zoomed)
        area = try container.decodeIfPresent(PaneLayoutRect.self, forKey: .area)
            ?? PaneLayoutRect(x: 0, y: 0, width: 0, height: 0)
        focusedPaneID = try container.decodeIfPresent(String.self, forKey: .focusedPaneID)
        panes = try container.decodeIfPresent([PaneLayoutPane].self, forKey: .panes) ?? []
        splits = try container.decodeIfPresent([PaneLayoutSplit].self, forKey: .splits) ?? []
    }

    /// Equal-width columns when the server did not send a layout for this tab.
    public static func synthesized(
        workspaceID: String,
        tabID: String,
        paneIDs: [String],
        focusedPaneID: String?
    ) -> PaneLayoutSnapshot {
        let ids = paneIDs.isEmpty ? [focusedPaneID].compactMap { $0 } : paneIDs
        let count = max(ids.count, 1)
        let colWidth = 80
        let height = 24
        let panes = ids.enumerated().map { index, paneID in
            PaneLayoutPane(
                paneID: paneID,
                focused: paneID == focusedPaneID,
                rect: PaneLayoutRect(x: index * colWidth, y: 0, width: colWidth, height: height)
            )
        }
        return PaneLayoutSnapshot(
            workspaceID: workspaceID,
            tabID: tabID,
            zoomed: false,
            area: PaneLayoutRect(x: 0, y: 0, width: colWidth * count, height: height),
            focusedPaneID: focusedPaneID ?? ids.first,
            panes: panes,
            splits: []
        )
    }

    /// Panes to draw: the focused one when zoomed, otherwise every tile.
    public var visiblePanes: [PaneLayoutPane] {
        if zoomed == true, let focused = focusedPaneID,
           let match = panes.first(where: { $0.paneID == focused }) {
            return [PaneLayoutPane(
                paneID: match.paneID,
                focused: true,
                rect: area.isEmpty ? match.rect : area
            )]
        }
        return panes
    }
}

/// Any pane in the session, agent or bare shell.
public struct PaneInfo: Codable, Sendable, Identifiable, Equatable {
    public let paneID: String
    public let workspaceID: String
    public let tabID: String?
    public let agentKindRaw: String?
    public let agentStatusRaw: String?
    public let terminalTitle: String?
    public let terminalTitleStripped: String?
    public let cwd: String?
    public let label: String?
    public let focused: Bool?
    public let revision: Int?

    public var id: String { paneID }
    public var hasAgent: Bool { agentKindRaw != nil }
    public var status: AgentStatus { AgentStatus(wire: agentStatusRaw) }
    public var agent: String { agentKindRaw ?? "shell" }
    public var title: String {
        if let label, !label.isEmpty { return label }
        let stripped = terminalTitleStripped ?? terminalTitle
        if let stripped, !stripped.isEmpty { return stripped }
        return agent
    }

    enum CodingKeys: String, CodingKey {
        case paneID = "pane_id"
        case workspaceID = "workspace_id"
        case tabID = "tab_id"
        case agentKindRaw = "agent"
        case agentStatusRaw = "agent_status"
        case terminalTitle = "terminal_title"
        case terminalTitleStripped = "terminal_title_stripped"
        case cwd
        case label
        case focused
        case revision
    }
}

public struct CreatedTab: Sendable, Equatable {
    public let tabID: String?
    public let paneID: String

    public init(tabID: String?, paneID: String) {
        self.tabID = tabID
        self.paneID = paneID
    }
}

public struct SessionSnapshot: Codable, Sendable, Equatable {
    public let agents: [AgentInfo]
    public let workspaces: [WorkspaceInfo]
    public let tabs: [TabInfo]?
    public let panes: [PaneInfo]?
    public let layouts: [PaneLayoutSnapshot]?
    public let focusedPaneID: String?
    public let focusedTabID: String?
    public let focusedWorkspaceID: String?
    public let version: String?
    public let protocolVersion: Int?

    enum CodingKeys: String, CodingKey {
        case agents
        case workspaces
        case tabs
        case panes
        case layouts
        case focusedPaneID = "focused_pane_id"
        case focusedTabID = "focused_tab_id"
        case focusedWorkspaceID = "focused_workspace_id"
        case version
        case protocolVersion = "protocol"
    }
}

public struct PingResult: Codable, Sendable {
    public let version: String
    public let protocolVersion: Int

    enum CodingKeys: String, CodingKey {
        case version
        case protocolVersion = "protocol"
    }
}

public struct HerdrEvent: Sendable {
    public let kind: String
    public let payload: JSONValue

    /// All parameterless (globally subscribable) kinds in herdr protocol 19.
    /// pane.agent_status_changed / pane.scroll_changed / pane.output_matched are
    /// pane-scoped (require pane_id) and are deliberately absent; status changes
    /// surface globally via pane.updated.
    public static let allKinds: [String] = [
        "workspace.created", "workspace.updated", "workspace.metadata_updated", "workspace.renamed",
        "workspace.moved", "workspace.reordered", "workspace.focused", "workspace.closed",
        "worktree.created", "worktree.opened", "worktree.removed",
        "tab.created", "tab.renamed", "tab.moved", "tab.focused", "tab.closed",
        "pane.created", "pane.updated", "pane.moved", "pane.focused", "pane.closed", "pane.exited",
        "pane.agent_detected",
        "layout.updated",
    ]
}

public enum HerdrError: Error, LocalizedError, Sendable {
    case socketUnavailable(String)
    case connectionFailed(String)
    case rpc(code: String, message: String)
    case malformedResponse(String)
    case incompatibleProtocol(Int)
    case tunnelFailed(String)

    public var errorDescription: String? {
        switch self {
        case .socketUnavailable(let path): return "herdr socket not found at \(path)"
        case .connectionFailed(let reason): return "connection failed: \(reason)"
        case .rpc(let code, let message): return "herdr error \(code): \(message)"
        case .malformedResponse(let reason): return "malformed response: \(reason)"
        case .incompatibleProtocol(let version): return "herdr protocol \(version) is too old (need >= 17)"
        case .tunnelFailed(let reason): return "SSH tunnel failed: \(reason)"
        }
    }
}
