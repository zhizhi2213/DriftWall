import AppKit
import CryptoKit
import SwiftUI

/// Workshop previews, decoded within bounds: they are downloads from strangers and
/// may claim any size or frame count.
nonisolated enum PreviewImage {
    /// Largest picture decoded whole, for animation.
    static let maxAnimatedPixels = 4_096
    static let maxAnimatedFrames = 300
    /// Largest remote preview downloaded for animation (16 MB).
    static let maxRemoteAnimatedBytes = 16 * 1_024 * 1_024
    /// Largest picture a thumbnail is made from.
    static let maxSourcePixels = 8_192

    private nonisolated(unsafe) static let remoteAnimatedCache: NSCache<NSURL, NSImage> = {
        let cache = NSCache<NSURL, NSImage>()
        cache.countLimit = 32
        return cache
    }()

    private actor RemoteAnimatedInFlight {
        private var tasks: [URL: Task<NSImage?, Never>] = [:]

        func run(for url: URL, work: @escaping @Sendable () async -> NSImage?) async -> NSImage? {
            if let existing = tasks[url] {
                return await existing.value
            }
            let task = Task<NSImage?, Never> { await work() }
            tasks[url] = task
            let result = await task.value
            tasks[url] = nil
            return result
        }
    }

    private static let remoteAnimatedInFlight = RemoteAnimatedInFlight()

    private static let remoteAnimatedDiskDir: URL = {
        let dir = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("DriftWall/remote-previews", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }()

    private static func remoteAnimatedDiskURL(for url: URL) -> URL {
        let digest = SHA256.hash(data: Data(url.absoluteString.utf8))
        let hex = digest.map { ($0 < 16 ? "0" : "") + String($0, radix: 16) }.joined()
        return remoteAnimatedDiskDir.appendingPathComponent(hex)
    }

    static func cachedRemoteAnimatedDiskURL(for url: URL) -> URL? {
        let file = remoteAnimatedDiskURL(for: url)
        return FileManager.default.fileExists(atPath: file.path) ? file : nil
    }

    private static let remoteAnimatedSession: URLSession = {
        let configuration = URLSessionConfiguration.default
        configuration.requestCachePolicy = .returnCacheDataElseLoad
        configuration.timeoutIntervalForRequest = 20
        configuration.httpMaximumConnectionsPerHost = 4
        configuration.httpShouldSetCookies = false
        configuration.httpCookieAcceptPolicy = .never
        return URLSession(configuration: configuration)
    }()

    /// A still of at most `maxPixels` on a side.
    static func thumbnail(at url: URL, maxPixels: Int) -> NSImage? {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, [kCGImageSourceShouldCache: false] as CFDictionary)
        else { return nil }
        return thumbnail(of: source, maxPixels: maxPixels)
    }

    /// A still of at most `maxPixels` on a side, from an image file's bytes.
    static func thumbnail(of data: Data, maxPixels: Int) -> NSImage? {
        guard let source = CGImageSourceCreateWithData(data as CFData, [kCGImageSourceShouldCache: false] as CFDictionary)
        else { return nil }
        return thumbnail(of: source, maxPixels: maxPixels)
    }

    /// The first frame of an image file from its leading bytes, or `nil` when they end
    /// before the frame does.
    static func firstFrame(ofPartial data: Data, maxPixels: Int) -> NSImage? {
        let source = CGImageSourceCreateIncremental(nil)
        CGImageSourceUpdateData(source, data as CFData, false)
        guard CGImageSourceGetStatusAtIndex(source, 0) == .statusComplete else { return nil }
        return thumbnail(of: source, maxPixels: maxPixels)
    }

    private static func thumbnail(of source: CGImageSource, maxPixels: Int) -> NSImage? {
        guard fits(source, within: maxSourcePixels) else { return nil }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixels,
        ]
        guard let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else { return nil }
        return NSImage(cgImage: image, size: NSSize(width: image.width, height: image.height))
    }

    /// The whole file, for `NSImageView` to animate, when every frame fits in memory;
    /// otherwise a still.
    static func animated(at url: URL) -> NSImage? {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
              CGImageSourceGetCount(source) <= maxAnimatedFrames, fits(source, within: maxAnimatedPixels),
              let image = NSImage(contentsOf: url)
        else { return thumbnail(at: url, maxPixels: 1_280) }
        return image
    }

    /// ``animated(at:)`` decoded off the main actor.
    @concurrent
    static func animatedImage(at url: URL) async -> NSImage? {
        animated(at: url)
    }

    static func cachedRemoteAnimated(at url: URL?) -> NSImage? {
        url.flatMap { unsafe remoteAnimatedCache.object(forKey: $0 as NSURL) }
    }

    static func removeAllRemoteAnimated() {
        unsafe remoteAnimatedCache.removeAllObjects()
    }

    /// Downloads a remote Workshop preview image/GIF within size and frame bounds for playback,
    /// with on-disk caching and in-flight deduplication across hover, inspector, and sheet views.
    @concurrent
    static func remoteAnimated(at url: URL?) async -> NSImage? {
        guard let url, !url.isFileURL else { return nil }
        if let cached = unsafe remoteAnimatedCache.object(forKey: url as NSURL) {
            return cached
        }
        return await remoteAnimatedInFlight.run(for: url) {
            if let cached = unsafe remoteAnimatedCache.object(forKey: url as NSURL) {
                return cached
            }
            let diskFile = remoteAnimatedDiskURL(for: url)
            let data: Data
            if let cachedData = try? Data(contentsOf: diskFile),
               !cachedData.isEmpty, cachedData.count <= maxRemoteAnimatedBytes {
                DiskCacheMaintenance.touch(diskFile)
                data = cachedData
            } else {
                guard let (fetched, response) = try? await remoteAnimatedSession.data(from: url),
                      (response as? HTTPURLResponse)?.statusCode == 200,
                      !fetched.isEmpty, fetched.count <= maxRemoteAnimatedBytes
                else { return nil }
                data = fetched
                try? fetched.write(to: diskFile, options: .atomic)
            }
            let image: NSImage?
            if let source = CGImageSourceCreateWithData(data as CFData, nil),
               CGImageSourceGetCount(source) <= maxAnimatedFrames,
               fits(source, within: maxAnimatedPixels),
               let full = NSImage(data: data) {
                image = full
            } else {
                image = thumbnail(of: data, maxPixels: 1_280)
            }
            guard let image else { return nil }
            unsafe remoteAnimatedCache.setObject(image, forKey: url as NSURL)
            return image
        }
    }

    private static func fits(_ source: CGImageSource, within limit: Int) -> Bool {
        guard let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = properties[kCGImagePropertyPixelWidth] as? Int,
              let height = properties[kCGImagePropertyPixelHeight] as? Int
        else { return false }
        return (1 ... limit).contains(width) && (1 ... limit).contains(height)
    }
}

extension NSImage {
    /// The size in pixels of the image's largest representation.
    var pixelSize: CGSize {
        guard let rep = representations.max(by: { $0.pixelsWide < $1.pixelsWide }),
              rep.pixelsWide > 0, rep.pixelsHigh > 0
        else { return size }
        return CGSize(width: rep.pixelsWide, height: rep.pixelsHigh)
    }
}

/// An image that plays when it is an animated GIF.
struct AnimatedImageView: NSViewRepresentable {
    let image: NSImage
    var isAnimating = true

    func makeNSView(context _: Context) -> NSImageView {
        let view = NSImageView()
        view.animates = isAnimating
        view.imageScaling = .scaleProportionallyUpOrDown
        view.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        view.setContentCompressionResistancePriority(.defaultLow, for: .vertical)
        view.image = image
        return view
    }

    func updateNSView(_ view: NSImageView, context _: Context) {
        if view.image !== image {
            view.image = image
        }
        if view.animates != isAnimating {
            view.animates = isAnimating
        }
    }
}

/// A Wallpaper Engine preview fit inside the frame at no more than one image pixel per
/// screen pixel, centered on a dark fill. Previews are often 256 pixels a side, so
/// filling a tile would blow them up into blocks.
struct ActualSizeFrame<Content: View>: View {
    let pixelSize: CGSize
    @ViewBuilder var content: Content

    @Environment(\.displayScale) private var displayScale

    var body: some View {
        ZStack {
            Rectangle()
                .fill(.black)
            content
                .aspectRatio(pixelSize.width / max(pixelSize.height, 1), contentMode: .fit)
                .frame(maxWidth: pixelSize.width / displayScale, maxHeight: pixelSize.height / displayScale)
        }
    }
}

extension View {
    /// How a download that can't become a video is drawn, the same in the grid and the
    /// inspector.
    func unsupportedDimming(_ isDimmed: Bool) -> some View {
        saturation(isDimmed ? 0.2 : 1)
            .opacity(isDimmed ? 0.55 : 1)
    }
}

// MARK: - Make Videos sheet

/// Names the wallpapers about to become videos and asks how to make them.
struct MakeVideosSheet: View {
    @Environment(LibraryStore.self) private var store
    @Environment(WorkshopLibrary.self) private var workshop
    @Environment(\.dismiss) private var dismiss

    private enum Metrics {
        static let width: CGFloat = 440
        static let rowHeight: CGFloat = 38
        static let visibleRows: CGFloat = 4.5
    }

    private struct SizeOption: Hashable {
        let width: Int
        let height: Int
        let label: String
    }

    private var sizeOptions: [SizeOption] {
        var options: [SizeOption] = []
        if let screen = NSScreen.screens.max(by: { $0.frame.width < $1.frame.width }) {
            let width = Int(screen.frame.width * screen.backingScaleFactor)
            let height = Int(screen.frame.height * screen.backingScaleFactor)
            options.append(SizeOption(
                width: width, height: height,
                label: String(localized: "This Mac’s display (\(width) × \(height))"),
            ))
        }
        options += [
            SizeOption(width: 3_840, height: 2_160, label: "4K (3840 × 2160)"),
            SizeOption(width: 2_560, height: 1_440, label: "1440p (2560 × 1440)"),
            SizeOption(width: 1_920, height: 1_080, label: "1080p (1920 × 1080)"),
        ]
        var seen = Set<String>()
        return options.filter { seen.insert("\($0.width)x\($0.height)").inserted }
    }

    var body: some View {
        @Bindable var workshop = workshop
        let items = store.renderableSelection
        VStack(alignment: .leading, spacing: 16) {
            Text(items.count == 1 ? "Make Video" : "Make \(items.count) Videos")
                .font(.headline)

            wallpapers(items)

            Form {
                Picker("Size", selection: sizeBinding) {
                    ForEach(sizeOptions, id: \.self) { option in
                        Text(verbatim: option.label).tag(option)
                    }
                }
                Picker("Frame Rate", selection: $workshop.settings.fps) {
                    Text("30 fps").tag(30)
                    Text("60 fps").tag(60)
                }
                Picker("Format", selection: $workshop.settings.codec) {
                    Text("HEVC (smaller)").tag(WEBakeSettings.Codec.hevc)
                    Text("H.264").tag(WEBakeSettings.Codec.h264)
                }
                Picker("Loop", selection: $workshop.settings.loopLength) {
                    Text("Automatic").tag(Double?.none)
                    Text("10 seconds").tag(Double?.some(10))
                    Text("20 seconds").tag(Double?.some(20))
                    Text("30 seconds").tag(Double?.some(30))
                    Text("60 seconds").tag(Double?.some(60))
                }
            }
            .formStyle(.columns)

            HStack {
                Spacer()
                Button("Cancel", role: .cancel) { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button(items.count == 1 ? "Make Video" : "Make \(items.count) Videos") {
                    workshop.makeVideos(items.map(\.id))
                    dismiss()
                }
                .keyboardShortcut(.defaultAction)
                .disabled(items.isEmpty)
            }
        }
        .padding(20)
        .frame(width: Metrics.width)
    }

    /// The wallpapers, each with what its video leaves out.
    private func wallpapers(_ items: [WorkshopItem]) -> some View {
        ScrollView {
            VStack(spacing: 0) {
                ForEach(items) { item in
                    HStack(spacing: 10) {
                        RowThumbnail(url: item.preview, placeholder: item.kind.symbol)
                        Text(verbatim: item.title)
                            .lineLimit(1)
                            .truncationMode(.middle)
                        Spacer(minLength: 8)
                        if case let .partial(omissions) = workshop.assessments[item.id] {
                            Text("Without \(omissions.formatted(.list(type: .and)))")
                                .font(.callout)
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                        }
                    }
                    .padding(.horizontal, 10)
                    .frame(height: Metrics.rowHeight)
                    .overlay(alignment: .top) {
                        if item.id != items.first?.id {
                            Divider()
                                .padding(.leading, 10)
                        }
                    }
                }
            }
        }
        .frame(height: min(CGFloat(items.count), Metrics.visibleRows) * Metrics.rowHeight)
        .background(.quinary, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
    }

    private var sizeBinding: Binding<SizeOption> {
        Binding(
            get: {
                sizeOptions.first { $0.width == workshop.settings.width && $0.height == workshop.settings.height }
                    ?? sizeOptions[0]
            },
            set: {
                workshop.settings.width = $0.width
                workshop.settings.height = $0.height
            },
        )
    }
}
