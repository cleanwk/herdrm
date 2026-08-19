import AppKit
import SwiftUI

/// Transparent overlay that lets left-clicks through to the view beneath
/// (the embedded terminal) but intercepts right-clicks to show an AppKit menu.
/// SwiftUI `.contextMenu` never fires on `Button` or on SwiftTerm's NSView.
struct RightClickMenuView: NSViewRepresentable {
    var menu: () -> NSMenu

    func makeNSView(context: Context) -> RightClickCatcherView {
        let view = RightClickCatcherView()
        view.menuBuilder = menu
        return view
    }

    func updateNSView(_ nsView: RightClickCatcherView, context: Context) {
        nsView.menuBuilder = menu
    }
}

final class RightClickCatcherView: NSView {
    var menuBuilder: () -> NSMenu = { NSMenu() }

    override var isOpaque: Bool { false }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { false }

    override func hitTest(_ point: NSPoint) -> NSView? {
        guard let event = NSApp.currentEvent else { return nil }
        switch event.type {
        case .rightMouseDown, .rightMouseUp:
            return self
        default:
            return nil
        }
    }

    override func rightMouseDown(with event: NSEvent) {
        NSMenu.popUpContextMenu(menuBuilder(), with: event, for: self)
    }
}

/// Holds closures for `NSMenuItem` so AppKit menus can call Swift code.
enum MenuAction {
    private static let owner = Owner()

    static func item(_ title: String, keyEquivalent: String = "", _ action: @escaping () -> Void) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: #selector(Owner.run(_:)), keyEquivalent: keyEquivalent)
        item.target = owner
        item.representedObject = ActionBox(action)
        return item
    }

    private final class ActionBox: NSObject {
        let action: () -> Void
        init(_ action: @escaping () -> Void) { self.action = action }
    }

    private final class Owner: NSObject {
        @objc func run(_ sender: NSMenuItem) {
            guard let box = sender.representedObject as? ActionBox else { return }
            if Thread.isMainThread {
                box.action()
            } else {
                DispatchQueue.main.async { box.action() }
            }
        }
    }
}
