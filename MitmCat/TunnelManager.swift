import Combine
import Foundation
import NetworkExtension
import Security

@MainActor
final class TunnelManager: ObservableObject {
    static let proxyPort: Int = 11451
    static let controlTokenKey = "controlToken"

    static let providerBundleIdentifier: String = {
        if let plugInsURL = Bundle.main.builtInPlugInsURL,
           let items = try? FileManager.default.contentsOfDirectory(
               at: plugInsURL,
               includingPropertiesForKeys: nil
           )
        {
            for item in items where item.pathExtension == "appex" {
                if let bundle = Bundle(url: item), let id = bundle.bundleIdentifier, !id.isEmpty {
                    return id
                }
            }
        }
        let mainID = Bundle.main.bundleIdentifier ?? "sb.moe.mitmcat"
        return "\(mainID).tunnel"
    }()

    @Published private(set) var status: NEVPNStatus = .invalid
    @Published private(set) var lastError: String?
    @Published private(set) var diagnosticLogs: [String] = []

    private var manager: NETunnelProviderManager?
    private var statusObserver: NSObjectProtocol?
    private var controlToken: String?
    private var preferLoopbackControl = false
    private var loggedTransport: String?

    private static let logTimeFormatter: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "HH:mm:ss.SSS"
        return f
    }()

    private func appendDiagnostic(_ message: String) {
        let stamp = Self.logTimeFormatter.string(from: Date())
        diagnosticLogs.append("[\(stamp)] \(message)")
        if diagnosticLogs.count > 120 {
            diagnosticLogs.removeFirst(diagnosticLogs.count - 120)
        }
    }

    private func describeError(_ error: Error) -> String {
        let ns = error as NSError
        return "\(error.localizedDescription) (\(ns.domain) code=\(ns.code))"
    }

    var activeTransportDescription: String {
        if preferLoopbackControl {
            return "环回 (127.0.0.1:\(Self.proxyPort))"
        }
        return "扩展 IPC"
    }

    func clearDiagnostics() {
        diagnosticLogs.removeAll()
        loggedTransport = nil
    }

    private lazy var loopbackSession: URLSession = {
        let config = URLSessionConfiguration.ephemeral
        config.connectionProxyDictionary = [:]
        config.requestCachePolicy = .reloadIgnoringLocalAndRemoteCacheData
        config.urlCache = nil
        config.timeoutIntervalForRequest = 3
        config.timeoutIntervalForResource = 5
        return URLSession(configuration: config)
    }()

    init() {
        statusObserver = NotificationCenter.default.addObserver(
            forName: .NEVPNStatusDidChange,
            object: nil,
            queue: .main
        ) { [weak self] notification in
            guard let self else { return }
            let connection = notification.object as? NEVPNConnection
            Task { @MainActor in
                if let connection {
                    let previous = self.status
                    self.status = connection.status
                    if previous != connection.status {
                        self.appendDiagnostic("VPN 状态: \(self.statusText) (\(connection.status.rawValue))")
                    }
                    if connection.status == .disconnected || connection.status == .invalid {
                        self.preferLoopbackControl = false
                        self.loggedTransport = nil
                    }
                } else {
                    await self.reload()
                }
            }
        }
        Task { await reload() }
    }

    deinit {
        if let statusObserver {
            NotificationCenter.default.removeObserver(statusObserver)
        }
    }

    var isConnectedOrConnecting: Bool {
        switch status {
        case .connected, .connecting, .reasserting:
            return true
        default:
            return false
        }
    }

    var isTransitioning: Bool {
        switch status {
        case .connecting, .disconnecting, .reasserting:
            return true
        default:
            return false
        }
    }

    var statusText: String {
        switch status {
        case .connected: return "捕获中"
        case .connecting: return "连接中…"
        case .disconnecting: return "断开中…"
        case .reasserting: return "重连中…"
        case .disconnected: return "已断开"
        case .invalid: return "准备就绪"
        @unknown default: return "未知"
        }
    }

    func clearError() {
        lastError = nil
    }

    func reload() async {
        do {
            let managers = try await NETunnelProviderManager.loadAllFromPreferences()
            if let manager = managers.first(where: {
                ($0.protocolConfiguration as? NETunnelProviderProtocol)?.providerBundleIdentifier
                    == Self.providerBundleIdentifier
            }) {
                self.manager = manager
                self.status = manager.connection.status
                if let proto = manager.protocolConfiguration as? NETunnelProviderProtocol,
                   let savedToken = proto.providerConfiguration?[Self.controlTokenKey] as? String,
                   !savedToken.isEmpty
                {
                    self.controlToken = savedToken
                }
                appendDiagnostic("已加载 VPN 配置 (\(Self.providerBundleIdentifier)), 状态=\(statusText)")
            } else {
                appendDiagnostic("没有已保存的 VPN 配置 (\(Self.providerBundleIdentifier))")
            }
            self.lastError = nil
        } catch {
            self.lastError = error.localizedDescription
            appendDiagnostic("loadAllFromPreferences 失败: \(describeError(error))")
        }
    }

    func connect() async {
        do {
            appendDiagnostic("正在启动隧道 (\(Self.providerBundleIdentifier))…")
            let manager = try await loadOrCreateManager()
            let token = Self.generateControlToken()
            let proto = NETunnelProviderProtocol()
            proto.providerBundleIdentifier = Self.providerBundleIdentifier
            proto.serverAddress = "mitmcat"
            proto.username = "mitmcat"
            proto.providerConfiguration = [Self.controlTokenKey: token]
            manager.protocolConfiguration = proto
            manager.localizedDescription = "MitmCat"
            manager.isEnabled = true
            manager.isOnDemandEnabled = false
            try await manager.saveToPreferences()
            try await manager.loadFromPreferences()
            self.manager = manager
            self.controlToken = token
            self.preferLoopbackControl = false
            self.loggedTransport = nil
            self.status = manager.connection.status
            try manager.connection.startVPNTunnel(options: [
                "mitmcat_token": token as NSString,
            ])
            appendDiagnostic("已请求 startVPNTunnel")
            lastError = nil
        } catch {
            lastError = error.localizedDescription
            appendDiagnostic("连接失败: \(describeError(error))")
        }
    }

    func disconnect() {
        preferLoopbackControl = false
        loggedTransport = nil
        appendDiagnostic("正在停止隧道…")
        manager?.connection.stopVPNTunnel()
    }

    func sendMessage(_ message: String) async -> Data? {
        if preferLoopbackControl, let data = await sendLoopbackControl(message) {
            return data
        }

        if let ipcData = await sendProviderIPC(message) {
            if loggedTransport != "ipc" {
                loggedTransport = "ipc"
                appendDiagnostic("扩展通道: 扩展 IPC")
            }
            return ipcData
        }

        if let data = await sendLoopbackControl(message) {
            preferLoopbackControl = true
            if loggedTransport != "loopback" {
                loggedTransport = "loopback"
                appendDiagnostic("扩展 IPC 返回空，已切换为环回 127.0.0.1:\(Self.proxyPort)")
            }
            return data
        }
        return nil
    }

    private func sendProviderIPC(_ message: String) async -> Data? {
        guard let session = manager?.connection as? NETunnelProviderSession else {
            return nil
        }
        return await withCheckedContinuation { continuation in
            let lock = NSLock()
            var resumed = false
            let finish: @Sendable (Data?) -> Void = { data in
                lock.lock()
                let shouldResume = !resumed
                resumed = true
                lock.unlock()
                if shouldResume {
                    continuation.resume(returning: data)
                }
            }

            DispatchQueue.global(qos: .userInitiated).asyncAfter(deadline: .now() + 1.5) {
                finish(nil)
            }

            do {
                try session.sendProviderMessage(Data(message.utf8)) { response in
                    finish(response)
                }
            } catch {
                finish(nil)
            }
        }
    }

    private func sendLoopbackControl(_ message: String) async -> Data? {
        guard let token = controlToken, !token.isEmpty else { return nil }
        let method: String
        let pathAndQuery: String
        if message.hasPrefix("__captures_since__:") {
            let afterID = String(message.dropFirst("__captures_since__:".count))
            method = "GET"
            pathAndQuery = "/__mitmcat__/captures?after=\(afterID)"
        } else {
            switch message {
            case "__captures__":
                method = "GET"
                pathAndQuery = "/__mitmcat__/captures?after=0"
            case "__clear_captures__":
                method = "POST"
                pathAndQuery = "/__mitmcat__/captures/clear"
            case "__log__":
                method = "GET"
                pathAndQuery = "/__mitmcat__/log"
            case "__clear_log__":
                method = "POST"
                pathAndQuery = "/__mitmcat__/log/clear"
            default:
                return nil
            }
        }

        guard let url = URL(string: "http://127.0.0.1:\(Self.proxyPort)\(pathAndQuery)") else {
            return nil
        }
        var request = URLRequest(url: url)
        request.httpMethod = method
        request.setValue(token, forHTTPHeaderField: "X-MitmCat-Token")

        do {
            let (data, response) = try await loopbackSession.data(for: request)
            guard let http = response as? HTTPURLResponse, http.statusCode == 200 else {
                return nil
            }
            return data
        } catch {
            return nil
        }
    }

    private static func generateControlToken() -> String {
        var bytes = [UInt8](repeating: 0, count: 32)
        let status = SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes)
        if status == errSecSuccess {
            return bytes.map { String(format: "%02x", $0) }.joined()
        }
        return UUID().uuidString.replacingOccurrences(of: "-", with: "")
            + UUID().uuidString.replacingOccurrences(of: "-", with: "")
    }

    private func loadOrCreateManager() async throws -> NETunnelProviderManager {
        let managers = try await NETunnelProviderManager.loadAllFromPreferences()
        if let manager = managers.first(where: {
            ($0.protocolConfiguration as? NETunnelProviderProtocol)?.providerBundleIdentifier
                == Self.providerBundleIdentifier
        }) {
            return manager
        }
        return NETunnelProviderManager()
    }
}
