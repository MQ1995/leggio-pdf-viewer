import PDFKit

/// Tells whether a file was modified or replaced, without reading it.
struct FileSignature: Equatable {
    private let device: Int32
    private let inode: UInt64
    private let size: Int64
    private let seconds: Int
    private let nanoseconds: Int

    init?(_ url: URL) {
        var info = stat()
        guard stat(url.path, &info) == 0 else { return nil }
        device = info.st_dev
        inode = info.st_ino
        size = info.st_size
        seconds = info.st_mtimespec.tv_sec
        nanoseconds = info.st_mtimespec.tv_nsec
    }
}

/// A private copy of the file, which is what actually gets opened.
///
/// PDF engines keep reading from disk while a document is open. If another program
/// overwrote the file in place, they could show garbage or crash. On APFS the copy is a
/// clone: it's instant and shares its storage with the original until that changes.
/// Elsewhere the original is opened directly.
final class PDFSnapshot {
    private static let root = FileManager.default.temporaryDirectory.appendingPathComponent("LeggioSnapshots", isDirectory: true)
    private static let folder = root.appendingPathComponent("\(getpid())", isDirectory: true)

    let url: URL
    /// The original when the copy was made.
    let signature: FileSignature?
    let isClone: Bool

    init(of original: URL, clone: Bool = true) {
        let source = original.resolvingSymlinksInPath()
        signature = FileSignature(source)
        let copy = Self.folder.appendingPathComponent(UUID().uuidString + ".pdf")
        if clone,
           (try? FileManager.default.createDirectory(at: Self.folder, withIntermediateDirectories: true)) != nil,
           clonefile(source.path, copy.path, 0) == 0 {
            chflags(copy.path, 0) // A clone of a locked file is locked too, and couldn't be deleted.
            url = copy
            isClone = true
        } else {
            url = source
            isClone = false
        }
    }

    deinit {
        if isClone { unlink(url.path) }
    }

    static func removeOwn() {
        try? FileManager.default.removeItem(at: folder)
    }

    /// Removes copies left behind by a crash. Folders are named after the process that made them.
    static func removeStale() {
        let folders = (try? FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: nil)) ?? []
        for folder in folders {
            guard let process = pid_t(folder.lastPathComponent), process > 0,
                  kill(process, 0) == -1, errno == ESRCH else { continue }
            try? FileManager.default.removeItem(at: folder)
        }
    }
}

/// A document that is ready to be shown.
struct LoadedPDF {
    enum Failure: LocalizedError {
        case unreadable, locked, empty, incomplete

        var errorDescription: String? {
            switch self {
            case .unreadable: "This PDF can’t be opened. It may be damaged."
            case .locked: "Password-protected PDFs aren’t supported yet."
            case .empty: "This PDF has no pages."
            case .incomplete: "This PDF is still being written."
            }
        }
    }

    let document: PDFDocument
    let pageSizes: [CGSize]
    /// Anything that opens the file again must hold on to this, or the copy is deleted.
    let snapshot: PDFSnapshot

    /// `mustBeComplete` also rejects files that another program is still writing.
    init(_ url: URL, mustBeComplete: Bool = false) throws {
        var snapshot = PDFSnapshot(of: url)
        if mustBeComplete, !Self.hasEndMarker(snapshot.url) { throw Failure.incomplete }
        var document = PDFDocument(url: snapshot.url)
        if document == nil, snapshot.isClone {
            snapshot = PDFSnapshot(of: url, clone: false)
            document = PDFDocument(url: snapshot.url)
        }
        guard let document else { throw Failure.unreadable }
        if document.isLocked { throw Failure.locked }
        guard document.pageCount > 0 else { throw Failure.empty }
        self.document = document
        self.snapshot = snapshot
        pageSizes = (0..<document.pageCount).map { document.page(at: $0)?.displaySize ?? CGSize(width: 595, height: 842) }
        if mustBeComplete, FileSignature(url) != snapshot.signature { throw Failure.incomplete }
    }

    /// A complete PDF ends with %%EOF. PDFKit may open a truncated file by repairing it,
    /// so being able to open one doesn't mean it's complete.
    private static func hasEndMarker(_ url: URL) -> Bool {
        guard let file = try? FileHandle(forReadingFrom: url) else { return false }
        defer { try? file.close() }
        guard let size = try? file.seekToEnd(), size > 0,
              (try? file.seek(toOffset: size > 2048 ? size - 2048 : 0)) != nil,
              let tail = try? file.readToEnd() else { return false }
        return tail.range(of: Data("%%EOF".utf8)) != nil
    }
}

/// Loads the new version when a file changes on disk.
///
/// Checking the file's details now and then costs next to nothing. Unlike system
/// notifications, it handles files that are overwritten, replaced, or deleted and recreated.
final class FileWatcher {
    static var interval: TimeInterval = 1.5

    private let locate: () -> URL?
    private let canReload: () -> Bool
    private let onReload: (LoadedPDF) -> Void
    private var loaded: FileSignature?
    private var candidate: FileSignature?
    private var rejected: FileSignature?
    private var isLoading = false
    private var timer: Timer?

    /// Every closure is called on the main thread.
    init(loaded: FileSignature?, locate: @escaping () -> URL?, canReload: @escaping () -> Bool,
         onReload: @escaping (LoadedPDF) -> Void) {
        self.loaded = loaded
        self.locate = locate
        self.canReload = canReload
        self.onReload = onReload
        let timer = Timer(timeInterval: Self.interval, repeats: true) { [weak self] _ in self?.check() }
        timer.tolerance = Self.interval / 3
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
    }

    deinit { timer?.invalidate() }

    func stop() {
        timer?.invalidate()
        timer = nil
    }

    private func check() {
        guard !isLoading else { return }
        guard let url = locate(), let current = FileSignature(url), current != loaded, current != rejected else {
            candidate = nil
            return
        }
        // It has to stay the same for one whole interval first.
        guard current == candidate else {
            candidate = current
            return
        }
        guard canReload() else { return }
        isLoading = true
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let result = try? LoadedPDF(url, mustBeComplete: true)
            DispatchQueue.main.async { self?.finish(result, expected: current, url: url) }
        }
    }

    private func finish(_ result: LoadedPDF?, expected: FileSignature, url: URL) {
        isLoading = false
        guard timer != nil else { return }
        guard let result else {
            // Don't keep trying a bad file. Any further change makes it worth another try.
            if FileSignature(url) == expected { rejected = expected }
            candidate = nil
            return
        }
        guard result.snapshot.signature == expected, canReload() else { return } // Tries again at the next check.
        loaded = expected
        candidate = nil
        rejected = nil
        onReload(result)
    }
}
