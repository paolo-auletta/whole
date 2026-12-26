import AppKit

/// The menu bar menus macOS shows while the window is open (the app is `.regular` then; as a menu bar app it shows
/// none). Standard items with their standard shortcuts, so ⌘W, ⌘Q, ⌘M and ⌘H work as in any app, and the window's own
/// commands with the shortcuts its capsules and list already answer to, so they can be found: Settings… (⌘,), Rescan
/// (⌘D), Stop Scan (⌘.; esc on the Stop capsule), the window's pages (⌘1 to ⌘4), the Disk page's other view (⌘L, as its header's switch),
/// Enclosing Folder (⌘↑, and ⌘[) and Open (⌘↓). Those go through the responder chain to `MainWindowController`, which
/// enables them for its own window only (`validateMenuItem`). Built once at launch.
enum MainMenu {
    static func make() -> NSMenu {
        // Whole's windows have no tabs: without this AppKit adds Show Tab Bar and Show All Tabs to the View and Window
        // menus.
        NSWindow.allowsAutomaticWindowTabbing = false
        let menu = NSMenu()
        menu.addItem(submenu(appMenu()))
        menu.addItem(submenu(fileMenu()))
        menu.addItem(submenu(editMenu()))
        menu.addItem(submenu(viewMenu()))
        menu.addItem(submenu(goMenu()))
        let window = windowMenu()
        menu.addItem(submenu(window))
        NSApp.windowsMenu = window
        return menu
    }

    private static func submenu(_ menu: NSMenu) -> NSMenuItem {
        let item = NSMenuItem(title: menu.title, action: nil, keyEquivalent: "")
        item.submenu = menu
        return item
    }

    private static func appMenu() -> NSMenu {
        let name = Bundle.main.object(forInfoDictionaryKey: "CFBundleDisplayName") as? String ?? "Whole"
        let menu = NSMenu(title: name)
        menu.addItem(
            NSMenuItem(
                title: "About \(name)", action: #selector(NSApplication.orderFrontStandardAboutPanel(_:)),
                keyEquivalent: ""))
        let updates = UpdateNotice.shared
        let check = menu.addItem(
            withTitle: "Check for Updates…", action: #selector(UpdateNotice.checkNow(_:)), keyEquivalent: "")
        check.target = updates
        let automatic = menu.addItem(
            withTitle: "Automatically Check for Updates", action: #selector(UpdateNotice.toggleChecks(_:)),
            keyEquivalent: "")
        automatic.target = updates
        automatic.state = updates.automatic ? .on : .off
        menu.addItem(.separator())
        // The window's Settings page; with only the onboarding open, the app's delegate opens the window on it.
        menu.addItem(
            NSMenuItem(
                title: "Settings…", action: #selector(MainWindowController.showSettings(_:)), keyEquivalent: ","))
        menu.addItem(.separator())
        menu.addItem(NSMenuItem(title: "Hide \(name)", action: #selector(NSApplication.hide(_:)), keyEquivalent: "h"))
        let others = NSMenuItem(
            title: "Hide Others", action: #selector(NSApplication.hideOtherApplications(_:)), keyEquivalent: "h")
        others.keyEquivalentModifierMask = [.command, .option]
        menu.addItem(others)
        menu.addItem(
            NSMenuItem(title: "Show All", action: #selector(NSApplication.unhideAllApplications(_:)), keyEquivalent: "")
        )
        menu.addItem(.separator())
        menu.addItem(
            NSMenuItem(title: "Quit \(name)", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q"))
        return menu
    }

    /// The Disk section's scan, named by `MainWindowController.validateMenuItem` (Rescan, or Scan Macintosh HD), then
    /// Close.
    private static func fileMenu() -> NSMenu {
        let menu = NSMenu(title: "File")
        menu.addItem(
            NSMenuItem(title: "Rescan", action: #selector(MainWindowController.scanDisk(_:)), keyEquivalent: "d"))
        menu.addItem(
            NSMenuItem(
                title: "Stop Scan", action: #selector(MainWindowController.stopDiskScan(_:)), keyEquivalent: "."))
        menu.addItem(.separator())
        menu.addItem(NSMenuItem(title: "Close", action: #selector(NSWindow.performClose(_:)), keyEquivalent: "w"))
        return menu
    }

    /// Moving through the disk's folders, as Finder's Go menu: Enclosing Folder (⌘↑, and the breadcrumbs' ⌘[, kept as
    /// a hidden twin so it isn't listed twice) and Open (⌘↓, as Return).
    private static func goMenu() -> NSMenu {
        let menu = NSMenu(title: "Go")
        let up = #selector(MainWindowController.goToEnclosingFolder(_:))
        menu.addItem(NSMenuItem(title: "Enclosing Folder", action: up, keyEquivalent: arrow(NSUpArrowFunctionKey)))
        let back = NSMenuItem(title: "Back", action: up, keyEquivalent: "[")
        back.isHidden = true
        back.allowsKeyEquivalentWhenHidden = true
        menu.addItem(back)
        menu.addItem(
            NSMenuItem(
                title: "Open", action: #selector(MainWindowController.openSelectedFolder(_:)),
                keyEquivalent: arrow(NSDownArrowFunctionKey)))
        return menu
    }

    /// An arrow key as a key equivalent (with ⌘, the default modifier).
    private static func arrow(_ key: Int) -> String {
        String(Character(UnicodeScalar(UInt16(key))!))
    }

    private static func editMenu() -> NSMenu {
        let menu = NSMenu(title: "Edit")
        menu.addItem(NSMenuItem(title: "Undo", action: Selector(("undo:")), keyEquivalent: "z"))
        let redo = NSMenuItem(title: "Redo", action: Selector(("redo:")), keyEquivalent: "z")
        redo.keyEquivalentModifierMask = [.command, .shift]
        menu.addItem(redo)
        menu.addItem(.separator())
        menu.addItem(NSMenuItem(title: "Cut", action: #selector(NSText.cut(_:)), keyEquivalent: "x"))
        menu.addItem(NSMenuItem(title: "Copy", action: #selector(NSText.copy(_:)), keyEquivalent: "c"))
        menu.addItem(NSMenuItem(title: "Paste", action: #selector(NSText.paste(_:)), keyEquivalent: "v"))
        menu.addItem(NSMenuItem(title: "Select All", action: #selector(NSText.selectAll(_:)), keyEquivalent: "a"))
        return menu
    }

    /// The window's pages, ⌘1 to ⌘4 in the bar's order as tabs are, then the Disk page's other view. Settings is in the
    /// app's menu too (⌘,).
    private static func viewMenu() -> NSMenu {
        let menu = NSMenu(title: "View")
        for (index, page) in WindowSection.allCases.enumerated() {
            let item = NSMenuItem(
                title: page.title, action: #selector(MainWindowController.showPage(_:)), keyEquivalent: "\(index + 1)")
            item.representedObject = page.rawValue
            menu.addItem(item)
        }
        menu.addItem(.separator())
        // Named by `MainWindowController.validateMenuItem` for the view it switches to.
        menu.addItem(
            NSMenuItem(
                title: DiskView.sunburst.action, action: #selector(MainWindowController.switchDiskView(_:)),
                keyEquivalent: DiskView.key))
        return menu
    }

    private static func windowMenu() -> NSMenu {
        let menu = NSMenu(title: "Window")
        menu.addItem(
            NSMenuItem(title: "Minimize", action: #selector(NSWindow.performMiniaturize(_:)), keyEquivalent: "m"))
        menu.addItem(.separator())
        menu.addItem(
            NSMenuItem(
                title: "Bring All to Front", action: #selector(NSApplication.arrangeInFront(_:)), keyEquivalent: ""))
        return menu
    }
}
