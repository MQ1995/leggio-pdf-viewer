import PDFKit

/// NSDocument provides Open Recent, tabs, drag and drop onto the Dock icon and window restoration.
@objc(ReaderDocument)
final class ReaderDocument: NSDocument {
    private var pdf: PDFDocument?

    override class var autosavesInPlace: Bool { false }
    override class var readableTypes: [String] { ["com.adobe.pdf"] }
    override class var writableTypes: [String] { [] } // Strictly read-only.
    override class func isNativeType(_ type: String) -> Bool { type == "com.adobe.pdf" }

    private func failure(_ message: String) -> NSError {
        NSError(domain: "Leggio", code: 1, userInfo: [NSLocalizedDescriptionKey: message])
    }

    override func read(from url: URL, ofType typeName: String) throws {
        guard let pdf = PDFDocument(url: url) else { throw failure("Il PDF non può essere aperto: potrebbe essere danneggiato.") }
        if pdf.isLocked { throw failure("I PDF protetti da password non sono ancora supportati.") }
        guard pdf.pageCount > 0 else { throw failure("Il PDF non contiene pagine.") }
        self.pdf = pdf
    }

    override func makeWindowControllers() {
        guard let pdf, let fileURL else { return }
        addWindowController(ReaderWindowController(pdf: pdf, url: fileURL))
    }

    override func printOperation(withSettings settings: [NSPrintInfo.AttributeKey: Any]) throws -> NSPrintOperation {
        let info = printInfo.copy() as! NSPrintInfo
        info.dictionary().addEntries(from: settings)
        guard let operation = pdf?.printOperation(for: info, scalingMode: .pageScaleDownToFit, autoRotate: true) else {
            throw failure("Impossibile stampare questo PDF.")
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
        let names = ["Pagina singola", "Due pagine", "Due pagine con copertina"]
        for arrangement in PageArrangement.allCases {
            add(menu, names[arrangement.rawValue], #selector(C.setArrangement(_:)), shortcuts ? "\(arrangement.rawValue + 1)" : "",
                tag: arrangement.rawValue, target: target)
        }
        menu.addItem(.separator())
        add(menu, "Scorrimento continuo", #selector(C.toggleContinuous(_:)), shortcuts ? "4" : "", target: target)
        menu.addItem(.separator())
        add(menu, "Adatta alla larghezza", #selector(C.fitWidth(_:)), shortcuts ? "8" : "", target: target)
        add(menu, "Adatta alla pagina", #selector(C.fitPage(_:)), shortcuts ? "9" : "", target: target)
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
        add(app, "Informazioni su Leggio", #selector(NSApplication.orderFrontStandardAboutPanel(_:)))
        app.addItem(.separator())
        add(app, "Nascondi Leggio", #selector(NSApplication.hide(_:)), "h")
        add(app, "Nascondi altre", #selector(NSApplication.hideOtherApplications(_:)), "h", [.command, .option])
        add(app, "Mostra tutte", #selector(NSApplication.unhideAllApplications(_:)))
        app.addItem(.separator())
        add(app, "Esci da Leggio", #selector(NSApplication.terminate(_:)), "q")

        let file = submenu("File")
        add(file, "Apri…", #selector(NSDocumentController.openDocument(_:)), "o")
        let recent = NSMenu(title: "Apri recenti")
        // AppKit fills in the menu that contains this action.
        add(recent, "Svuota menu", #selector(NSDocumentController.clearRecentDocuments(_:)))
        add(file, "Apri recenti", nil).submenu = recent
        file.addItem(.separator())
        add(file, "Chiudi", #selector(NSWindow.performClose(_:)), "w")
        file.addItem(.separator())
        add(file, "Stampa…", #selector(NSDocument.printDocument(_:)), "p")

        let edit = submenu("Modifica")
        add(edit, "Taglia", #selector(NSText.cut(_:)), "x")
        add(edit, "Copia", #selector(NSText.copy(_:)), "c")
        add(edit, "Incolla", #selector(NSText.paste(_:)), "v")
        add(edit, "Seleziona tutto", #selector(NSText.selectAll(_:)), "a")
        edit.addItem(.separator())
        add(edit, "Cerca…", #selector(C.focusSearch(_:)), "f")
        add(edit, "Risultato successivo", #selector(C.findNext(_:)), "g")
        add(edit, "Risultato precedente", #selector(C.findPrevious(_:)), "g", [.command, .shift])

        let view = submenu("Vista")
        addViewItems(to: view, target: nil, shortcuts: true)
        view.addItem(.separator())
        add(view, "Ingrandisci", #selector(C.zoomIn(_:)), "+")
        add(view, "Riduci", #selector(C.zoomOut(_:)), "-")
        add(view, "Dimensioni reali", #selector(C.actualSize(_:)), "0")
        view.addItem(.separator())
        add(view, "Mostra/nascondi indice", #selector(NSSplitViewController.toggleSidebar(_:)), "s", [.command, .option])
        add(view, "Schermo intero", #selector(NSWindow.toggleFullScreen(_:)), "f", [.command, .control])

        let go = submenu("Vai")
        add(go, "Pagina successiva", #selector(C.nextPage(_:)), String(UnicodeScalar(NSDownArrowFunctionKey)!), .option)
        add(go, "Pagina precedente", #selector(C.previousPage(_:)), String(UnicodeScalar(NSUpArrowFunctionKey)!), .option)
        add(go, "Vai alla pagina…", #selector(C.focusPageField(_:)), "g", [.command, .option])
        go.addItem(.separator())
        add(go, "Indietro", #selector(C.goBack(_:)), "[")
        add(go, "Avanti", #selector(C.goForward(_:)), "]")

        let window = submenu("Finestra")
        add(window, "Contrai", #selector(NSWindow.performMiniaturize(_:)), "m")
        add(window, "Zoom finestra", #selector(NSWindow.performZoom(_:)))
        NSApp.windowsMenu = window
        return main
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationShouldOpenUntitledFile(_ sender: NSApplication) -> Bool { false }
    func applicationSupportsSecureRestorableState(_ app: NSApplication) -> Bool { true }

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
