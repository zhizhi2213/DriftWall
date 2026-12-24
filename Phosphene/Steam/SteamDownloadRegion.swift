import Foundation

/// Hint for Steam's download cell on mainland China Macs so nearby mainland CDNs are selected.
nonisolated struct SteamDownloadRegion: Equatable, Sendable {
    let cell: Int?

    static let mainlandChinaCell = 47
    static let mainlandChinaTimeZones: Set<String> = [
        "Asia/Shanghai", "Asia/Urumqi", "Asia/Chongqing", "Asia/Chungking", "Asia/Harbin",
        "Asia/Kashgar", "PRC",
    ]
    static let steamsChoice = SteamDownloadRegion(cell: nil)

    static func forTimeZone(_ zone: TimeZone) -> SteamDownloadRegion {
        mainlandChinaTimeZones.contains(zone.identifier) ? SteamDownloadRegion(cell: mainlandChinaCell) : .steamsChoice
    }

    static var current: SteamDownloadRegion { forTimeZone(.current) }
}
