import Accelerate
import IOSurface
import PDFium
import PDFKit

/// A rectangle of one page at a given scale. Pixels, origin at the page's top-left corner.
struct RenderKey: Hashable {
    let page: Int
    let scale: CGFloat
    let x, y, width, height: Int
}

/// The only thing a PDF engine has to provide. Each worker thread owns its own instance.
protocol PageRasterizer: AnyObject {
    func render(_ key: RenderKey) -> PageImage?
}

extension PDFPage {
    /// Page size as displayed, after cropping and rotation.
    var displaySize: CGSize {
        let size = bounds(for: .cropBox).size
        return rotation % 180 == 0 ? size : CGSize(width: size.height, height: size.width)
    }
}

/// Bitmaps live in memory shared with the GPU. With a CGImage, Core Animation would
/// keep its own second copy of every page.
typealias PageImage = IOSurface

/// Creates a white surface, lets `draw` fill it (BGRA, top row first) and makes it opaque.
private func makeImage(_ key: RenderKey, draw: (UnsafeMutableRawPointer, Int) -> Bool) -> PageImage? {
    guard let surface = IOSurface(properties: [
        .width: key.width, .height: key.height, .bytesPerElement: 4,
        .bytesPerRow: IOSurfaceAlignProperty(kIOSurfaceBytesPerRow, key.width * 4),
        .pixelFormat: kCVPixelFormatType_32BGRA,
    ]) else { return nil }
    if let profile = CGColorSpace(name: CGColorSpace.sRGB)?.copyPropertyList() {
        IOSurfaceSetValue(surface, kIOSurfaceColorSpace, profile)
    }
    surface.lock(options: [], seed: nil)
    defer { surface.unlock(options: [], seed: nil) }
    memset(surface.baseAddress, 0xFF, surface.bytesPerRow * key.height)
    guard draw(surface.baseAddress, surface.bytesPerRow) else { return nil }
    // Engines leave the fourth byte undefined, but the GPU reads it as alpha.
    var buffer = vImage_Buffer(data: surface.baseAddress, height: vImagePixelCount(key.height),
                               width: vImagePixelCount(key.width), rowBytes: surface.bytesPerRow)
    vImageOverwriteChannelsWithScalar_ARGB8888(255, &buffer, &buffer, 0x1, vImage_Flags(kvImageNoFlags))
    return surface
}

/// About 6x faster than PDFKit on zoomed tiles, as long as the page stays loaded:
/// most of the time goes into parsing it, so recently used pages are kept open.
final class PDFiumRasterizer: PageRasterizer {
    /// PDFium isn't thread-safe, not even across separate documents.
    private static let lock = NSLock()
    private static let initialize: Void = FPDF_InitLibrary()
    private static let maxOpenPages = 6

    private let snapshot: PDFSnapshot
    private let document: FPDF_DOCUMENT
    private var openPages: [(index: Int, page: FPDF_PAGE)] = []

    init?(snapshot: PDFSnapshot) {
        Self.lock.lock()
        defer { Self.lock.unlock() }
        _ = Self.initialize
        guard let document = FPDF_LoadDocument(snapshot.url.path, nil) else { return nil }
        self.snapshot = snapshot
        self.document = document
    }

    deinit {
        Self.lock.lock()
        openPages.forEach { FPDF_ClosePage($0.page) }
        FPDF_CloseDocument(document)
        Self.lock.unlock()
    }

    private func page(at index: Int) -> FPDF_PAGE? {
        if let position = openPages.firstIndex(where: { $0.index == index }) {
            openPages.append(openPages.remove(at: position))
            return openPages.last?.page
        }
        guard let page = FPDF_LoadPage(document, Int32(index)) else { return nil }
        if openPages.count >= Self.maxOpenPages { FPDF_ClosePage(openPages.removeFirst().page) }
        openPages.append((index, page))
        return page
    }

    func render(_ key: RenderKey) -> PageImage? {
        Self.lock.lock()
        defer { Self.lock.unlock() }
        guard let page = page(at: key.page) else { return nil }
        let width = (CGFloat(FPDF_GetPageWidthF(page)) * key.scale).rounded()
        let height = (CGFloat(FPDF_GetPageHeightF(page)) * key.scale).rounded()
        return makeImage(key) { data, bytesPerRow in
            guard let bitmap = FPDFBitmap_CreateEx(Int32(key.width), Int32(key.height), FPDFBitmap_BGRx, data, Int32(bytesPerRow))
            else { return false }
            // FPDF_ANNOT includes existing highlights and notes.
            FPDF_RenderPageBitmap(bitmap, page, Int32(-key.x), Int32(-key.y), Int32(width), Int32(height), 0, FPDF_ANNOT)
            FPDFBitmap_Destroy(bitmap)
            return true
        }
    }
}

/// Draws the thumbnails, and whole files that PDFium can't open.
final class PDFKitRasterizer: PageRasterizer {
    /// PDFKit holds on to what it loads for each page. Reopening the file now and then frees it.
    private static let rendersPerDocument = 40
    private let snapshot: PDFSnapshot
    private var document: PDFDocument?
    private var renders = 0

    init(snapshot: PDFSnapshot) { self.snapshot = snapshot }

    func render(_ key: RenderKey) -> PageImage? {
        if document == nil || renders >= Self.rendersPerDocument {
            document = PDFDocument(url: snapshot.url)
            renders = 0
        }
        renders += 1
        guard let page = document?.page(at: key.page), let space = CGColorSpace(name: CGColorSpace.sRGB) else { return nil }
        return makeImage(key) { data, bytesPerRow in
            guard let context = CGContext(
                data: data, width: key.width, height: key.height, bitsPerComponent: 8, bytesPerRow: bytesPerRow, space: space,
                bitmapInfo: CGImageAlphaInfo.noneSkipFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)
            else { return false }
            let pageHeight = page.displaySize.height * key.scale
            context.translateBy(x: -CGFloat(key.x), y: -(pageHeight - CGFloat(key.y + key.height)))
            context.scaleBy(x: key.scale, y: key.scale)
            page.draw(with: .cropBox, to: context)
            return true
        }
    }
}

/// Renders on background threads. The pending list is replaced on every scroll,
/// so work for pages that have already gone past is never started.
final class RenderQueue {
    private final class State {
        let condition = NSCondition()
        var wanted: [RenderKey] = []
        var busy: Set<RenderKey> = []
        var failed: Set<RenderKey> = []
        var stopped = false
        var deliver: ((RenderKey, PageImage) -> Void)?
    }

    private let state = State()

    /// Called on the main thread.
    var onImage: ((RenderKey, PageImage) -> Void)? {
        get { state.deliver }
        set { state.deliver = newValue }
    }

    init(workers: Int, qualityOfService: QualityOfService = .userInitiated, makeRasterizer: @escaping () -> PageRasterizer) {
        for index in 0..<workers {
            let thread = Thread { [state] in Self.work(state, makeRasterizer()) }
            thread.name = "Render \(index)"
            thread.qualityOfService = qualityOfService
            thread.stackSize = 8 << 20
            thread.start()
        }
    }

    deinit {
        state.condition.lock()
        state.stopped = true
        state.condition.broadcast()
        state.condition.unlock()
    }

    /// Highest priority first.
    func setWanted(_ keys: [RenderKey]) {
        state.condition.lock()
        state.wanted = keys.filter { !state.busy.contains($0) && !state.failed.contains($0) }
        if !state.wanted.isEmpty { state.condition.broadcast() }
        state.condition.unlock()
    }

    private static func work(_ state: State, _ rasterizer: PageRasterizer) {
        while true {
            state.condition.lock()
            while state.wanted.isEmpty && !state.stopped { state.condition.wait() }
            if state.stopped {
                state.condition.unlock()
                return
            }
            let key = state.wanted.removeFirst()
            state.busy.insert(key)
            state.condition.unlock()

            let image = autoreleasepool { rasterizer.render(key) }
            DispatchQueue.main.async {
                // Cleared only on delivery, so the same tile can't be requested twice in between.
                state.condition.lock()
                state.busy.remove(key)
                if image == nil { state.failed.insert(key) }
                let stopped = state.stopped
                state.condition.unlock()
                if let image, !stopped { state.deliver?(key, image) }
            }
        }
    }
}

/// Memory-bounded image cache. The system can also empty it when memory runs low.
final class ImageCache {
    private final class Key: NSObject {
        let value: RenderKey
        init(_ value: RenderKey) { self.value = value }
        override var hash: Int { value.hashValue }
        override func isEqual(_ object: Any?) -> Bool { (object as? Key)?.value == value }
    }

    private let cache = NSCache<Key, PageImage>()

    init(megabytes: Int) { cache.totalCostLimit = megabytes << 20 }

    subscript(key: RenderKey) -> PageImage? {
        get { cache.object(forKey: Key(key)) }
        set {
            guard let newValue else { return }
            cache.setObject(newValue, forKey: Key(key), cost: newValue.allocationSize)
        }
    }
}
