import os

enum Log {
    static let general = Logger(subsystem: "app.driftwall", category: "General")
    static let video = Logger(subsystem: "app.driftwall", category: "Video")
    static let storage = Logger(subsystem: "app.driftwall", category: "Storage")
    static let login = Logger(subsystem: "app.driftwall", category: "LaunchAtLogin")
    static let update = Logger(subsystem: "app.driftwall", category: "Update")
}
