import Foundation
import VideoToolbox

/// A place Wallpaper Engine wallpapers are downloaded to: the Steam library of a
/// Windows Steam in a Wine bottle, Steam for Mac, or a folder the user chose.
nonisolated struct WorkshopSource: Identifiable, Hashable {
    enum Kind: String, Codable {
        case driftwall
        case crossover
        case whisky
        case steam
        case folder
    }

    /// The content folder's path.
    var id: String {
        contentFolder.path
    }

    let kind: Kind
    let label: String
    /// `steamapps/workshop/content/431960`, or the chosen folder.
    let contentFolder: URL
    /// Wallpaper Engine's `assets` folder in the same library: the base shaders and
    /// textures scenes are drawn with.
    let assets: URL?
}

nonisolated enum WorkshopKind: String, Codable {
    case video
    case scene
    case web
    case application
    case unknown

    var name: String {
        switch self {
        case .video: String(localized: "Video")
        case .scene: String(localized: "Scene")
        case .web: String(localized: "Web")
        case .application: String(localized: "Application")
        case .unknown: String(localized: "Unknown")
        }
    }

    /// The SF Symbol that stands for the kind where there is no preview.
    var symbol: String {
        switch self {
        case .video: "film"
        case .scene: "square.stack.3d.up"
        case .web: "globe"
        case .application: "app.dashed"
        case .unknown: "questionmark.square.dashed"
        }
    }
}

nonisolated struct WorkshopItem: Identifiable, Hashable {
    /// The folder's name: the Workshop file id under Steam, anything in an added folder.
    let id: String
    let folder: URL
    let title: String
    let kind: WorkshopKind
    /// The entry file as `project.json` names it.
    let file: String
    /// The entry file, when it lies inside the folder.
    let mainFile: URL?
    let preview: URL?
    let contentRating: String?
    /// Latest change to the download; a newer one than a video was made from means
    /// the author updated the wallpaper.
    let modified: Date
    let sizeOnDisk: Int64
    let sourceID: String
    let assets: URL?

    /// The item's page in Steam, for items Steam downloaded.
    var workshopPageURL: URL? {
        guard !id.isEmpty, id.allSatisfy(\.isNumber) else { return nil }
        return URL(string: "steam://url/CommunityFilePage/\(id)")
    }

    /// The item's page on the web, for items Steam downloaded.
    var workshopWebPageURL: URL? {
        guard !id.isEmpty, id.allSatisfy(\.isNumber) else { return nil }
        return URL(string: "https://steamcommunity.com/sharedfiles/filedetails/?id=\(id)")
    }

    /// The id as a file name stem: Workshop ids are digits; an added folder's name
    /// keeps its letters and digits.
    var fileStem: String {
        let stem = id.filter { $0.isASCII && ($0.isLetter || $0.isNumber) }
        return stem.isEmpty ? "wallpaper" : String(stem.prefix(64))
    }
}

/// Whether Phosphene can make a video of an item, judged without rendering.
nonisolated enum WorkshopAssessment: Hashable {
    /// Renders with everything it shows.
    case ready
    /// Renders, leaving these out.
    case partial([String])
    /// Cannot become a video, for this reason.
    case unsupported(String)

    var isRenderable: Bool {
        if case .unsupported = self {
            return false
        }
        return true
    }
}

/// Container, codec, and local playback/transcode compatibility for a downloaded or remote item.
nonisolated struct WorkshopVideoInfo: Equatable, Sendable {
    let formatLabel: String
    let isSupported: Bool
    let supportSummary: String
    let unsupportedReason: String?

    init(
        formatLabel: String,
        isSupported: Bool,
        supportSummary: String,
        unsupportedReason: String? = nil,
    ) {
        self.formatLabel = formatLabel
        self.isSupported = isSupported
        self.supportSummary = supportSummary
        self.unsupportedReason = unsupportedReason
    }
}

/// What a library entry made from a Workshop item records about it.
nonisolated struct WorkshopRecord: Codable {
    let publishedFileID: String
    let sourceModified: Date
    let renderedAt: Date
    /// `nil` for a video item, which is added as it is.
    let settings: WEBakeSettings?
    let loopDuration: Double
    let seamless: Bool
    let omissions: [String]
}

nonisolated enum WorkshopDiscovery {
    static let appID = "431960"
    static let workshopURL = URL(string: "steam://url/SteamWorkshopPage/431960")!
    static let workshopWebURL = URL(string: "https://steamcommunity.com/app/431960/workshop/")!

    /// Built-in DriftWall workshop root under Application Support.
    static var builtInRootURL: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Application Support/DriftWall/Workshop", isDirectory: true)
    }

    static var builtInContentFolderURL: URL {
        builtInRootURL.appendingPathComponent("content/\(appID)", isDirectory: true)
    }

    static var builtInAssetsFolderURL: URL {
        builtInRootURL.appendingPathComponent("assets", isDirectory: true)
    }

    // MARK: - Sources

    /// DriftWall's built-in downloads first, then any existing Steam library on this Mac,
    /// then the folders the user added.
    static func findSources(manualFolders: [URL]) -> [WorkshopSource] {
        let home = FileManager.default.homeDirectoryForCurrentUser
        var sources: [WorkshopSource] = []

        let builtInContent = builtInContentFolderURL
        let builtInAssets = builtInAssetsFolderURL
        let hasBuiltInContent = isDirectory(builtInContent)
        let hasBuiltInAssets = isDirectory(builtInAssets)
        if hasBuiltInContent || hasBuiltInAssets {
            sources.append(WorkshopSource(
                kind: .driftwall,
                label: "DriftWall",
                contentFolder: builtInContent,
                assets: hasBuiltInAssets ? builtInAssets : nil,
            ))
        }

        let bottleRoots: [(WorkshopSource.Kind, String, URL)] = [
            (.crossover, "CrossOver", home.appendingPathComponent("Library/Application Support/CrossOver/Bottles")),
            (.whisky, "Whisky", home.appendingPathComponent("Library/Containers/com.isaacmarovitz.Whisky/Bottles")),
        ]
        for (kind, name, root) in bottleRoots {
            for bottle in subdirectories(of: root) {
                let bottleName = bottle.lastPathComponent
                let label = bottleName == "Steam" ? name : "\(name) · \(bottleName)"
                for program in ["drive_c/Program Files (x86)/Steam", "drive_c/Program Files/Steam"] {
                    let steam = bottle.appendingPathComponent(program)
                    guard isDirectory(steam.appendingPathComponent("steamapps")) else { continue }
                    for library in libraryRoots(steam: steam, bottle: bottle) {
                        if let source = source(library: library, kind: kind, label: label, primary: steam) {
                            sources.append(source)
                        }
                    }
                }
            }
        }
        let macSteam = home.appendingPathComponent("Library/Application Support/Steam")
        for library in libraryRoots(steam: macSteam, bottle: nil) {
            if let source = source(library: library, kind: .steam, label: "Steam", primary: macSteam) {
                sources.append(source)
            }
        }
        for folder in manualFolders {
            let source = manualSource(folder)
            if !sources.contains(where: { $0.id == source.id }) {
                sources.append(source)
            }
        }
        return sources
    }

    private static func source(
        library: URL, kind: WorkshopSource.Kind, label: String, primary: URL,
    ) -> WorkshopSource? {
        let steamapps = library.appendingPathComponent("steamapps")
        let content = steamapps.appendingPathComponent("workshop/content/\(appID)")
        let assets = steamapps.appendingPathComponent("common/wallpaper_engine/assets")
        let hasContent = isDirectory(content)
        let hasAssets = isDirectory(assets)
        guard hasContent || hasAssets else { return nil }
        let suffix = library.standardizedFileURL == primary.standardizedFileURL ? "" : " · \(library.lastPathComponent)"
        return WorkshopSource(
            kind: kind, label: label + suffix, contentFolder: content, assets: hasAssets ? assets : nil,
        )
    }

    /// The Steam folder plus every library `libraryfolders.vdf` lists. Windows paths
    /// in a bottle resolve through its `dosdevices` drive links.
    private static func libraryRoots(steam: URL, bottle: URL?) -> [URL] {
        var roots = [steam]
        let vdf = steam.appendingPathComponent("steamapps/libraryfolders.vdf")
        guard let text = try? String(contentsOf: vdf, encoding: .utf8) else {
            return isDirectory(steam) ? roots : []
        }
        for match in text.matches(of: /"path"\s+"([^"]+)"/) {
            let raw = String(match.output.1).replacingOccurrences(of: "\\\\", with: "\\")
            var url: URL?
            if let bottle, raw.count >= 2, raw.dropFirst().first == ":" {
                let drive = raw.prefix(1).lowercased()
                let rest = raw.dropFirst(2).replacingOccurrences(of: "\\", with: "/")
                let device = bottle.appendingPathComponent("dosdevices/\(drive):").resolvingSymlinksInPath()
                let base = isDirectory(device) ? device : (drive == "c" ? bottle.appendingPathComponent("drive_c") : nil)
                url = base.map { $0.appendingPathComponent(String(rest.drop { $0 == "/" })) }
            } else if raw.hasPrefix("/") {
                url = URL(fileURLWithPath: raw)
            }
            if let url, isDirectory(url),
               !roots.contains(where: { $0.resolvingSymlinksInPath() == url.resolvingSymlinksInPath() }) {
                roots.append(url)
            }
        }
        return roots
    }

    /// A user-chosen folder: a Steam folder, its `steamapps`, the Workshop content
    /// folder, or any folder of wallpaper folders.
    static func manualSource(_ folder: URL) -> WorkshopSource {
        var content = folder
        let candidates = [
            folder.appendingPathComponent("steamapps/workshop/content/\(appID)"),
            folder.appendingPathComponent("workshop/content/\(appID)"),
            folder.appendingPathComponent("content/\(appID)"),
            folder.appendingPathComponent(appID),
        ]
        if let found = candidates.first(where: isDirectory) {
            content = found
        }
        var assets: URL?
        var level = content
        for _ in 0 ..< 6 {
            for relative in ["steamapps/common/wallpaper_engine/assets", "common/wallpaper_engine/assets"] {
                let url = level.appendingPathComponent(relative)
                if isDirectory(url) {
                    assets = url
                }
            }
            if assets != nil {
                break
            }
            level.deleteLastPathComponent()
        }
        return WorkshopSource(kind: .folder, label: folder.lastPathComponent, contentFolder: content, assets: assets)
    }

    // MARK: - Items

    static func items(in source: WorkshopSource) -> [WorkshopItem] {
        let folders = FileManager.default.fileExists(
            atPath: source.contentFolder.appendingPathComponent("project.json").path,
        ) ? [source.contentFolder] : subdirectories(of: source.contentFolder)
        return folders.compactMap { item(at: $0, source: source) }
    }

    /// Files counted toward an item's size and date; a download is a few hundred at most.
    private static let maxFilesPerItem = 20_000

    private static func item(at folder: URL, source: WorkshopSource) -> WorkshopItem? {
        guard FileManager.default.fileExists(atPath: folder.appendingPathComponent("project.json").path) else {
            return nil
        }
        let project = WEProject(folder: folder)
        let fileExtension = (project.file as NSString).pathExtension.lowercased()
        var kind = WorkshopKind(rawValue: project.type) ?? .unknown
        if kind == .unknown {
            if ["mp4", "webm", "mov", "m4v"].contains(fileExtension) {
                kind = .video
            } else if WEFileSystem.packageURL(in: folder, sceneFile: project.file) != nil {
                kind = .scene
            }
        }
        let (modified, size) = footprint(of: folder)
        return WorkshopItem(
            id: folder.lastPathComponent,
            folder: folder,
            title: project.title,
            kind: kind,
            file: project.file,
            mainFile: project.mainFile,
            preview: project.preview,
            contentRating: project.contentRating,
            modified: modified,
            sizeOnDisk: size,
            sourceID: source.id,
            assets: source.assets,
        )
    }

    /// The newest file date and the total size of the regular files under `folder`.
    private static func footprint(of folder: URL) -> (modified: Date, size: Int64) {
        var modified = Date.distantPast
        var size: Int64 = 0
        var counted = 0
        let keys: Set<URLResourceKey> = [.contentModificationDateKey, .fileSizeKey, .isRegularFileKey]
        guard let enumerator = FileManager.default.enumerator(
            at: folder, includingPropertiesForKeys: Array(keys), options: [.skipsHiddenFiles],
        ) else { return (modified, size) }
        for case let url as URL in enumerator {
            counted += 1
            guard counted <= maxFilesPerItem else { break }
            guard let values = try? url.resourceValues(forKeys: keys), values.isRegularFile == true else { continue }
            size += Int64(values.fileSize ?? 0)
            if let date = values.contentModificationDate, date > modified {
                modified = date
            }
        }
        return (modified, size)
    }

    // MARK: - Assessment

    static func assess(_ item: WorkshopItem) -> WorkshopAssessment {
        switch item.kind {
        case .video:
            let fileExtension = (item.file as NSString).pathExtension.lowercased()
            guard let mainFile = item.mainFile, FileManager.default.fileExists(atPath: mainFile.path) else {
                return .unsupported(String(localized: "The download isn’t complete."))
            }
            if ["mp4", "mov", "m4v"].contains(fileExtension) {
                return .ready
            }
            if fileExtension == "webm" {
                do {
                    let track = try WebMContainer.inspect(mainFile)
                    if WebMContainer.canTranscode(track) {
                        return .ready
                    }
                    return .unsupported(WebMError.unsupportedCodec(track.codec.displayName).localizedDescription)
                } catch {
                    return .unsupported(error.localizedDescription)
                }
            }
            return .unsupported(String(localized: "This video format isn’t supported yet."))
        case .scene:
            guard let assets = item.assets else {
                return .unsupported(String(
                    localized: "Scenes need Wallpaper Engine’s shared assets. Download them in Settings or from the inspector.",
                ))
            }
            guard GL.shared != nil else { return .unsupported(String(localized: "Scenes need OpenGL.")) }
            do {
                let project = WEProject(folder: item.folder)
                let files = try WEFileSystem(folder: item.folder, assets: assets, sceneFile: project.file)
                let scene = try WEScene(files: files, sceneFile: project.file, properties: project.propertyValues)
                if let blocker = scene.blockers.first {
                    return .unsupported(String(localized: "Uses \(blocker), which Phosphene can’t draw yet."))
                }
                let omissions = scene.skipped.keys.sorted().map(describe)
                return omissions.isEmpty ? .ready : .partial(omissions)
            } catch {
                return .unsupported(error.localizedDescription)
            }
        case .web:
            return .unsupported(String(localized: "Web wallpapers aren’t supported yet."))
        case .application:
            return .unsupported(String(localized: "Application wallpapers are Windows programs."))
        case .unknown:
            return .unsupported(String(localized: "Phosphene doesn’t recognize this wallpaper’s type."))
        }
    }

    /// Probes container and codec details for a downloaded video wallpaper so the UI can display
    /// formats like `WebM · VP9` or `MP4 · VP9` alongside explicit support status.
    static func inspectVideo(_ item: WorkshopItem) async -> WorkshopVideoInfo? {
        guard item.kind == .video,
              let mainFile = item.mainFile,
              FileManager.default.fileExists(atPath: mainFile.path) else {
            return nil
        }
        let ext = (item.file as NSString).pathExtension.lowercased()
        let container = ext == "webm" ? "WebM" : (ext.isEmpty ? String(localized: "Video") : ext.uppercased())

        if ext == "webm" {
            guard let track = try? WebMContainer.inspect(mainFile) else {
                return WorkshopVideoInfo(
                    formatLabel: "WebM",
                    isSupported: false,
                    supportSummary: String(localized: "Unsupported"),
                )
            }
            let format = "WebM · \(track.codec.displayName)"
            if WebMContainer.canNativeDecode(track) {
                return WorkshopVideoInfo(
                    formatLabel: format,
                    isSupported: true,
                    supportSummary: String(localized: "Supported (Hardware Transcode)"),
                )
            }
            if WebMContainer.ffmpegURL() != nil {
                return WorkshopVideoInfo(
                    formatLabel: format,
                    isSupported: true,
                    supportSummary: String(localized: "Supported (ffmpeg Transcode)"),
                )
            }
            return WorkshopVideoInfo(
                formatLabel: format,
                isSupported: false,
                supportSummary: String(localized: "Unsupported"),
                unsupportedReason: WebMError.unsupportedCodec(track.codec.displayName).localizedDescription,
            )
        }

        if ["mp4", "mov", "m4v"].contains(ext) {
            if let codec = await VideoProbe.inspectCodec(mainFile) {
                return WorkshopVideoInfo(
                    formatLabel: "\(container) · \(codec.label)",
                    isSupported: true,
                    supportSummary: codec.isHardwareDecoded
                        ? String(localized: "Supported (Hardware Decode)")
                        : String(localized: "Supported (Software Decode)"),
                )
            }
            return WorkshopVideoInfo(
                formatLabel: container,
                isSupported: true,
                supportSummary: String(localized: "Supported"),
            )
        }

        return WorkshopVideoInfo(
            formatLabel: container,
            isSupported: false,
            supportSummary: String(localized: "Unsupported"),
            unsupportedReason: String(localized: "This video format isn’t supported yet."),
        )
    }

    /// Picks the primary media entry in a Steam depot manifest (ignoring directories, links,
    /// and preview thumbnails) so remote items can be inspected before downloading.
    static func primaryMediaFile(in manifest: SteamDepotManifest) -> SteamDepotManifest.File? {
        let regularFiles = manifest.files.filter { !$0.isDirectory && $0.linkTarget == nil }
        let videoExtensions: Set<String> = ["webm", "mp4", "mov", "m4v", "mkv", "avi", "wmv", "flv"]
        let nonPreviewVideos = regularFiles.filter { file in
            let name = (file.path as NSString).lastPathComponent.lowercased()
            let ext = (name as NSString).pathExtension
            return videoExtensions.contains(ext) && !name.hasPrefix("preview.")
        }
        if let largestVideo = nonPreviewVideos.max(by: { $0.size < $1.size }) {
            return largestVideo
        }
        if let pkg = regularFiles.first(where: { $0.path.lowercased().hasSuffix(".pkg") }) {
            return pkg
        }
        if let scene = regularFiles.first(where: { ($0.path as NSString).lastPathComponent.lowercased() == "scene.json" }) {
            return scene
        }
        if let html = regularFiles.first(where: { $0.path.lowercased().hasSuffix(".html") || $0.path.lowercased().hasSuffix(".htm") }) {
            return html
        }
        if let exe = regularFiles.first(where: { $0.path.lowercased().hasSuffix(".exe") }) {
            return exe
        }
        return nil
    }

    /// Evaluates container, codec, and compatibility from a remote Steam depot manifest and
    /// (for `.webm` files) its first downloaded chunk.
    static func inspectRemoteMedia(manifest: SteamDepotManifest, firstWebMChunk: Data?) -> WorkshopVideoInfo? {
        guard let file = primaryMediaFile(in: manifest) else { return nil }
        let filename = (file.path as NSString).lastPathComponent.lowercased()
        let ext = (filename as NSString).pathExtension

        if ext == "webm" {
            if let firstWebMChunk, let track = try? WebMContainer.inspect(data: firstWebMChunk) {
                let format = "WebM · \(track.codec.displayName)"
                if WebMContainer.canNativeDecode(track) {
                    return WorkshopVideoInfo(
                        formatLabel: format,
                        isSupported: true,
                        supportSummary: String(localized: "Supported (Hardware Transcode)"),
                    )
                }
                if WebMContainer.ffmpegURL() != nil {
                    return WorkshopVideoInfo(
                        formatLabel: format,
                        isSupported: true,
                        supportSummary: String(localized: "Supported (ffmpeg Transcode)"),
                    )
                }
                return WorkshopVideoInfo(
                    formatLabel: format,
                    isSupported: false,
                    supportSummary: String(localized: "Unsupported"),
                    unsupportedReason: WebMError.unsupportedCodec(track.codec.displayName).localizedDescription,
                )
            }
            return WorkshopVideoInfo(
                formatLabel: "WebM",
                isSupported: true,
                supportSummary: String(localized: "WebM (Check After Download)"),
            )
        }

        if ["mp4", "mov", "m4v"].contains(ext) {
            return WorkshopVideoInfo(
                formatLabel: ext.uppercased(),
                isSupported: true,
                supportSummary: String(localized: "Supported"),
            )
        }

        if ["mkv", "avi", "wmv", "flv"].contains(ext) {
            return WorkshopVideoInfo(
                formatLabel: ext.uppercased(),
                isSupported: false,
                supportSummary: String(localized: "Unsupported"),
                unsupportedReason: String(localized: "This video format isn’t supported yet."),
            )
        }

        if ext == "pkg" || filename == "scene.json" {
            return WorkshopVideoInfo(
                formatLabel: String(localized: "Scene"),
                isSupported: true,
                supportSummary: String(localized: "Supported (Scene Render)"),
            )
        }

        if ext == "html" || ext == "htm" {
            return WorkshopVideoInfo(
                formatLabel: String(localized: "Web"),
                isSupported: false,
                supportSummary: String(localized: "Unsupported"),
                unsupportedReason: String(localized: "Web wallpapers aren’t supported yet."),
            )
        }

        if ext == "exe" {
            return WorkshopVideoInfo(
                formatLabel: String(localized: "Application"),
                isSupported: false,
                supportSummary: String(localized: "Unsupported"),
                unsupportedReason: String(localized: "Application wallpapers are Windows programs."),
            )
        }

        return nil
    }

    private static func describe(_ feature: String) -> String {
        switch feature {
        case "sound": String(localized: "sound")
        case "text": String(localized: "text and clocks")
        case "particles": String(localized: "some particles")
        case "3D models": String(localized: "3D models")
        default: feature
        }
    }

    // MARK: - Files

    /// Remove one downloaded wallpaper folder from disk.
    /// Built-in DriftWall downloads are deleted immediately to reclaim space;
    /// items inside external Steam or manually added folders are moved to the Trash.
    static func removeDownload(
        _ item: WorkshopItem,
        builtInRoot: URL = builtInContentFolderURL,
    ) throws {
        let folder = item.folder.standardizedFileURL
        guard folder.isFileURL, folder.path != "/" else {
            throw CocoaError(.fileWriteInvalidFileName)
        }
        if !item.sourceID.isEmpty {
            let sourceRoot = URL(fileURLWithPath: item.sourceID)
            guard PathSafety.contained(folder, in: sourceRoot) else {
                throw CocoaError(.fileWriteInvalidFileName)
            }
        }
        let fileManager = FileManager.default
        guard fileManager.fileExists(atPath: folder.path) else { return }
        guard fileManager.fileExists(atPath: folder.appendingPathComponent("project.json").path) else {
            throw CocoaError(.fileWriteInvalidFileName)
        }
        let isBuiltIn = PathSafety.contained(folder, in: builtInRoot)
            && folder.resolvingSymlinksInPath() != builtInRoot.standardizedFileURL.resolvingSymlinksInPath()
        do {
            if isBuiltIn {
                try fileManager.removeItem(at: folder)
            } else {
                try unsafe fileManager.trashItem(at: folder, resultingItemURL: nil)
            }
        } catch let error as CocoaError where error.code == .fileNoSuchFile {
            // Already removed on disk.
        }
    }

    private static func isDirectory(_ url: URL) -> Bool {
        (try? url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true
    }

    private static func subdirectories(of url: URL) -> [URL] {
        ((try? FileManager.default.contentsOfDirectory(
            at: url, includingPropertiesForKeys: [.isDirectoryKey], options: [.skipsHiddenFiles],
        )) ?? []).filter(isDirectory)
    }
}

// MARK: - WebM Container Inspection & Demuxing

nonisolated enum WebMCodec: Equatable, Sendable {
    case vp9
    case av1
    case vp8
    case other(String)

    var displayName: String {
        switch self {
        case .vp9: "VP9"
        case .av1: "AV1"
        case .vp8: "VP8"
        case let .other(id): id
        }
    }

    init(matroskaCodecID: String) {
        switch matroskaCodecID {
        case "V_VP9": self = .vp9
        case "V_AV1": self = .av1
        case "V_VP8": self = .vp8
        default: self = .other(matroskaCodecID)
        }
    }
}

nonisolated struct WebMColorInfo: Equatable, Sendable {
    var matrixCoefficients: UInt8?
    var bitsPerChannel: UInt8?
    var range: UInt8?
    var transferCharacteristics: UInt8?
    var primaries: UInt8?
}

nonisolated struct WebMTrackInfo: Equatable, Sendable {
    let trackNumber: UInt64
    let codec: WebMCodec
    let width: Int
    let height: Int
    let timecodeScale: UInt64
    let defaultDuration: UInt64?
    let durationSeconds: Double?
    let codecPrivate: Data?
    let color: WebMColorInfo

    var isHDR: Bool {
        color.transferCharacteristics == 16 || color.transferCharacteristics == 18
    }
}

nonisolated struct WebMFrame: Equatable, Sendable {
    let ptsNanoseconds: Int64
    let isKeyframe: Bool
    let isInvisible: Bool
    let data: Data
}

nonisolated enum WebMError: LocalizedError, Equatable {
    case invalidContainer
    case noVideoTrack
    case unsupportedCodec(String)
    case noFrames
    case decodeFailed(String)

    var errorDescription: String? {
        switch self {
        case .invalidContainer:
            String(localized: "The WebM file is corrupted or incomplete.")
        case .noVideoTrack:
            String(localized: "No video track found in this WebM file.")
        case let .unsupportedCodec(name):
            String(localized: "WebM codec \(name) isn’t supported on this Mac without ffmpeg.")
        case .noFrames:
            String(localized: "No decodable video frames were found in this WebM file.")
        case let .decodeFailed(reason):
            reason
        }
    }
}

/// Pure-Swift EBML / Matroska parser for WebM video files (VP9 / AV1 / VP8).
nonisolated enum WebMContainer {
    private enum ElementID {
        static let ebml: UInt64 = 0x1A45_DFA3
        static let segment: UInt64 = 0x1853_8067
        static let info: UInt64 = 0x1549_A966
        static let timecodeScale: UInt64 = 0x2AD7_B1
        static let duration: UInt64 = 0x4489
        static let tracks: UInt64 = 0x1654_AE6B
        static let trackEntry: UInt64 = 0xAE
        static let trackNumber: UInt64 = 0xD7
        static let trackType: UInt64 = 0x83
        static let defaultDuration: UInt64 = 0x23E3_83
        static let codecID: UInt64 = 0x86
        static let codecPrivate: UInt64 = 0x63A2
        static let video: UInt64 = 0xE0
        static let pixelWidth: UInt64 = 0xB0
        static let pixelHeight: UInt64 = 0xBA
        static let colour: UInt64 = 0x55B0
        static let matrixCoefficients: UInt64 = 0x55B1
        static let bitsPerChannel: UInt64 = 0x55B2
        static let range: UInt64 = 0x55B9
        static let transferCharacteristics: UInt64 = 0x55BA
        static let primaries: UInt64 = 0x55BB
        static let cluster: UInt64 = 0x1F43_B675
        static let clusterTimecode: UInt64 = 0xE7
        static let blockGroup: UInt64 = 0xA0
        static let block: UInt64 = 0xA1
        static let simpleBlock: UInt64 = 0xA3
    }

    private static let defaultTimecodeScale: UInt64 = 1_000_000
    private static let headerProbeBytes = 1_048_576

    static func ffmpegURL() -> URL? {
        for path in ["/opt/homebrew/bin/ffmpeg", "/usr/local/bin/ffmpeg", "/usr/bin/ffmpeg"]
            where FileManager.default.isExecutableFile(atPath: path) {
            return URL(fileURLWithPath: path)
        }
        return nil
    }

    static func canNativeDecode(_ track: WebMTrackInfo) -> Bool {
        VideoProbe.registerSupplementalDecoders()
        switch track.codec {
        case .vp9:
            guard VTIsHardwareDecodeSupported(kCMVideoCodecType_VP9) else { return false }
            let features = parseVP9CodecPrivate(track.codecPrivate)
            if let depth = features.bitDepth ?? track.color.bitsPerChannel, depth != 8, depth != 10 {
                return false
            }
            if let profile = features.profile, profile != 0, profile != 2 {
                return false
            }
            if let chroma = features.chromaSubsampling, chroma > 1 {
                return false
            }
            return true
        case .av1:
            return VTIsHardwareDecodeSupported(kCMVideoCodecType_AV1)
                && !(track.codecPrivate?.isEmpty ?? true)
        case .vp8, .other:
            return false
        }
    }

    static func canTranscode(_ track: WebMTrackInfo) -> Bool {
        canNativeDecode(track) || ffmpegURL() != nil
    }

    /// Reads the EBML header, `Info`, and `Tracks` elements without loading media clusters.
    static func inspect(_ url: URL) throws -> WebMTrackInfo {
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        let prefix = try handle.read(upToCount: headerProbeBytes) ?? Data()
        if let info = try? inspect(data: prefix) {
            return info
        }
        let full = try Data(contentsOf: url, options: .mappedIfSafe)
        return try inspect(data: full)
    }

    static func inspect(data: Data) throws -> WebMTrackInfo {
        var cursor = data.startIndex
        let end = data.endIndex
        guard let header = readElementHeader(in: data, cursor: &cursor, limit: end),
              header.id == ElementID.ebml else {
            throw WebMError.invalidContainer
        }
        cursor = header.payloadEnd

        var timecodeScale = defaultTimecodeScale
        var rawDuration: Double?
        var videoTrack: ParsedTrack?

        while cursor < end {
            guard let element = readElementHeader(in: data, cursor: &cursor, limit: end) else { break }
            if element.id == ElementID.segment {
                var segCursor = cursor
                let segEnd = element.payloadEnd
                while segCursor < segEnd {
                    guard let child = readElementHeader(in: data, cursor: &segCursor, limit: segEnd) else { break }
                    switch child.id {
                    case ElementID.info:
                        let info = parseInfo(in: data, start: segCursor, end: child.payloadEnd)
                        if let scale = info.timecodeScale, scale > 0 { timecodeScale = scale }
                        if let duration = info.duration { rawDuration = duration }
                    case ElementID.tracks:
                        if let parsed = parseTracks(in: data, start: segCursor, end: child.payloadEnd) {
                            videoTrack = parsed
                        }
                    case ElementID.cluster:
                        if videoTrack != nil {
                            segCursor = segEnd
                            continue
                        }
                    default:
                        break
                    }
                    segCursor = child.payloadEnd
                }
                break
            }
            cursor = element.payloadEnd
        }

        guard let track = videoTrack, track.width > 0, track.height > 0 else {
            throw WebMError.noVideoTrack
        }
        let durationSeconds = rawDuration.map { $0 * Double(timecodeScale) / 1_000_000_000.0 }
        return WebMTrackInfo(
            trackNumber: track.trackNumber,
            codec: track.codec,
            width: track.width,
            height: track.height,
            timecodeScale: timecodeScale,
            defaultDuration: track.defaultDuration,
            durationSeconds: durationSeconds,
            codecPrivate: track.codecPrivate,
            color: track.color,
        )
    }

    /// Demuxes all video frames belonging to `track` from every Matroska cluster in the file.
    static func readFrames(from url: URL, track: WebMTrackInfo) throws -> [WebMFrame] {
        let data = try Data(contentsOf: url, options: .mappedIfSafe)
        return try readFrames(from: data, track: track)
    }

    static func readFrames(from data: Data, track: WebMTrackInfo) throws -> [WebMFrame] {
        var cursor = data.startIndex
        let end = data.endIndex
        guard let header = readElementHeader(in: data, cursor: &cursor, limit: end),
              header.id == ElementID.ebml else {
            throw WebMError.invalidContainer
        }
        cursor = header.payloadEnd

        var frames: [WebMFrame] = []
        while cursor < end {
            guard let element = readElementHeader(in: data, cursor: &cursor, limit: end) else { break }
            if element.id == ElementID.segment {
                var segCursor = cursor
                let segEnd = element.payloadEnd
                while segCursor < segEnd {
                    guard let child = readElementHeader(in: data, cursor: &segCursor, limit: segEnd) else { break }
                    if child.id == ElementID.cluster {
                        parseCluster(
                            in: data,
                            start: segCursor,
                            end: child.payloadEnd,
                            track: track,
                            into: &frames,
                        )
                    }
                    segCursor = child.payloadEnd
                }
                break
            }
            cursor = element.payloadEnd
        }
        guard !frames.isEmpty else { throw WebMError.noFrames }
        return frames
    }

    /// Builds a 12-byte ISO BMFF `vpcC` version 1 configuration payload from the Matroska track
    /// metadata and the first VP9 keyframe header.
    static func buildVP9CodecConfig(track: WebMTrackInfo, firstKeyframe: Data) -> Data {
        let priv = parseVP9CodecPrivate(track.codecPrivate)
        let bitstream = parseVP9KeyframeHeader(firstKeyframe)

        let profile: UInt8 = priv.profile ?? bitstream?.profile ?? (track.color.bitsPerChannel == 10 ? 2 : 0)
        let bitDepth: UInt8 = priv.bitDepth ?? bitstream?.bitDepth ?? track.color.bitsPerChannel ?? (profile >= 2 ? 10 : 8)
        let chroma: UInt8 = priv.chromaSubsampling ?? bitstream?.chromaSubsampling ?? 1
        let fullRange: UInt8 = if let range = track.color.range {
            range == 2 ? 1 : 0
        } else {
            (bitstream?.fullRange ?? false) ? 1 : 0
        }

        let defaultPrimaries: UInt8 = bitstream?.primaries ?? (bitDepth >= 10 && track.isHDR ? 9 : 1)
        let defaultTransfer: UInt8 = bitstream?.transfer ?? 1
        let defaultMatrix: UInt8 = bitstream?.matrix ?? (bitDepth >= 10 && track.isHDR ? 9 : 1)

        let primaries = track.color.primaries ?? defaultPrimaries
        let transfer = track.color.transferCharacteristics ?? defaultTransfer
        let matrix = track.color.matrixCoefficients ?? defaultMatrix
        let level: UInt8 = priv.level ?? defaultVP9Level(width: track.width, height: track.height)

        return Data([
            1, 0, 0, 0,
            profile,
            level,
            (bitDepth << 4) | ((chroma & 0x07) << 1) | (fullRange & 0x01),
            primaries,
            transfer,
            matrix,
            0, 0,
        ])
    }

    private static func defaultVP9Level(width: Int, height: Int) -> UInt8 {
        let pixels = width * height
        if pixels <= 921_600 { return 31 } // 720p -> Level 3.1
        if pixels <= 2_228_224 { return 40 } // 1080p -> Level 4.0
        if pixels <= 8_912_896 { return 51 } // 4K -> Level 5.1
        return 60 // 8K -> Level 6.0
    }

    // MARK: - VP9 CodecPrivate & Keyframe Bitstream Parsing

    private struct VP9CodecPrivateFeatures {
        var profile: UInt8?
        var level: UInt8?
        var bitDepth: UInt8?
        var chromaSubsampling: UInt8?
    }

    private static func parseVP9CodecPrivate(_ data: Data?) -> VP9CodecPrivateFeatures {
        var features = VP9CodecPrivateFeatures()
        guard let data, !data.isEmpty else { return features }
        var index = data.startIndex
        while index + 2 <= data.endIndex {
            let id = data[index]
            let length = Int(data[index + 1])
            index += 2
            guard length > 0, index + length <= data.endIndex else { break }
            let value = data[index]
            switch id {
            case 1: features.profile = value
            case 2: features.level = value
            case 3: features.bitDepth = value
            case 4: features.chromaSubsampling = value
            default: break
            }
            index += length
        }
        return features
    }

    private struct VP9BitstreamInfo {
        let profile: UInt8
        let bitDepth: UInt8
        let chromaSubsampling: UInt8
        let fullRange: Bool
        let primaries: UInt8?
        let transfer: UInt8?
        let matrix: UInt8?
    }

    private struct BitReader {
        let data: Data
        var bitOffset = 0

        mutating func readBits(_ count: Int) -> UInt32? {
            guard count >= 0, count <= 32, bitOffset + count <= data.count * 8 else { return nil }
            var result: UInt32 = 0
            for _ in 0 ..< count {
                let byteIndex = data.startIndex + (bitOffset >> 3)
                let shift = 7 - (bitOffset & 7)
                let bit = (data[byteIndex] >> shift) & 1
                result = (result << 1) | UInt32(bit)
                bitOffset += 1
            }
            return result
        }
    }

    private static func parseVP9KeyframeHeader(_ frame: Data) -> VP9BitstreamInfo? {
        var reader = BitReader(data: frame)
        guard reader.readBits(2) == 2,
              let profileLow = reader.readBits(1),
              let profileHigh = reader.readBits(1) else { return nil }
        let profile = UInt8((profileHigh << 1) | profileLow)
        if profile == 3 {
            guard reader.readBits(1) != nil else { return nil }
        }
        guard let showExisting = reader.readBits(1), showExisting == 0,
              let frameType = reader.readBits(1), frameType == 0,
              reader.readBits(1) != nil, // show_frame
              reader.readBits(1) != nil, // error_resilient_mode
              reader.readBits(8) == 0x49,
              reader.readBits(8) == 0x83,
              reader.readBits(8) == 0x42 else { return nil }

        let bitDepth: UInt8
        if profile >= 2 {
            guard let tenOrTwelve = reader.readBits(1) else { return nil }
            bitDepth = tenOrTwelve == 1 ? 12 : 10
        } else {
            bitDepth = 8
        }
        guard let colorSpace = reader.readBits(3) else { return nil }
        let fullRange: Bool
        let chroma: UInt8
        if colorSpace != 7 {
            guard let rangeBit = reader.readBits(1) else { return nil }
            fullRange = rangeBit == 1
            if profile == 1 || profile == 3 {
                guard let subX = reader.readBits(1),
                      let subY = reader.readBits(1),
                      reader.readBits(1) != nil else { return nil }
                chroma = switch (subX, subY) {
                case (1, 1): 1 // 4:2:0
                case (1, 0): 2 // 4:2:2
                default: 3 // 4:4:4
                }
            } else {
                chroma = 1 // 4:2:0
            }
        } else {
            fullRange = true
            chroma = 3
        }

        let (primaries, transfer, matrix): (UInt8?, UInt8?, UInt8?) = switch colorSpace {
        case 1, 3: (6, 6, 6) // BT.601 / SMPTE-170
        case 2: (1, 1, 1) // BT.709
        case 4: (7, 7, 7) // SMPTE-240
        case 5: (9, 14, 9) // BT.2020
        default: (nil, nil, nil)
        }
        return VP9BitstreamInfo(
            profile: profile,
            bitDepth: bitDepth,
            chromaSubsampling: chroma,
            fullRange: fullRange,
            primaries: primaries,
            transfer: transfer,
            matrix: matrix,
        )
    }

    // MARK: - EBML Primitives

    private struct ElementHeader {
        let id: UInt64
        let payloadEnd: Data.Index
    }

    private struct ParsedTrack {
        var trackNumber: UInt64 = 0
        var trackType: UInt64 = 0
        var defaultDuration: UInt64?
        var codec: WebMCodec = .other("")
        var codecPrivate: Data?
        var width = 0
        var height = 0
        var color = WebMColorInfo()
    }

    private static func readElementHeader(in data: Data, cursor: inout Data.Index, limit: Data.Index) -> ElementHeader? {
        guard let id = readVINT(in: data, cursor: &cursor, limit: limit, maskMarker: false, maxBytes: 4),
              let (size, isUnknown) = readSizeVINT(in: data, cursor: &cursor, limit: limit) else {
            return nil
        }
        if isUnknown {
            return ElementHeader(id: id, payloadEnd: limit)
        }
        guard size <= UInt64(limit - cursor) else {
            return ElementHeader(id: id, payloadEnd: limit)
        }
        return ElementHeader(id: id, payloadEnd: cursor + Int(size))
    }

    private static func readVINT(
        in data: Data,
        cursor: inout Data.Index,
        limit: Data.Index,
        maskMarker: Bool,
        maxBytes: Int,
    ) -> UInt64? {
        guard cursor < limit else { return nil }
        let first = data[cursor]
        guard first != 0 else { return nil }
        let length = first.leadingZeroBitCount + 1
        guard length <= maxBytes, cursor + length <= limit else { return nil }
        var value = UInt64(maskMarker ? (first & (0xFF >> length)) : first)
        for offset in 1 ..< length {
            value = (value << 8) | UInt64(data[cursor + offset])
        }
        cursor += length
        return value
    }

    private static func readSizeVINT(in data: Data, cursor: inout Data.Index, limit: Data.Index) -> (UInt64, Bool)? {
        guard cursor < limit else { return nil }
        let first = data[cursor]
        guard first != 0 else { return nil }
        let length = first.leadingZeroBitCount + 1
        guard length <= 8, cursor + length <= limit else { return nil }
        let mask: UInt8 = length == 8 ? 0 : (0xFF >> length)
        var value = UInt64(first & mask)
        for offset in 1 ..< length {
            value = (value << 8) | UInt64(data[cursor + offset])
        }
        cursor += length
        let allOnes: UInt64 = (UInt64(1) << (7 * length)) - 1
        return (value, value == allOnes)
    }

    private static func readUInt(in data: Data, start: Data.Index, end: Data.Index) -> UInt64? {
        let count = end - start
        guard count >= 0, count <= 8, end <= data.endIndex else { return nil }
        var value: UInt64 = 0
        for index in start ..< end {
            value = (value << 8) | UInt64(data[index])
        }
        return value
    }

    private static func readFloat(in data: Data, start: Data.Index, end: Data.Index) -> Double? {
        let count = end - start
        if count == 4, let bits = readUInt(in: data, start: start, end: end) {
            return Double(Float(bitPattern: UInt32(truncatingIfNeeded: bits)))
        }
        if count == 8, let bits = readUInt(in: data, start: start, end: end) {
            return Double(bitPattern: bits)
        }
        return nil
    }

    private static func parseInfo(in data: Data, start: Data.Index, end: Data.Index) -> (timecodeScale: UInt64?, duration: Double?) {
        var cursor = start
        var scale: UInt64?
        var duration: Double?
        while cursor < end {
            guard let element = readElementHeader(in: data, cursor: &cursor, limit: end) else { break }
            switch element.id {
            case ElementID.timecodeScale:
                scale = readUInt(in: data, start: cursor, end: element.payloadEnd)
            case ElementID.duration:
                duration = readFloat(in: data, start: cursor, end: element.payloadEnd)
            default:
                break
            }
            cursor = element.payloadEnd
        }
        return (scale, duration)
    }

    private static func parseTracks(in data: Data, start: Data.Index, end: Data.Index) -> ParsedTrack? {
        var cursor = start
        while cursor < end {
            guard let element = readElementHeader(in: data, cursor: &cursor, limit: end) else { break }
            if element.id == ElementID.trackEntry {
                let parsed = parseTrackEntry(in: data, start: cursor, end: element.payloadEnd)
                if parsed.trackType == 1, parsed.trackNumber > 0 {
                    return parsed
                }
            }
            cursor = element.payloadEnd
        }
        return nil
    }

    private static func parseTrackEntry(in data: Data, start: Data.Index, end: Data.Index) -> ParsedTrack {
        var cursor = start
        var track = ParsedTrack()
        while cursor < end {
            guard let element = readElementHeader(in: data, cursor: &cursor, limit: end) else { break }
            switch element.id {
            case ElementID.trackNumber:
                track.trackNumber = readUInt(in: data, start: cursor, end: element.payloadEnd) ?? 0
            case ElementID.trackType:
                track.trackType = readUInt(in: data, start: cursor, end: element.payloadEnd) ?? 0
            case ElementID.defaultDuration:
                track.defaultDuration = readUInt(in: data, start: cursor, end: element.payloadEnd)
            case ElementID.codecID:
                if let codecString = String(bytes: data[cursor ..< element.payloadEnd], encoding: .utf8) {
                    track.codec = WebMCodec(matroskaCodecID: codecString.trimmingCharacters(in: .controlCharacters))
                }
            case ElementID.codecPrivate:
                track.codecPrivate = Data(data[cursor ..< element.payloadEnd])
            case ElementID.video:
                parseVideoElement(in: data, start: cursor, end: element.payloadEnd, into: &track)
            default:
                break
            }
            cursor = element.payloadEnd
        }
        return track
    }

    private static func parseVideoElement(in data: Data, start: Data.Index, end: Data.Index, into track: inout ParsedTrack) {
        var cursor = start
        while cursor < end {
            guard let element = readElementHeader(in: data, cursor: &cursor, limit: end) else { break }
            switch element.id {
            case ElementID.pixelWidth:
                track.width = Int(readUInt(in: data, start: cursor, end: element.payloadEnd) ?? 0)
            case ElementID.pixelHeight:
                track.height = Int(readUInt(in: data, start: cursor, end: element.payloadEnd) ?? 0)
            case ElementID.colour:
                parseColourElement(in: data, start: cursor, end: element.payloadEnd, into: &track.color)
            default:
                break
            }
            cursor = element.payloadEnd
        }
    }

    private static func parseColourElement(in data: Data, start: Data.Index, end: Data.Index, into color: inout WebMColorInfo) {
        var cursor = start
        while cursor < end {
            guard let element = readElementHeader(in: data, cursor: &cursor, limit: end) else { break }
            let value = readUInt(in: data, start: cursor, end: element.payloadEnd).map { UInt8(truncatingIfNeeded: $0) }
            switch element.id {
            case ElementID.matrixCoefficients: color.matrixCoefficients = value
            case ElementID.bitsPerChannel: color.bitsPerChannel = value
            case ElementID.range: color.range = value
            case ElementID.transferCharacteristics: color.transferCharacteristics = value
            case ElementID.primaries: color.primaries = value
            default: break
            }
            cursor = element.payloadEnd
        }
    }

    private static func parseCluster(
        in data: Data,
        start: Data.Index,
        end: Data.Index,
        track: WebMTrackInfo,
        into frames: inout [WebMFrame],
    ) {
        var cursor = start
        var clusterTimecode: UInt64 = 0
        while cursor < end {
            guard let element = readElementHeader(in: data, cursor: &cursor, limit: end) else { break }
            switch element.id {
            case ElementID.clusterTimecode:
                clusterTimecode = readUInt(in: data, start: cursor, end: element.payloadEnd) ?? 0
            case ElementID.simpleBlock:
                parseBlock(
                    in: data,
                    start: cursor,
                    end: element.payloadEnd,
                    clusterTimecode: clusterTimecode,
                    track: track,
                    isSimpleBlock: true,
                    into: &frames,
                )
            case ElementID.blockGroup:
                var groupCursor = cursor
                while groupCursor < element.payloadEnd {
                    guard let child = readElementHeader(in: data, cursor: &groupCursor, limit: element.payloadEnd) else { break }
                    if child.id == ElementID.block {
                        parseBlock(
                            in: data,
                            start: groupCursor,
                            end: child.payloadEnd,
                            clusterTimecode: clusterTimecode,
                            track: track,
                            isSimpleBlock: false,
                            into: &frames,
                        )
                    }
                    groupCursor = child.payloadEnd
                }
            default:
                break
            }
            cursor = element.payloadEnd
        }
    }

    private static func parseBlock(
        in data: Data,
        start: Data.Index,
        end: Data.Index,
        clusterTimecode: UInt64,
        track: WebMTrackInfo,
        isSimpleBlock: Bool,
        into frames: inout [WebMFrame],
    ) {
        var cursor = start
        guard let trackNum = readVINT(in: data, cursor: &cursor, limit: end, maskMarker: true, maxBytes: 8),
              trackNum == track.trackNumber,
              cursor + 3 <= end else { return }

        let relHigh = Int16(data[cursor])
        let relLow = Int16(data[cursor + 1])
        let relativeTimecode = Int16(bitPattern: UInt16(bitPattern: (relHigh << 8) | relLow))
        let flags = data[cursor + 2]
        cursor += 3

        let isKeyframe = isSimpleBlock && (flags & 0x80) != 0
        let isInvisible = (flags & 0x08) != 0
        let lacing = (flags & 0x06) >> 1

        let scale = Int64(track.timecodeScale)
        let basePTS = max(0, (Int64(clusterTimecode) + Int64(relativeTimecode)) * scale)

        if lacing == 0 {
            guard cursor < end else { return }
            frames.append(WebMFrame(
                ptsNanoseconds: basePTS,
                isKeyframe: isKeyframe,
                isInvisible: isInvisible,
                data: Data(data[cursor ..< end]),
            ))
            return
        }

        guard cursor < end else { return }
        let frameCount = Int(data[cursor]) + 1
        cursor += 1
        var sizes: [Int] = []
        switch lacing {
        case 1: // Xiph lacing
            for _ in 0 ..< (frameCount - 1) {
                var size = 0
                while cursor < end {
                    let byte = Int(data[cursor])
                    cursor += 1
                    size += byte
                    if byte < 255 { break }
                }
                sizes.append(size)
            }
            sizes.append(max(0, (end - cursor) - sizes.reduce(0, +)))
        case 2: // Fixed-size lacing
            let remaining = end - cursor
            guard remaining > 0, remaining % frameCount == 0 else { return }
            sizes = Array(repeating: remaining / frameCount, count: frameCount)
        case 3: // EBML lacing
            guard let firstSize = readVINT(in: data, cursor: &cursor, limit: end, maskMarker: true, maxBytes: 8) else { return }
            var current = Int(firstSize)
            sizes.append(current)
            for _ in 1 ..< (frameCount - 1) {
                let startPos = cursor
                guard let raw = readVINT(in: data, cursor: &cursor, limit: end, maskMarker: true, maxBytes: 8) else { return }
                let len = cursor - startPos
                let bias = (Int64(1) << (7 * len - 1)) - 1
                current += Int(Int64(raw) - bias)
                guard current >= 0 else { return }
                sizes.append(current)
            }
            sizes.append(max(0, (end - cursor) - sizes.reduce(0, +)))
        default:
            return
        }

        let stepNS = Int64(track.defaultDuration ?? 33_333_333)
        for (index, size) in sizes.enumerated() {
            guard size > 0, cursor + size <= end else { break }
            frames.append(WebMFrame(
                ptsNanoseconds: basePTS + Int64(index) * stepNS,
                isKeyframe: index == 0 && isKeyframe,
                isInvisible: isInvisible,
                data: Data(data[cursor ..< (cursor + size)]),
            ))
            cursor += size
        }
    }
}
