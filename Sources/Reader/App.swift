import PDFKit

/// NSDocument provides Open Recent, tabs, drag and drop onto the Dock icon and window restoration.
@objc(ReaderDocument)
final class ReaderDocument: NSDocument {
    /// Handed over to the window, which replaces it when the file changes.
    private var content: LoadedPDF?

    override class var autosavesInPlace: Bool { false }
    override class var readableTypes: [String] { ["com.adobe.pdf"] }
    override class var writableTypes: [String] { [] } // Strictly read-only.
    override class func isNativeType(_ type: String) -> Bool { type == "com.adobe.pdf" }

    override func read(from url: URL, ofType typeName: String) throws {
        content = try LoadedPDF(url)
    }

    override func makeWindowControllers() {
        guard let content, let fileURL else { return }
        addWindowController(ReaderWindowController(content, url: fileURL))
        self.content = nil
    }

    override func printOperation(withSettings settings: [NSPrintInfo.AttributeKey: Any]) throws -> NSPrintOperation {
        let info = printInfo.copy() as! NSPrintInfo
        info.dictionary().addEntries(from: settings)
        let pdf = (windowControllers.first as? ReaderWindowController)?.content.document
        guard let operation = pdf?.printOperation(for: info, scalingMode: .pageScaleDownToFit, autoRotate: true) else {
            throw NSError(domain: "Leggio", code: 1, userInfo: [NSLocalizedDescriptionKey: "This PDF can’t be printed."])
        }
        return operation
    }
}

enum MainMenu {
    @discardableResult
    private static func add(_ menu: NSMenu, _ title: String, _ action: Selector?, _ key: String = "",
                            _ modifiers: NSEvent.ModifierFlags = .command, tag: Int = 0, target: AnyObject? = nil) -> NSMenuItem {
        let item = menu.addItem(withTitle: title, action: action, keyEquivalent: key)
        item.keyEquivalentModifierMask = modifiers
        item.tag = tag
        item.target = target
        return item
    }

    static func addViewItems(to menu: NSMenu, target: AnyObject?, shortcuts: Bool) {
        typealias C = ReaderWindowController
        let names = ["Single Page", "Two Pages", "Two Pages with Cover"]
        for arrangement in PageArrangement.allCases {
            add(menu, names[arrangement.rawValue], #selector(C.setArrangement(_:)), shortcuts ? "\(arrangement.rawValue + 1)" : "",
                tag: arrangement.rawValue, target: target)
        }
        menu.addItem(.separator())
        add(menu, "Continuous Scroll", #selector(C.toggleContinuous(_:)), shortcuts ? "4" : "", target: target)
        menu.addItem(.separator())
        add(menu, "Fit Width", #selector(C.fitWidth(_:)), shortcuts ? "8" : "", target: target)
        add(menu, "Fit Page", #selector(C.fitPage(_:)), shortcuts ? "9" : "", target: target)
    }

    static func build() -> NSMenu {
        typealias C = ReaderWindowController
        let main = NSMenu()
        func submenu(_ title: String) -> NSMenu {
            let menu = NSMenu(title: title)
            main.addItem(withTitle: title, action: nil, keyEquivalent: "").submenu = menu
            return menu
        }

        let app = submenu("Leggio")
        add(app, "About Leggio", #selector(NSApplication.orderFrontStandardAboutPanel(_:)))
        app.addItem(.separator())
        add(app, "Hide Leggio", #selector(NSApplication.hide(_:)), "h")
        add(app, "Hide Others", #selector(NSApplication.hideOtherApplications(_:)), "h", [.command, .option])
        add(app, "Show All", #selector(NSApplication.unhideAllApplications(_:)))
        app.addItem(.separator())
        add(app, "Quit Leggio", #selector(NSApplication.terminate(_:)), "q")

        let file = submenu("File")
        add(file, "Open…", #selector(NSDocumentController.openDocument(_:)), "o")
        let recent = NSMenu(title: "Open Recent")
        // AppKit fills in the menu that contains this action.
        add(recent, "Clear Menu", #selector(NSDocumentController.clearRecentDocuments(_:)))
        add(file, "Open Recent", nil).submenu = recent
        file.addItem(.separator())
        add(file, "Close", #selector(NSWindow.performClose(_:)), "w")
        file.addItem(.separator())
        add(file, "Print…", #selector(NSDocument.printDocument(_:)), "p")

        let edit = submenu("Edit")
        add(edit, "Cut", #selector(NSText.cut(_:)), "x")
        // Without a target, Copy also works in text fields.
        PageCanvas.copyActions.forEach { edit.addItem($0.makeItem()) }
        add(edit, "Paste", #selector(NSText.paste(_:)), "v")
        add(edit, "Select All", #selector(NSText.selectAll(_:)), "a")
        edit.addItem(.separator())
        add(edit, "Find…", #selector(C.focusSearch(_:)), "f")
        add(edit, "Find Next", #selector(C.findNext(_:)), "g")
        add(edit, "Find Previous", #selector(C.findPrevious(_:)), "g", [.command, .shift])
        edit.addItem(.separator())
        PageCanvas.searchActions.forEach { edit.addItem($0.makeItem()) }

        let view = submenu("View")
        addViewItems(to: view, target: nil, shortcuts: true)
        view.addItem(.separator())
        add(view, "Zoom In", #selector(C.zoomIn(_:)), "+")
        add(view, "Zoom Out", #selector(C.zoomOut(_:)), "-")
        add(view, "Actual Size", #selector(C.actualSize(_:)), "0")
        view.addItem(.separator())
        // Same shortcuts as Preview.
        for (tab, key) in [(SidebarController.Tab.thumbnails, "2"), (.outline, "3"), (.bookmarks, "5")] {
            add(view, tab.title, #selector(C.showSidebarTab(_:)), key, [.command, .option], tag: tab.rawValue)
        }
        add(view, SidebarController.Tab.results.title, #selector(C.showSidebarTab(_:)), tag: SidebarController.Tab.results.rawValue)
        add(view, "Toggle Sidebar", #selector(NSSplitViewController.toggleSidebar(_:)), "s", [.command, .option])
        add(view, "Toggle Full Screen", #selector(NSWindow.toggleFullScreen(_:)), "f", [.command, .control])

        let go = submenu("Go")
        add(go, "Next Page", #selector(C.nextPage(_:)), String(UnicodeScalar(NSDownArrowFunctionKey)!), .option)
        add(go, "Previous Page", #selector(C.previousPage(_:)), String(UnicodeScalar(NSUpArrowFunctionKey)!), .option)
        add(go, "Go to Page…", #selector(C.focusPageField(_:)), "g", [.command, .option])
        go.addItem(.separator())
        add(go, "Back", #selector(C.goBack(_:)), "[")
        add(go, "Forward", #selector(C.goForward(_:)), "]")
        go.addItem(.separator())
        add(go, "Add Bookmark", #selector(C.toggleBookmark(_:)), "d")

        let window = submenu("Window")
        add(window, "Minimize", #selector(NSWindow.performMiniaturize(_:)), "m")
        add(window, "Zoom", #selector(NSWindow.performZoom(_:)))
        NSApp.windowsMenu = window
        return main
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationShouldOpenUntitledFile(_ sender: NSApplication) -> Bool { false }
    func applicationSupportsSecureRestorableState(_ app: NSApplication) -> Bool { true }

    func applicationWillFinishLaunching(_ notification: Notification) { PDFSnapshot.removeStale() }
    func applicationWillTerminate(_ notification: Notification) { PDFSnapshot.removeOwn() }

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.activate()
        // Opened without a file: show the open panel, unless windows are being restored.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) {
            if NSDocumentController.shared.documents.isEmpty && NSApp.windows.allSatisfy({ !$0.isVisible }) {
                NSDocumentController.shared.openDocument(nil)
            }
        }
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows: Bool) -> Bool {
        if !hasVisibleWindows { NSDocumentController.shared.openDocument(nil) }
        return false
    }
}
