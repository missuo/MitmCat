import Combine
import Foundation
import NetworkExtension
import UIKit

enum CaptureFilter: String, CaseIterable, Identifiable {
    case all = "全部"
    case errors = "错误"
    case json = "JSON"
    case https = "HTTPS"
    case get = "GET"
    case post = "POST"

    var id: String { rawValue }

    func matches(_ capture: Capture) -> Bool {
        switch self {
        case .all:
            return true
        case .errors:
            return capture.hasError
        case .json:
            return capture.isJSONResponse || capture.isJSONRequest
        case .https:
            return capture.isHTTPS
        case .get:
            return capture.method.uppercased() == "GET"
        case .post:
            return capture.method.uppercased() == "POST"
        }
    }
}

@MainActor
final class CaptureStore: ObservableObject {
    let tunnel = TunnelManager()

    @Published private(set) var captures: [Capture] = []
    @Published private(set) var sessions: [CaptureSession] = []
    @Published private(set) var favorites: [FavoriteCapture] = []
    @Published private(set) var activeSessionID: UUID?

    @Published var searchText: String = ""
    @Published var selectedFilter: CaptureFilter = .all
    @Published private(set) var isStartingVPN: Bool = false
    @Published private(set) var proxyLog: String = ""
    @Published private(set) var isLoadingLog: Bool = false

    private var refreshTimer: Timer?
    private var cancellables: Set<AnyCancellable> = []
    private var shouldStartFreshSession: Bool = false
    private var isRefreshingCaptures: Bool = false
    private var favoriteIDs: Set<String> = []

    init() {
        sessions = HistoryPersistence.loadSessions()
        favorites = HistoryPersistence.loadFavorites()
        favoriteIDs = Set(favorites.map(\.id))

        tunnel.objectWillChange
            .sink { [weak self] _ in
                self?.objectWillChange.send()
            }
            .store(in: &cancellables)

        tunnel.$status
            .removeDuplicates()
            .sink { [weak self] status in
                guard let self else { return }
                Task { @MainActor in
                    await self.handleStatusChange(status)
                }
            }
            .store(in: &cancellables)

        startTimer()
    }

    deinit {
        refreshTimer?.invalidate()
    }

    var isEffectivelyConnected: Bool {
        tunnel.status == .connected
    }

    var filteredCaptures: [Capture] {
        captures.filter { capture in
            selectedFilter.matches(capture) && capture.matches(query: searchText)
        }
    }

    var errorCount: Int {
        captures.reduce(0) { $0 + ($1.hasError ? 1 : 0) }
    }

    var totalBytes: Int64 {
        captures.reduce(0) { $0 + $1.reqSize + $1.respSize }
    }

    var isFiltered: Bool {
        selectedFilter != .all || !searchText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    func count(for filter: CaptureFilter) -> Int {
        if filter == .all { return captures.count }
        return captures.reduce(0) { $0 + (filter.matches($1) ? 1 : 0) }
    }

    func resetFilters() {
        selectedFilter = .all
        searchText = ""
    }

    // MARK: - VPN Control

    func setVPNEnabled(_ enabled: Bool) {
        let currentlyActive = isEffectivelyConnected || tunnel.isConnectedOrConnecting
        guard enabled != currentlyActive else { return }
        Haptics.impact(.medium)
        if !enabled {
            shouldStartFreshSession = false
            tunnel.disconnect()
            return
        }
        shouldStartFreshSession = true
        isStartingVPN = true
        Task { @MainActor in
            await tunnel.connect()
            isStartingVPN = false
        }
    }

    private func handleStatusChange(_ status: NEVPNStatus) async {
        switch status {
        case .connected:
            if shouldStartFreshSession {
                shouldStartFreshSession = false
                _ = await tunnel.sendMessage("__clear_captures__")
                captures = []
                beginSession(startedAt: Date(), initialCaptures: [])
            }
            await refreshCaptures()
        case .disconnected, .invalid:
            finalizeActiveSession()
        default:
            break
        }
    }

    // MARK: - Captures & Sessions

    func refreshCaptures() async {
        guard tunnel.status == .connected, !isRefreshingCaptures else { return }
        isRefreshingCaptures = true
        defer { isRefreshingCaptures = false }

        let lastID = captures.first?.id ?? 0
        guard let data = await tunnel.sendMessage("__captures_since__:\(lastID)") else { return }
        guard let decoded = try? JSONDecoder().decode([Capture].self, from: data), !decoded.isEmpty else {
            return
        }
        let existingIDs = Set(captures.map(\.id))
        let fresh = decoded.filter { !existingIDs.contains($0.id) }
        guard !fresh.isEmpty else { return }

        var merged = fresh + captures
        if merged.count > 500 {
            merged.removeSubrange(500...)
        }
        captures = merged
        syncCapturesToActiveSession(merged)
    }

    private func beginSession(startedAt: Date, initialCaptures: [Capture]) {
        finalizeActiveSession()
        let session = CaptureSession(
            id: UUID(),
            startedAt: startedAt,
            endedAt: nil,
            captures: initialCaptures
        )
        activeSessionID = session.id
        sessions.insert(session, at: 0)
        HistoryPersistence.saveSessions(sessions)
    }

    private func syncCapturesToActiveSession(_ decoded: [Capture]) {
        if let activeID = activeSessionID,
           let idx = sessions.firstIndex(where: { $0.id == activeID }) {
            sessions[idx].captures = decoded
            HistoryPersistence.saveSessions(sessions)
        } else if !decoded.isEmpty {
            let inferredStart = decoded.last?.parsedDate ?? Date()
            beginSession(startedAt: inferredStart, initialCaptures: decoded)
        }
    }

    private func finalizeActiveSession() {
        guard let activeID = activeSessionID else { return }
        activeSessionID = nil
        if let idx = sessions.firstIndex(where: { $0.id == activeID }) {
            if sessions[idx].captures.isEmpty {
                sessions.remove(at: idx)
            } else {
                sessions[idx].endedAt = Date()
            }
            HistoryPersistence.saveSessions(sessions)
        }
    }

    func deleteSession(_ session: CaptureSession) async {
        Haptics.impact(.light)
        let isDeletingActive = (session.id == activeSessionID)
        sessions.removeAll { $0.id == session.id }
        if isDeletingActive {
            activeSessionID = nil
            captures = []
            if tunnel.status == .connected {
                _ = await tunnel.sendMessage("__clear_captures__")
            }
        }
        HistoryPersistence.saveSessions(sessions)
    }

    func deleteSessions(at offsets: IndexSet) {
        let targets = offsets.compactMap { index -> CaptureSession? in
            guard sessions.indices.contains(index) else { return nil }
            return sessions[index]
        }
        Task {
            for target in targets {
                await deleteSession(target)
            }
        }
    }

    func clearAllSessions() async {
        Haptics.impact(.light)
        sessions = []
        activeSessionID = nil
        captures = []
        if tunnel.status == .connected {
            _ = await tunnel.sendMessage("__clear_captures__")
        }
        HistoryPersistence.saveSessions(sessions)
    }

    // MARK: - Favorites

    func isFavorite(_ capture: Capture) -> Bool {
        favoriteIDs.contains(capture.fingerprint)
    }

    @discardableResult
    func toggleFavorite(_ capture: Capture) -> Bool {
        let key = capture.fingerprint
        Haptics.selection()
        if favoriteIDs.contains(key) {
            favoriteIDs.remove(key)
            favorites.removeAll { $0.id == key }
            HistoryPersistence.saveFavorites(favorites)
            return false
        } else {
            favoriteIDs.insert(key)
            let entry = FavoriteCapture(capture: capture, savedAt: Date())
            favorites.insert(entry, at: 0)
            HistoryPersistence.saveFavorites(favorites)
            return true
        }
    }

    func removeFavorite(_ favorite: FavoriteCapture) {
        Haptics.impact(.light)
        favoriteIDs.remove(favorite.id)
        favorites.removeAll { $0.id == favorite.id }
        HistoryPersistence.saveFavorites(favorites)
    }

    func removeFavorites(at offsets: IndexSet) {
        Haptics.impact(.light)
        let removedIDs = offsets.compactMap { index -> String? in
            guard favorites.indices.contains(index) else { return nil }
            return favorites[index].id
        }
        for id in removedIDs {
            favoriteIDs.remove(id)
        }
        favorites.remove(atOffsets: offsets)
        HistoryPersistence.saveFavorites(favorites)
    }

    func clearAllFavorites() {
        Haptics.impact(.light)
        favoriteIDs.removeAll()
        favorites = []
        HistoryPersistence.saveFavorites(favorites)
    }

    // MARK: - Proxy Logs

    var combinedLogText: String {
        var sections: [String] = []
        let appBundleID = Bundle.main.bundleIdentifier ?? "未知"
        let header = [
            "应用: \(appBundleID)",
            "扩展: \(TunnelManager.providerBundleIdentifier)",
            "状态: \(tunnel.statusText)",
            "通道: \(tunnel.activeTransportDescription)",
        ].joined(separator: "\n")
        sections.append("=== 诊断信息 ===\n\(header)")

        if !tunnel.diagnosticLogs.isEmpty {
            sections.append("=== 隧道事件 ===\n\(tunnel.diagnosticLogs.joined(separator: "\n"))")
        }

        let trimmedProxy = proxyLog.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmedProxy.isEmpty {
            sections.append("=== 代理日志 ===\n\(trimmedProxy)")
        } else if tunnel.status == .connected {
            sections.append("=== 代理日志 ===\n(暂无代理日志)")
        }
        return sections.joined(separator: "\n\n")
    }

    func fetchProxyLog() async {
        guard tunnel.status == .connected else { return }
        isLoadingLog = true
        defer { isLoadingLog = false }
        if let data = await tunnel.sendMessage("__log__") {
            proxyLog = String(decoding: data, as: UTF8.self)
        }
    }

    func clearProxyLog() async {
        Haptics.impact(.light)
        tunnel.clearDiagnostics()
        if tunnel.status == .connected {
            _ = await tunnel.sendMessage("__clear_log__")
        }
        proxyLog = ""
    }

    private func startTimer() {
        refreshTimer?.invalidate()
        refreshTimer = Timer.scheduledTimer(withTimeInterval: 1.0, repeats: true) { [weak self] _ in
            Task { @MainActor in
                await self?.refreshCaptures()
            }
        }
    }
}

enum Haptics {
    static func impact(_ style: UIImpactFeedbackGenerator.FeedbackStyle = .light) {
        let generator = UIImpactFeedbackGenerator(style: style)
        generator.impactOccurred()
    }

    static func selection() {
        let generator = UISelectionFeedbackGenerator()
        generator.selectionChanged()
    }

    static func success() {
        let generator = UINotificationFeedbackGenerator()
        generator.notificationOccurred(.success)
    }
}
