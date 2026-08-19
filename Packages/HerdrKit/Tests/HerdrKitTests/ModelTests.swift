import XCTest
@testable import HerdrKit

final class ModelTests: XCTestCase {
    func testJSONValueScalarAccessors() {
        XCTAssertEqual(JSONValue.number(3.5).numberValue, 3.5)
        XCTAssertEqual(JSONValue.bool(true).boolValue, true)
        XCTAssertNil(JSONValue.string("x").numberValue)
        XCTAssertNil(JSONValue.number(1).boolValue)
    }

    func testSnapshotDecodesTabsAndLayouts() throws {
        let json = """
        {
          "agents": [],
          "workspaces": [{
            "workspace_id": "w1",
            "number": 1,
            "label": "acc_tool",
            "active_tab_id": "w1:t1",
            "tab_count": 2,
            "pane_count": 2
          }],
          "tabs": [{
            "tab_id": "w1:t1",
            "workspace_id": "w1",
            "number": 1,
            "label": "codex",
            "focused": true,
            "pane_count": 2,
            "agent_status": "working"
          }],
          "panes": [{
            "pane_id": "w1:p1",
            "workspace_id": "w1",
            "tab_id": "w1:t1",
            "agent": "codex",
            "agent_status": "working",
            "focused": true
          }, {
            "pane_id": "w1:p2",
            "workspace_id": "w1",
            "tab_id": "w1:t1",
            "agent": "grok",
            "agent_status": "idle",
            "focused": false
          }],
          "layouts": [{
            "workspace_id": "w1",
            "tab_id": "w1:t1",
            "zoomed": false,
            "focused_pane_id": "w1:p1",
            "area": {"x": 0, "y": 0, "width": 100, "height": 40},
            "panes": [
              {"pane_id": "w1:p1", "focused": true, "rect": {"x": 0, "y": 0, "width": 50, "height": 40}},
              {"pane_id": "w1:p2", "focused": false, "rect": {"x": 50, "y": 0, "width": 50, "height": 40}}
            ],
            "splits": [
              {"id": "s1", "direction": "right", "ratio": 0.5, "rect": {"x": 0, "y": 0, "width": 100, "height": 40}}
            ]
          }],
          "focused_workspace_id": "w1",
          "focused_tab_id": "w1:t1",
          "focused_pane_id": "w1:p1",
          "version": "0.8.0",
          "protocol": 19
        }
        """.data(using: .utf8)!

        let snapshot = try JSONDecoder().decode(SessionSnapshot.self, from: json)
        XCTAssertEqual(snapshot.tabs?.count, 1)
        XCTAssertEqual(snapshot.tabs?.first?.label, "codex")
        XCTAssertEqual(snapshot.panes?.count, 2)
        XCTAssertEqual(snapshot.layouts?.first?.splits.first?.direction, .right)
        XCTAssertEqual(snapshot.layouts?.first?.visiblePanes.count, 2)
        XCTAssertEqual(snapshot.focusedTabID, "w1:t1")
    }

    func testLegacySnapshotWithoutTabsStillDecodes() throws {
        let json = """
        {
          "agents": [],
          "workspaces": [{
            "workspace_id": "w1",
            "number": 1,
            "label": "acc_tool"
          }],
          "panes": [{
            "pane_id": "w1:p1",
            "workspace_id": "w1"
          }]
        }
        """.data(using: .utf8)!

        let snapshot = try JSONDecoder().decode(SessionSnapshot.self, from: json)
        XCTAssertNil(snapshot.tabs)
        XCTAssertNil(snapshot.layouts)
        XCTAssertEqual(snapshot.panes?.first?.paneID, "w1:p1")
        XCTAssertEqual(snapshot.panes?.first?.title, "shell")
    }

    func testSynthesizedLayoutTilesOneColumnPerPane() {
        let layout = PaneLayoutSnapshot.synthesized(
            workspaceID: "w1",
            tabID: "w1:t1",
            paneIDs: ["w1:p1", "w1:p2", "w1:p3"],
            focusedPaneID: "w1:p2"
        )
        XCTAssertEqual(layout.panes.count, 3)
        XCTAssertEqual(layout.area.width, 240)
        XCTAssertEqual(layout.panes[1].paneID, "w1:p2")
        XCTAssertEqual(layout.panes[1].focused, true)
        XCTAssertEqual(layout.visiblePanes.count, 3)
    }

    func testZoomedLayoutShowsOnlyFocusedPane() throws {
        let json = """
        {
          "workspace_id": "w1",
          "tab_id": "w1:t1",
          "zoomed": true,
          "focused_pane_id": "w1:p2",
          "area": {"x": 0, "y": 0, "width": 80, "height": 24},
          "panes": [
            {"pane_id": "w1:p1", "focused": false, "rect": {"x": 0, "y": 0, "width": 40, "height": 24}},
            {"pane_id": "w1:p2", "focused": true, "rect": {"x": 40, "y": 0, "width": 40, "height": 24}}
          ],
          "splits": []
        }
        """.data(using: .utf8)!
        let layout = try JSONDecoder().decode(PaneLayoutSnapshot.self, from: json)
        XCTAssertEqual(layout.visiblePanes.map(\.paneID), ["w1:p2"])
        XCTAssertEqual(layout.visiblePanes.first?.rect.width, 80)
    }

    func testPaneTitlePrefersLabelThenStrippedTitle() throws {
        let json = """
        {
          "pane_id": "w1:p1",
          "workspace_id": "w1",
          "tab_id": "w1:t1",
          "label": "review",
          "terminal_title": "* review",
          "terminal_title_stripped": "review",
          "agent": "claude"
        }
        """.data(using: .utf8)!
        let pane = try JSONDecoder().decode(PaneInfo.self, from: json)
        XCTAssertEqual(pane.title, "review")
        XCTAssertTrue(pane.hasAgent)
    }

    func testLayoutRectScalesIntoPixelSpace() {
        let area = PaneLayoutRect(x: 0, y: 0, width: 100, height: 40)
        let left = PaneLayoutRect(x: 0, y: 0, width: 50, height: 40)
        let right = PaneLayoutRect(x: 50, y: 0, width: 50, height: 40)
        let leftFrame = left.scaled(in: area, to: 800, sizeHeight: 400)
        let rightFrame = right.scaled(in: area, to: 800, sizeHeight: 400)
        XCTAssertEqual(leftFrame.x, 0)
        XCTAssertEqual(leftFrame.width, 400)
        XCTAssertEqual(rightFrame.x, 400)
        XCTAssertEqual(rightFrame.width, 400)
        XCTAssertEqual(rightFrame.height, 400)
    }

    func testTabInfoDefaultsLabelToTabID() throws {
        let json = """
        {"tab_id": "w1:t2", "workspace_id": "w1"}
        """.data(using: .utf8)!
        let tab = try JSONDecoder().decode(TabInfo.self, from: json)
        XCTAssertEqual(tab.label, "w1:t2")
        XCTAssertEqual(tab.paneCount, nil)
    }
}
