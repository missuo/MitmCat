import Foundation

struct CaptureSession: Codable, Identifiable, Hashable {
    let id: UUID
    let startedAt: Date
    var endedAt: Date?
    var captures: [Capture]

    var requestCount: Int {
        captures.count
    }

    var errorCount: Int {
        captures.reduce(0) { $0 + ($1.hasError ? 1 : 0) }
    }

    var totalBytes: Int64 {
        captures.reduce(0) { $0 + $1.reqSize + $1.respSize }
    }

    var formattedStartDateTime: String {
        Self.fullDateTimeFormatter.string(from: startedAt)
    }

    var formattedCompactDateTime: String {
        Self.compactDateTimeFormatter.string(from: startedAt)
    }

    var formattedDuration: String? {
        guard let endedAt else { return nil }
        let seconds = max(0, Int(endedAt.timeIntervalSince(startedAt)))
        if seconds < 60 {
            return "\(seconds) 秒"
        }
        let minutes = seconds / 60
        let remainSec = seconds % 60
        if minutes < 60 {
            return remainSec > 0 ? "\(minutes) 分 \(remainSec) 秒" : "\(minutes) 分"
        }
        let hours = minutes / 60
        let remainMin = minutes % 60
        return remainMin > 0 ? "\(hours) 小时 \(remainMin) 分" : "\(hours) 小时"
    }

    private static let fullDateTimeFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyy-MM-dd HH:mm:ss"
        return formatter
    }()

    private static let compactDateTimeFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateFormat = "MM-dd HH:mm:ss"
        return formatter
    }()
}

struct FavoriteCapture: Codable, Identifiable, Hashable {
    let id: String
    let savedAt: Date
    let capture: Capture

    init(capture: Capture, savedAt: Date = Date()) {
        self.id = capture.fingerprint
        self.savedAt = savedAt
        self.capture = capture
    }

    var formattedSavedAt: String {
        Self.savedAtFormatter.string(from: savedAt)
    }

    private static let savedAtFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyy-MM-dd HH:mm:ss"
        return formatter
    }()
}

enum HistoryPersistence {
    private static let maxSessions = 100

    private static var storageDirectory: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        let dir = base.appendingPathComponent("MitmCat", isDirectory: true)
        if !FileManager.default.fileExists(atPath: dir.path) {
            try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        }
        return dir
    }

    private static var sessionsURL: URL {
        storageDirectory.appendingPathComponent("sessions.json")
    }

    private static var favoritesURL: URL {
        storageDirectory.appendingPathComponent("favorites.json")
    }

    private static let encoder: JSONEncoder = {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        return encoder
    }()

    private static let decoder: JSONDecoder = {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return decoder
    }()

    static func loadSessions() -> [CaptureSession] {
        guard let data = try? Data(contentsOf: sessionsURL),
              let sessions = try? decoder.decode([CaptureSession].self, from: data)
        else {
            return []
        }
        return sessions
    }

    static func saveSessions(_ sessions: [CaptureSession]) {
        let trimmed = Array(sessions.prefix(maxSessions))
        guard let data = try? encoder.encode(trimmed) else { return }
        try? data.write(to: sessionsURL, options: [.atomic])
    }

    static func loadFavorites() -> [FavoriteCapture] {
        guard let data = try? Data(contentsOf: favoritesURL),
              let favorites = try? decoder.decode([FavoriteCapture].self, from: data)
        else {
            return []
        }
        return favorites
    }

    static func saveFavorites(_ favorites: [FavoriteCapture]) {
        guard let data = try? encoder.encode(favorites) else { return }
        try? data.write(to: favoritesURL, options: [.atomic])
    }
}
