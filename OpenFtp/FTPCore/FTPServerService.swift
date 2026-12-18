// FTPServerService.swift文件

import SwiftUI
import Network
import NetworkExtension
import Combine
import SystemConfiguration.CaptiveNetwork
import Foundation
import UIKit

extension NWListener.State {
    var isFailed: Bool {
        if case .failed = self { return true }
        return false
    }
}

// MARK: - ConnectionHandler 扩展（在文件任意位置添加）
extension ConnectionHandler {
    var passiveListener: NWListener? {
        get { objc_getAssociatedObject(self, &AssociatedKeys.passiveListener) as? NWListener }
        set { objc_setAssociatedObject(self, &AssociatedKeys.passiveListener, newValue, .OBJC_ASSOCIATION_RETAIN_NONATOMIC) }
    }
    
    func cleanupDataConnection() {
        dataConnection?.cancel()
        dataConnection = nil
        
        if let listener = passiveListener {
            if let port = listener.port?.rawValue, port != 0 {
                listener.cancel()
                releasePassivePort(port) // 直接调用自己的私有方法
            }
            passiveListener = nil
        }
    }
}

// MARK: - 被动模式固定端口池
private let passivePorts = 62000...62020  // 固定 20 个端口
private var usedPassivePorts: Set<UInt16> = []
private let passivePortLock = NSLock()

enum FTPError: Error, LocalizedError, Equatable {
    case connectionFailed(Error)
    case authenticationFailed
    case invalidResponse
    case receiveFailed(Error)
    case sendFailed(Error)
    case encodingError
    case invalidPort(Int)
    case fileSaveFailed(Error)
    case noServerIP
    case incompleteTransfer
    case directoryListingFailed
    case invalidServerIP(String)
    case invalidCredentials(String)
    case maxRetriesExceeded
    case taskCancelled // 新增

    var errorDescription: String? {
        switch self {
        case .connectionFailed:
            return "无法连接到服务器，请检查网络或服务器地址"
        case .authenticationFailed:
            return "用户名或密码错误，请检查设置"
        case .invalidResponse:
            return "服务器响应异常，请稍后重试"
        case .receiveFailed:
            return "无法接收服务器数据，请检查网络"
        case .sendFailed:
            return "无法发送命令，请检查网络"
        case .encodingError:
            return "命令编码错误，请联系支持"
        case .invalidPort(let port):
            return "端口 \(port) 无效，请检查配置"
        case .fileSaveFailed:
            return "文件保存失败，请检查存储空间"
        case .noServerIP:
            return "未配置服务器地址，请在设置中填写"
        case .incompleteTransfer:
            return "文件传输不完整，请重试"
        case .directoryListingFailed:
            return "无法获取目录列表，请检查服务器配置"
        case .invalidServerIP(let ip):
            return "无效的服务器地址：\(ip)"
        case .invalidCredentials(let message):
            return "无效凭据：\(message)"
        case .maxRetriesExceeded:
            return "达到最大重试次数，请检查网络连接"
        case .taskCancelled:
            return "任务被取消"
        }
    }

    var detailedDescription: String? {
        switch self {
        case .connectionFailed(let error):
            return "连接失败: \(error.localizedDescription)"
        case .authenticationFailed:
            return "认证失败"
        case .invalidResponse:
            return "收到无效响应"
        case .receiveFailed(let error):
            return "接收数据失败: \(error.localizedDescription)"
        case .sendFailed(let error):
            return "发送命令失败: \(error.localizedDescription)"
        case .encodingError:
            return "命令编码失败"
        case .invalidPort(let port):
            return "无效端口: \(port)"
        case .fileSaveFailed(let error):
            return "文件保存失败: \(error.localizedDescription)"
        case .noServerIP:
            return "服务器 IP 地址不可用"
        case .incompleteTransfer:
            return "文件传输不完整，接收数据大小不匹配"
        case .directoryListingFailed:
            return "目录列表获取失败"
        case .invalidServerIP(let ip):
            return "服务器 IP 地址无效：\(ip)"
        case .invalidCredentials(let message):
            return "凭据验证失败：\(message)"
        case .maxRetriesExceeded:
            return "达到最大重试次数，无法建立连接"
        case .taskCancelled:
            return "任务被取消"
        }
    }

    static func ==(lhs: FTPError, rhs: FTPError) -> Bool {
        switch (lhs, rhs) {
        case (.connectionFailed(let lError), .connectionFailed(let rError)):
            return lError.localizedDescription == rError.localizedDescription
        case (.authenticationFailed, .authenticationFailed):
            return true
        case (.invalidResponse, .invalidResponse):
            return true
        case (.receiveFailed(let lError), .receiveFailed(let rError)):
            return lError.localizedDescription == rError.localizedDescription
        case (.sendFailed(let lError), .sendFailed(let rError)):
            return lError.localizedDescription == rError.localizedDescription
        case (.encodingError, .encodingError):
            return true
        case (.invalidPort(let lPort), .invalidPort(let rPort)):
            return lPort == rPort
        case (.fileSaveFailed(let lError), .fileSaveFailed(let rError)):
            return lError.localizedDescription == rError.localizedDescription
        case (.noServerIP, .noServerIP):
            return true
        case (.incompleteTransfer, .incompleteTransfer):
            return true
        case (.directoryListingFailed, .directoryListingFailed):
            return true
        case (.invalidServerIP(let lIP), .invalidServerIP(let rIP)):
            return lIP == rIP
        case (.invalidCredentials(let lMsg), .invalidCredentials(let rMsg)):
            return lMsg == rMsg
        case (.maxRetriesExceeded, .maxRetriesExceeded):
            return true
        case (.taskCancelled, .taskCancelled):
            return true
        default:
            return false
        }
    }
}

// FTP 配置
struct FTPConfiguration {
    let username: String
    let password: String
    let initialPort: UInt16
    let maxRetries: Int
    let baseDirectory: URL
    let queueLabel: String
    let connectionTimeout: TimeInterval
    let dataConnectionTimeout: TimeInterval
    let transferTimeout: TimeInterval
    let receiveBufferSize: Int = 131072  // 新增：接收缓冲大小
    
    static var `default`: FTPConfiguration {
        FTPConfiguration(
            username: UserDefaults.standard.ftpUsername ?? "a12345678",
            password: UserDefaults.standard.ftpPassword ?? "a12345678",
            initialPort: UInt16(UserDefaults.standard.ftpPort),
            maxRetries: 5, // 增加重试次数
            baseDirectory: FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first!.appendingPathComponent("FTP"),
            queueLabel: "com.dianziqiegao.ftp",
            connectionTimeout: 300.0, // 从60s增加到300s（LUT 处理可能超过60s）
            dataConnectionTimeout: 30.0, // 从10s增加到30s
            transferTimeout: 600.0
        )
    }
}

// 网络状态监控
class NetworkMonitor: ObservableObject {
    @Published var isConnected: Bool = false
    /// 严格 WiFi 判断：仅当当前网络路径使用 WiFi 接口时为 true（WiFi 关闭、仅蜂窝/VPN 时不为 true）
    @Published var isWiFiConnected: Bool = false
    /// 当前连接的 WiFi SSID（连接相机热点时用于识别品牌；获取失败为 nil）
    @Published var currentSSID: String? = nil
    /// 本机是否正在开「个人热点」共享网络（2026-11-21 新增）。
    /// iPhone 开热点时 WiFi 芯片处于 AP 模式，NWPath 不会把它算作 .wifi 接口，
    /// 因此 isWiFiConnected 为 false，FTP 卡会误报「WiFi 未开启」。热点网段固定 172.20.10.0/28（本机 .1），用它兜底。
    @Published var isPersonalHotspot: Bool = false

    /// FTP/局域网是否就绪：连了 WiFi，或本机正开个人热点（2026-11-21）
    var isLocalNetworkReady: Bool { isWiFiConnected || isPersonalHotspot }
    @Published var ipAddress: String? = nil
    private let monitor = NWPathMonitor()
    private let queue = DispatchQueue(label: "com.dianziqiegao.networkmonitor")
    private weak var ftpService: FTPService?
    /// 定时主动刷新：NWPathMonitor 只在网络路径变化时回调，WiFi 已开启但路径无变化时
    /// isWiFiConnected / currentSSID 会一直停留在旧值，导致状态卡"WiFi未开启"。
    private var refreshTimer: Timer?
    /// 27.65.66：网络抖动去抖。Wi-Fi 休眠/扫描/漫游时 NWPath 会瞬间 unsatisfied，
    /// 之前一次就立刻 stopServerWithTimeout() → 监听端口关闭 → 电脑端 Connection refused。
    /// 连续 3 次（约 6 秒）都不通、且没有传输在跑，才真正停服。
    private var networkDownTicks = 0
    /// 记录「这次停服是网络原因导致的」，网络恢复后据此自动把服务拉起来。
    private var stoppedByNetworkLoss = false
    /// 自动拉起节流：网络状态每 2 秒刷新一次，避免同一轮反复调用 startServer
    private var lastAutoStartAttempt = Date.distantPast
    /// 诊断日志节流时间戳（每 5 秒最多一条网络状态日志）

    /// 获取当前 WiFi SSID（双路径：CNCopyCurrentNetworkInfo 需 entitlement；失败时用
    /// NEHotspotNetwork.fetchCurrent —— iOS 14+ 仅需位置权限、无需 entitlement）
    static func fetchCurrentSSID(completion: @escaping (String?) -> Void, silent: Bool = false) {
        // 1. 同步快路径：entitlement 已生效时直接拿到
        if let ssid = fetchCurrentSSIDSync() {
            if !silent { print("📡 [SSID] 获取到当前 WiFi: \(ssid)") }
            completion(ssid)
            return
        }
        // 2. 异步兜底：NEHotspotNetwork（不需要 Access WiFi Information entitlement）
        NEHotspotNetwork.fetchCurrent { network in
            if let ssid = network?.ssid, !ssid.isEmpty {
                if !silent { print("📡 [SSID] NEHotspotNetwork 获取到当前 WiFi: \(ssid)") }
                completion(ssid)
            } else {
                if !silent { print("📡 [SSID] 两条路径均未获取到 SSID（需位置权限授权）") }
                completion(nil)
            }
        }
    }

    private static func fetchCurrentSSIDSync() -> String? {
        guard let interfaces = CNCopySupportedInterfaces() as? [String] else {
            print("📡 [SSID] 无可用网络接口（模拟器不支持 / 系统限制）")
            return nil
        }
        for interface in interfaces {
            guard let info = CNCopyCurrentNetworkInfo(interface as CFString) as? [String: Any],
                  let ssid = info["SSID"] as? String, !ssid.isEmpty else { continue }
            return ssid
        }
        return nil
    }

    init(ftpService: FTPService) {
        self.ftpService = ftpService
        monitor.pathUpdateHandler = { [weak self] path in
            guard let self = self else { return }
            self.refreshStatus(path: path, silent: false)
        }
        monitor.start(queue: queue)
        // 定时主动刷新（2 秒）：NWPathMonitor 只在网络路径变化时回调，路径无变化时
        // WiFi 开关/SSID 状态不会更新；定时器兜底保证"2、WiFi未开启/已开启"始终准确。
        let timer = Timer(timeInterval: 2.0, repeats: true) { [weak self] _ in
            self?.refreshStatus(path: self?.monitor.currentPath, silent: true)
        }
        RunLoop.main.add(timer, forMode: .common)
        refreshTimer = timer
    }

    /// 统一刷新网络状态（路径变化回调 + 定时器共用）。
    /// silent=true 时 SSID 获取不打日志（避免定时刷新刷屏）。
    private func refreshStatus(path: Network.NWPath?, silent: Bool) {
        guard let path = path else { return }
        // 明确支持热点接口
        let isNetworkConnected = path.status == .satisfied && path.availableInterfaces.contains { interface in
            let name = interface.name
            return interface.type == .wifi || interface.type == .other || name == "bridge100" || name == "ap0" || name.hasPrefix("pdp_ip") || name.hasPrefix("utun")
        }
        // 严格 WiFi：WiFi 接口是否连接着。
        // 不能用 usesInterfaceType(.wifi) —— 相机热点等「无外网 WiFi」会被 iOS 判为默认路径走蜂窝，
        // usesInterfaceType(.wifi) 返回 false，导致 WiFi 明明连着却误判「未开启」。
        // availableInterfaces 反映所有已连接接口（含无外网的相机热点），不受默认路径影响。
        let isWiFi = path.status == .satisfied && path.availableInterfaces.contains { $0.type == .wifi }
        let newIP = self.getIPAddress()
        // 热点接口（bridge100/ap0）可能先于 IPv4 出现：此时也算局域网就绪，
        // 否则「开热点后服务不自动回来」的窗口会一直存在（2026-12-19）
        let hasHotspotIf = self.hasHotspotInterface()
        // 本机局域网是否就绪：有 IP，或热点接口已经建好
        let localReady = (newIP != nil) || hasHotspotIf
        // 个人热点判定：本机拿到 172.20.10.x（iPhone 热点固定网关 .1）即说明自己就是热点主机。
        // 此时 WiFi 处于 AP 模式，NWPath 不报 .wifi 接口，需靠网段兜底（2026-11-21）
        let isHotspot = (newIP?.hasPrefix("172.20.10.") ?? false) || hasHotspotIf
        DispatchQueue.main.async {
            self.isConnected = isNetworkConnected
            self.isWiFiConnected = isWiFi
            self.isPersonalHotspot = isHotspot
            self.ipAddress = newIP
            // 同步刷新当前 SSID（双路径：CNCopy + NEHotspotNetwork；非 WiFi 时置空）
            if isWiFi {
                NetworkMonitor.fetchCurrentSSID(silent: silent) { ssid in
                    DispatchQueue.main.async { [weak self] in
                        self?.currentSSID = ssid
                    }
                }
            } else {
                self.currentSSID = nil
            }

            // 2026-12-19：停服判据改成「本机局域网是否就绪」。
            // 蜂窝在线不代表 FTP 可达——之前 Wi-Fi 关掉后 isConnected 仍是 true，
            // 服务会挂着"服务中"却没有地址，用户看到的却是「没关、也连不上」。
            if !localReady {
                // 27.65.66：去抖（详见 networkDownTicks 注释）。
                // 只有「连续 3 次都不通 + 没有正在传的文件 + 没有启动/停止操作在跑」才停服，
                // 单次 2 秒的路径抖动不再把端口拆掉。
                self.networkDownTicks += 1
                let running = self.ftpService?.isRunning ?? false
                let busy = (self.ftpService?.activeTransferCount ?? 0) > 0
                    || (self.ftpService?.isOperationInProgress ?? false)
                if self.networkDownTicks >= 3, running, !busy {
                    print("🌐 网络持续断开 \(self.networkDownTicks) 次，停止 FTP 服务器")
                    self.stoppedByNetworkLoss = true
                    self.ftpService?.stopServerWithTimeout()
                    Task {
                        await self.ftpService?.connectionManager.removeAll()
                    }
                } else if self.networkDownTicks < 3 {
                    print("🌐 网络瞬时抖动（\(self.networkDownTicks)/3），保留 FTP 服务不拆端口")
                }
            } else {
                self.networkDownTicks = 0
                self.stoppedByNetworkLoss = false
                // 2026-12-19：不再只看「上次是不是被网络断的」。
                // 后台冻结停服、回前台时热点还没起、热点比启动晚几秒拿到 IP，
                // 都会让服务停在「已停止」且没有人再拉它。
                // 现在的规则：局域网就绪（有 IP 或热点接口）+ 服务没跑 + 用户没手动停
                // + App 在前台 + 5 秒内没试过 → 自动拉起。
                let autoStart = (UserDefaults.standard.object(forKey: "ftpAutoStart") as? Bool) ?? true
                let running = self.ftpService?.isRunning ?? false
                let busy = self.ftpService?.isOperationInProgress ?? false
                let userStopped = self.ftpService?.userStoppedByUser ?? false
                let appActive = UIApplication.shared.applicationState == .active
                let throttled = Date().timeIntervalSince(self.lastAutoStartAttempt) < 5
                if autoStart, localReady, !running, !busy, !userStopped, appActive, !throttled {
                    self.lastAutoStartAttempt = Date()
                    print("🌐 局域网已就绪（\(newIP ?? "热点接口")），自动拉起 FTP 服务器")
                    Task { await self.ftpService?.startServer() }
                }
            }
            // 注意：IP 暂时为 nil（热点桥接重建/APIPA 瞬间）不停止服务器——
            // 否则热点刚打开时 IP 在 172.20.10.1 与 nil 间抖动，服务器刚启动就被停，
            // 并与启动逻辑竞争导致 isOperationInProgress 卡住（"忽略启动请求"）
            self.ftpService?.updateServerAddress(isLocalNetworkReady: localReady)
        }
    }
    
    deinit {
        refreshTimer?.invalidate()
        monitor.cancel()
        print("🧹 [\(Date().timeIntervalSince1970)] NetworkMonitor 已销毁")
    }
    
    // 新增：公开方法，外部可以立即获取当前真实 IP（不依赖 Published 的延迟）
    func getCurrentIP() -> String? {
        return getIPAddress()
    }

    /// 本机是否已存在热点桥接接口（bridge100 / ap0）。
    /// iPhone 开热点时 IPv4 可能晚于接口创建几秒才分配，用它判断「热点已开」。
    fileprivate func hasHotspotInterface() -> Bool {
        var ifaddr: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&ifaddr) == 0, let first = ifaddr else { return false }
        defer { freeifaddrs(ifaddr) }
        var cur: UnsafeMutablePointer<ifaddrs>? = first
        while let ifa = cur?.pointee {
            let name = String(cString: ifa.ifa_name)
            if name == "bridge100" || name == "ap0" { return true }
            cur = ifa.ifa_next
        }
        return false
    }

    fileprivate func getIPAddress() -> String? {
        var address: String?
        var ifaddr: UnsafeMutablePointer<ifaddrs>?
        
        guard getifaddrs(&ifaddr) == 0, let firstAddr = ifaddr else {
            print("❌ [\(Date().timeIntervalSince1970)] 无法获取网络接口列表")
            return nil
        }
        
        defer { freeifaddrs(ifaddr) }
        
        var currentAddr: UnsafeMutablePointer<ifaddrs>? = firstAddr
        
        while let interface = currentAddr?.pointee {
            let name = String(cString: interface.ifa_name)
            let addrFamily = interface.ifa_addr.pointee.sa_family
            if addrFamily == UInt8(AF_INET) {
                var hostname = [CChar](repeating: 0, count: Int(NI_MAXHOST))
                getnameinfo(interface.ifa_addr, socklen_t(interface.ifa_addr.pointee.sa_len),
                            &hostname, socklen_t(hostname.count), nil, socklen_t(0), NI_NUMERICHOST)
                let ip = String(cString: hostname)
            }
            currentAddr = interface.ifa_next
        }
        
        currentAddr = firstAddr
        // FTP 服务器地址只能是热点/局域网接口；蜂窝接口（pdp_ip*）的运营商 IP 对 FTP 客户端毫无用处，
        // 热点未就绪时回退到蜂窝 IP 会导致服务器用 10.x 地址启动、227 响应返回错误地址 → 客户端连不上
        let preferredInterfaces = ["bridge100", "ap0", "en0", "en1", "utun0", "utun1"]
        
        for preferredInterface in preferredInterfaces {
            currentAddr = firstAddr
            while let interface = currentAddr?.pointee {
                let addrFamily = interface.ifa_addr.pointee.sa_family
                if addrFamily == UInt8(AF_INET) {
                    let name = String(cString: interface.ifa_name)
                    if name == preferredInterface {
                        var hostname = [CChar](repeating: 0, count: Int(NI_MAXHOST))
                        getnameinfo(interface.ifa_addr, socklen_t(interface.ifa_addr.pointee.sa_len),
                                    &hostname, socklen_t(hostname.count), nil, socklen_t(0), NI_NUMERICHOST)
                        let ip = String(cString: hostname)
                        
                        if ip.hasPrefix("127.") {
                            // print("⚠️ [\(Date().timeIntervalSince1970)] 忽略本地回环 IP: \(ip) (\(name))")
                        } else if ip.hasPrefix("169.254.") {
                            // print("⚠️ [\(Date().timeIntervalSince1970)] 忽略无效 APIPA IP: \(ip) (\(name))")
                        } else {
                            address = ip
                            return address
                        }
                    }
                }
                currentAddr = interface.ifa_next
            }
        }
        
        currentAddr = firstAddr
        while let interface = currentAddr?.pointee {
            let addrFamily = interface.ifa_addr.pointee.sa_family
            if addrFamily == UInt8(AF_INET) {
                let name = String(cString: interface.ifa_name)
                // 兜底扫描同样排除蜂窝接口（运营商 IP 对 FTP 服务器无意义）
                if name.hasPrefix("pdp_ip") {
                    currentAddr = interface.ifa_next
                    continue
                }
                var hostname = [CChar](repeating: 0, count: Int(NI_MAXHOST))
                getnameinfo(interface.ifa_addr, socklen_t(interface.ifa_addr.pointee.sa_len),
                            &hostname, socklen_t(hostname.count), nil, socklen_t(0), NI_NUMERICHOST)
                let ip = String(cString: hostname)
                
                if ip.hasPrefix("127.") {
                    // print("⚠️ [\(Date().timeIntervalSince1970)] 忽略本地回环 IP: \(ip) (\(name))")
                } else if ip.hasPrefix("169.254.") {
                    // print("⚠️ [\(Date().timeIntervalSince1970)] 忽略无效 APIPA IP: \(ip) (\(name))")
                } else {
                    address = ip
                    print("✅ [\(Date().timeIntervalSince1970)] 找到接口 (\(name)) IP: \(ip)")
                    return address
                }
            }
            currentAddr = interface.ifa_next
        }
        
        // print("❌ [\(Date().timeIntervalSince1970)] 未找到有效 Wi-Fi 或热点 IP")
        return nil
    }
}

// 异步信号量：等待时不阻塞调用线程/actor（关键：ConnectionManager 是 actor，
// 旧实现用 DispatchSemaphore.wait() 同步阻塞 actor，第 4 个上传会把整个 actor 卡死，
// 导致前 3 个完成后的 release 永远无法执行 → 死锁）
// 用 actor 实现：wait() 在无配额时挂起并让出 actor，signal() 可随时进入唤醒等待者
private actor AsyncSemaphore {
    private var value: Int
    private var waiters: [CheckedContinuation<Void, Never>] = []

    init(value: Int) {
        self.value = value
    }

    func wait() async {
        if value > 0 {
            value -= 1
        } else {
            await withCheckedContinuation { continuation in
                waiters.append(continuation)
            }
        }
    }

    func signal() {
        if let waiter = waiters.first {
            waiters.removeFirst()
            waiter.resume()
        } else {
            value += 1
        }
    }
}

// 连接管理
actor ConnectionManager {
    // FTP连接心跳检测
    private var heartbeatTimer: Timer?
    var lastCommandReceivedTime: Date = Date()
    
    private var connections: [UUID: ConnectionHandler] = [:]
    // 新增：公开只读的当前连接数（供 FTPService 使用）
    var connectionCount: Int {
        connections.count
    }
    private let maxConnections = 10
    private let uploadSemaphore = AsyncSemaphore(value: 3) // 限制最大并发上传任务为 3（异步等待，不阻塞 actor）

    fileprivate func add(_ handler: ConnectionHandler) async -> Bool {
        guard connections.count < maxConnections else {
            print("❌ [\(Date().timeIntervalSince1970)] 达到最大连接数: \(maxConnections)")
            await handler.sendResponse(code: 421, message: "Too many connections")
            handler.cancel()
            return false
        }
        connections[handler.id] = handler
        return true
    }

    fileprivate func acquireUploadSlot() async {
        await uploadSemaphore.wait()
    }

    fileprivate func releaseUploadSlot() async {
        await uploadSemaphore.signal()
    }

    func remove(_ id: UUID) {
        connections.removeValue(forKey: id)
    }

    fileprivate func forEach(_ body: (ConnectionHandler) -> Void) {
        connections.values.forEach(body)
    }

    fileprivate func filter(_ body: (ConnectionHandler) -> Bool) -> [ConnectionHandler] {
        connections.values.filter(body)
    }

    func removeAll() {
        connections.removeAll()
    }
}

// FTP 连接处理
private class ConnectionHandler {
    let id: UUID
    let connection: NWConnection
    private let configuration: FTPConfiguration
    private weak var ftpService: FTPService?
    private let queue: DispatchQueue
    private var authenticated = false
    private var userReceived = false
    private var dataListener: NWListener?
    private var dataConnection: NWConnection?
    private var pendingCommands: [(cmd: String, arg: String)] = []
    private var currentDirectory: URL
    private let onDisconnect: (UUID) -> Void
    fileprivate var lastActivity: Date
    private let commandChannel = AsyncChannel<(cmd: String, arg: String)>()
    
    private var clientDataEndpoint: Network.NWEndpoint?
    private var isPassiveMode: Bool = true

    // 27.58.57：REST 指定的续传偏移，下一个 RETR/STOR 消费后清零
    private var restartOffset: Int64 = 0
    // 27.58.57：ALLO 声明的文件大小（部分相机推图前会发），有它才能算出百分比进度
    private var allocSize: Int64?
    
    private let lutProcessor = LUTProcessor.shared
    
    // 新增心跳相关属性
    private var heartbeatTimer: Timer?
    var lastCommandReceivedTime: Date = Date()
    
    // 新增：数据传输中标志（传输期间暂停 45s 心跳断连，
    // 否则长视频上传时控制连接无命令会被心跳强制断开）
    private var isTransferring = false
    // 防重入：handleState(.failed/.cancelled) 与 receive 错误回调会多路径调用 cancel()，
    // 旧实现导致同一连接被清理两次、onDisconnect 触发两次。
    // cancel() 可能从 main queue（心跳/超时）与 connection queue（状态/接收回调）并发进入，用锁保护置位
    private let cancelLock = NSLock()
    private var isCancelled = false
    
    // isTransferring 的读写跨线程（写：协作线程池的 receiveFileData/sendFile；读：main/connection queue），
    // 统一用 cancelLock 保护，避免读到"陈旧 false"而在传输中误砍数据连接
    private func setIsTransferring(_ value: Bool) {
        cancelLock.lock()
        let changed = isTransferring != value
        isTransferring = value
        cancelLock.unlock()
        if changed {
            // 通知 FTPService 更新活跃传输计数（"传输优先"：传输进行中暂停 LUT 导出）
            ftpService?.transferActivityChanged(isActive: value)
        }
    }
    private var isTransferringSafe: Bool {
        cancelLock.lock()
        defer { cancelLock.unlock() }
        return isTransferring
    }

    init(
        connection: NWConnection,
        configuration: FTPConfiguration,
        ftpService: FTPService,
        queue: DispatchQueue,
        onDisconnect: @escaping (UUID) -> Void
    ) {
        self.id = UUID()
        self.connection = connection
        self.configuration = configuration
        self.ftpService = ftpService
        self.queue = queue
        self.currentDirectory = configuration.baseDirectory
        self.onDisconnect = onDisconnect
        self.lastActivity = Date()
        Task { await processCommands() }
    }

    func start() {
        // 直接在现有连接上设置 TCP keep-alive 参数
        let tcpOptions = NWProtocolTCP.Options()
        tcpOptions.enableKeepalive = true
        tcpOptions.keepaliveIdle = 2
        tcpOptions.keepaliveInterval = 1
        tcpOptions.keepaliveCount = 3
        tcpOptions.noDelay = true
        
        // 设置连接参数（必须在连接启动前设置）
        if let path = connection.currentPath {
            // 尝试设置 TCP 选项
            var parameters = NWParameters(tls: nil, tcp: tcpOptions)
            // 注意：NWConnection 的参数在创建时已固定，无法修改
            // 所以这里只能通过其他方式
        }
        
        connection.stateUpdateHandler = { [weak self] state in
            Task { await self?.handleState(state) }
        }
        receive()
        connection.start(queue: queue)
        startHeartbeat()
        print("✅ 新连接建立: \(id)")
    }

    func cancel() {
        cancelLock.lock()
        let alreadyCancelled = isCancelled
        isCancelled = true
        cancelLock.unlock()
        guard !alreadyCancelled else { return }
        print("🧹 [\(Date().timeIntervalSince1970)] 清理连接: \(id)")
        
        heartbeatTimer?.invalidate()
        heartbeatTimer = nil
        
        connection.stateUpdateHandler = nil
        if connection.state != .cancelled {
            connection.cancel()
        }
        
        // 传输进行中（STOR/RETR 数据流活跃）时不要清理数据连接：
        // 相机在慢速传输（后台网络受限/大视频）时可能提前断开控制连接（EOF/RST），
        // 若此时连带清理数据连接，正在接收的数据会被砍断 → 文件截断 → 226 发不出
        // → 客户端反复重传、列表卡住。数据流结束后 receiveFileData/sendFile 会自行清理。
        if !isTransferringSafe {
            Task {
                await cleanupDataConnection(immediate: true)
            }
        }
        
        // 只在真正需要断开控制连接时才调用 onDisconnect
        onDisconnect(id)
        print("🔌 连接已断开: \(id)")
    }

    private func handleState(_ state: NWConnection.State) async {
        switch state {
        case .ready:
            await sendResponse(code: 220, message: "FTP Server Ready (UTF-8 enabled)")
            // 新增：连接就绪后立即通知主服务刷新状态
            await ftpService?.checkActiveClients()
            print("🔄 [\(Date().timeIntervalSince1970)] 控制连接 Ready，刷新客户端状态")
            
        case .failed(let error):
            print("❌ 控制连接失败: \(error.localizedDescription)")
            cancel()
        case .cancelled:
            cancel()
        default:
            break
        }
    }
    
    // 新增心跳检测方法
    private func startHeartbeat() {
        heartbeatTimer = Timer.scheduledTimer(withTimeInterval: 5.0, repeats: true) { [weak self] _ in
            guard let self = self else { return }
            
            let now = Date()
            let timeSinceLastCommand = now.timeIntervalSince(self.lastCommandReceivedTime)
            
            // 相机联机场景需要较长空闲容忍时间
            // 传输进行中（STOR/RETR 数据流活跃）时跳过心跳断连，避免长视频被误杀
            if timeSinceLastCommand > 45.0 && !self.isTransferringSafe {
                print("⚠️ [\(Date().timeIntervalSince1970)] 连接 \(self.id) 心跳超时（无命令45秒），主动断开")
                DispatchQueue.main.async {
                    self.cancel()
                }
            }
        }
        
        if let timer = heartbeatTimer {
            RunLoop.main.add(timer, forMode: .common)
        }
    }

    private func receive() {
        let timeout = pendingCommands.contains(where: { $0.cmd == "STOR" }) ? configuration.connectionTimeout * 2 : configuration.connectionTimeout
        print("⏳ [\(Date().timeIntervalSince1970)] 控制连接超时: \(timeout)s")
        
        let timeoutWorkItem = DispatchWorkItem { [weak self] in
            guard let self = self else { return }
            // 传输进行中（STOR/RETR 数据流活跃）时控制连接无命令是正常的，跳过超时断连；
            // 否则长视频（>300s）传输期间控制连接被误杀，客户端报"连接超时"
            if self.isTransferringSafe {
                print("ℹ️ [\(Date().timeIntervalSince1970)] 传输进行中，跳过控制连接超时断连")
                return
            }
            print("❌ 连接超时: \(self.id)")
            self.cancel()
        }
        
        DispatchQueue.main.asyncAfter(deadline: .now() + timeout, execute: timeoutWorkItem)
        
        connection.receive(minimumIncompleteLength: 1, maximumLength: 1024) { [weak self] data, _, isComplete, error in
            guard let self = self else {
                timeoutWorkItem.cancel()
                return
            }
            
            timeoutWorkItem.cancel()
            self.lastActivity = Date()
            
            // 关键：更新最后收到命令的时间
            self.lastCommandReceivedTime = Date()
            
            if let error = error {
                print("❌ 接收错误: \(error.localizedDescription)")
                self.cancel()
                return
            }
            
            if let data = data, !data.isEmpty, let command = String(data: data, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines) {
                let parts = command.split(separator: " ", maxSplits: 1).map { String($0) }
                let cmd = parts[0].uppercased()
                let arg = parts.count > 1 ? parts[1] : ""
                Task {
                    await self.commandChannel.send((cmd: cmd, arg: arg))
                }
            }
            
            if !isComplete {
                self.receive()
            } else {
                self.cancel()
            }
        }
    }

    private func processCommands() async {
        for await (cmd, arg) in commandChannel {
            guard let decodedCmd = cmd.addingPercentEncoding(withAllowedCharacters: CharacterSet.urlQueryAllowed)?.removingPercentEncoding,
                  let decodedArg = arg.addingPercentEncoding(withAllowedCharacters: CharacterSet.urlQueryAllowed)?.removingPercentEncoding else {
                print("❌ [\(Date().timeIntervalSince1970)] UTF-8 解码失败: \(cmd) \(arg)")
                await sendResponse(code: 501, message: "Invalid command encoding")
                continue
            }
            
            print("📥 [\(Date().timeIntervalSince1970)] 收到命令: \(decodedCmd) \(decodedArg)")
            await processCommand(cmd: decodedCmd, arg: decodedArg)
            try? await Task.sleep(nanoseconds: 100_000_000) // 0.1秒延迟
        }
    }

    // MARK: - 被动端口管理（添加到文件顶部或任意位置）
    private func acquirePassivePort() -> UInt16? {
        passivePortLock.lock()
        defer { passivePortLock.unlock() }
        for p in passivePorts {
            let port = UInt16(p)
            if !usedPassivePorts.contains(port) {
                usedPassivePorts.insert(port)
                print("Allocated passive port: \(port)")
                return port
            }
        }
        return nil
    }

    private func releasePassivePort(_ port: UInt16) {
        passivePortLock.lock()
        defer { passivePortLock.unlock() }
        usedPassivePorts.remove(port)
        print("Released passive port: \(port)")
    }
    
    // MARK: - 创建被动监听器（添加到任意位置）
    private func createPassiveDataListener(on port: Network.NWEndpoint.Port, for handler: ConnectionHandler) {
        do {
            let listener = try NWListener(using: .tcp, on: port)
            listener.stateUpdateHandler = { [weak self] state in
                if case .failed(let error) = state {
                    print("Passive listener failed on port \(port): \(error)")
                    self?.releasePassivePort(port.rawValue)
                }
            }
            listener.newConnectionHandler = { [weak self, weak handler] newConnection in
                guard let self = self, let handler = handler else { return }
                handler.cleanupDataConnection()
                handler.dataConnection = newConnection
                newConnection.stateUpdateHandler = { state in
                    if case .failed = state {
                        self.releasePassivePort(port.rawValue)
                    }
                }
                newConnection.start(queue: self.queue)
                print("Data connection accepted on port: \(port)")
            }
            listener.start(queue: queue)
            handler.passiveListener = listener
        } catch {
            print("Failed to create passive listener on port \(port): \(error)")
            releasePassivePort(port.rawValue)
        }
    }
    
    // MARK: - 获取当前 Wi-Fi IP（确保存在）
    private func getCurrentWiFiIPAddress() -> String? {
        var address: String?
        var ifaddr: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&ifaddr) == 0, let first = ifaddr else { return nil }
        defer { freeifaddrs(ifaddr) }
        for ptr in sequence(first: first, next: { $0.pointee.ifa_next }) {
            let name = String(cString: ptr.pointee.ifa_name)
            if name.hasPrefix("en"),
               let addr = ptr.pointee.ifa_addr,
               addr.pointee.sa_family == UInt8(AF_INET) {
                var hostname = [CChar](repeating: 0, count: Int(NI_MAXHOST))
                if getnameinfo(addr, socklen_t(addr.pointee.sa_len), &hostname, socklen_t(hostname.count), nil, 0, NI_NUMERICHOST) == 0 {
                    address = String(cString: hostname)
                    break
                }
            }
        }
        return address
    }
    
    // MARK: - AssociatedObject 键（必须添加）
    private struct AssociatedKeys {
        static var passiveListener = "passiveListener"
    }
    
    private func processCommand(cmd: String, arg: String) async {
        switch cmd {
        case "USER":
            userReceived = arg == configuration.username
            print("📥 [\(Date().timeIntervalSince1970)] 用户名: \(arg), 预期: \(configuration.username), 匹配: \(userReceived)")
            await sendResponse(code: userReceived ? 331 : 530, message: userReceived ? "Password required" : "Invalid username")
            
        case "PASS":
            print("📥 [\(Date().timeIntervalSince1970)] 密码: \(arg), 预期: \(configuration.password), 用户验证: \(userReceived)")
            if userReceived && arg == configuration.password {
                authenticated = true
                await sendResponse(code: 230, message: "User logged in")
                print("✅ [\(Date().timeIntervalSince1970)] 认证成功: \(configuration.username)")
            } else {
                authenticated = false
                print("❌ [\(Date().timeIntervalSince1970)] 认证失败")
                await sendResponse(code: 530, message: "Authentication failed")
                cancel()
            }
            
        case "ALLO":
            // 27.58.57：记下客户端声明的文件大小，供进度条算百分比（不强制，失败也不影响传输）
            if authenticated {
                if let first = arg.split(separator: " ").first, let size = Int64(first), size > 0 {
                    allocSize = size
                }
                await sendResponse(code: 202, message: "ALLO command ignored")
            } else {
                await sendResponse(code: 530, message: "Not logged in")
            }

        case "TYPE":
            await sendResponse(code: arg == "I" || arg == "A" ? 200 : 504, message: arg == "I" || arg == "A" ? "Command okay" : "Command not implemented")
            
        case "OPTS":
            let params = arg.uppercased().split(separator: " ")
            if params.count >= 2 && params[0] == "UTF8" && params[1] == "ON" {
                print("📥 [\(Date().timeIntervalSince1970)] UTF8 已启用（始终支持）")
                await sendResponse(code: 200, message: "Always in UTF8 mode.")
            } else {
                await sendResponse(code: 504, message: "Command not understood.")
            }
            
        case "PASV":
            if authenticated {
                await setupPassiveMode(isExtended: false, sendResponseParam: true)
            } else {
                await sendResponse(code: 530, message: "Not logged in")
            }
        
            
        case "EPSV":
            if authenticated {
                await setupPassiveMode(isExtended: true, sendResponseParam: true)
            } else {
                await sendResponse(code: 530, message: "Not logged in")
            }
            
        case "PORT":
            if authenticated {
                // 解析 PORT 命令参数，格式为 h1,h2,h3,h4,p1,p2
                let parts = arg.split(separator: ",").map { String($0) }
                guard parts.count == 6,
                      let h1 = Int(parts[0]), let h2 = Int(parts[1]),
                      let h3 = Int(parts[2]), let h4 = Int(parts[3]),
                      let p1 = Int(parts[4]), let p2 = Int(parts[5]),
                      h1 >= 0, h1 <= 255, h2 >= 0, h2 <= 255,
                      h3 >= 0, h3 <= 255, h4 >= 0, h4 <= 255,
                      p1 >= 0, p1 <= 255, p2 >= 0, p2 <= 255 else {
                    print("❌ [\(Date().timeIntervalSince1970)] 无效 PORT 参数: \(arg)")
                    await sendResponse(code: 501, message: "Invalid PORT command")
                    return
                }
                let clientIP = "\(h1).\(h2).\(h3).\(h4)"
                let clientPort = UInt16(p1 * 256 + p2)
                guard let port = NWEndpoint.Port(rawValue: clientPort) else {
                    print("❌ [\(Date().timeIntervalSince1970)] 无效客户端端口: \(clientPort)")
                    await sendResponse(code: 501, message: "Invalid port number")
                    return
                }
                self.clientDataEndpoint = .hostPort(host: .init(clientIP), port: port)
                self.isPassiveMode = false // 标记为主动模式
                await sendResponse(code: 200, message: "PORT command successful")
                print("✅ [\(Date().timeIntervalSince1970)] PORT 设置: \(clientIP):\(clientPort)")
            } else {
                await sendResponse(code: 530, message: "Not logged in")
            }
            
        case "EPRT":
            if authenticated {
                // 解析 EPRT 命令参数，格式为 |1|IP|Port|（IPv4）或 |2|IP|Port|（IPv6）
                let parts = arg.split(separator: "|").map { String($0) }
                guard parts.count == 4, parts[0].isEmpty, parts[1] == "1" || parts[1] == "2",
                      let portNum = UInt16(parts[3]), let port = NWEndpoint.Port(rawValue: portNum) else {
                    print("❌ [\(Date().timeIntervalSince1970)] 无效 EPRT 参数: \(arg)")
                    await sendResponse(code: 501, message: "Invalid EPRT command")
                    return
                }
                let clientIP = parts[2]
                self.clientDataEndpoint = .hostPort(host: .init(clientIP), port: port)
                self.isPassiveMode = false // 标记为主动模式
                await sendResponse(code: 200, message: "EPRT command successful")
                print("✅ [\(Date().timeIntervalSince1970)] EPRT 设置: \(clientIP):\(port)")
            } else {
                await sendResponse(code: 530, message: "Not logged in")
            }
            
        case "NOOP":
            await sendResponse(code: 200, message: "NOOP okay")
            
        case "LIST":
            if authenticated {
                // 27.65.66：认路径参数（绝对/相对/文件），不再永远返回当前目录
                guard let target = resolveListingTarget(arg) else {
                    print("❌ [\(Date().timeIntervalSince1970)] LIST 路径不存在: \(arg)")
                    await sendResponse(code: 550, message: "No such file or directory")
                    return
                }
                await sendResponse(code: 150, message: "Opening data connection for directory listing")
                if dataConnection == nil || dataConnection?.state != .ready {
                    if isPassiveMode && (dataListener == nil || dataListener?.state.isFailed == true) {
                        await setupPassiveMode(isExtended: false, sendResponseParam: false)
                    } else if !isPassiveMode && clientDataEndpoint == nil {
                        await sendResponse(code: 503, message: "Bad sequence of commands")
                        return
                    }
                    await setupDataConnection()
                    let start = Date()
                    while dataConnection == nil || dataConnection?.state != .ready {
                        try? await Task.sleep(nanoseconds: 100_000_000) // 0.1s 轮询
                        if Date().timeIntervalSince(start) > configuration.dataConnectionTimeout {
                            print("❌ [\(Date().timeIntervalSince1970)] 数据连接等待超时")
                            await sendResponse(code: 425, message: "Cannot open data connection")
                            await cleanupDataConnection(immediate: true)
                            return
                        }
                    }
                }
                await sendDirectoryList(isMLSD: false, directory: target.directory, onlyFile: target.onlyFile)
                await sendResponse(code: 226, message: "Directory send OK")
                await cleanupDataConnection(immediate: false)
            } else {
                await sendResponse(code: 530, message: "Not logged in")
            }
            
        case "NLST":
            if authenticated {
                guard let target = resolveListingTarget(arg) else {
                    await sendResponse(code: 550, message: "No such file or directory")
                    return
                }
                await sendResponse(code: 150, message: "Opening data connection for name list")
                if dataConnection == nil || dataConnection?.state != .ready {
                    if isPassiveMode && (dataListener == nil || dataListener?.state.isFailed == true) {
                        await setupPassiveMode(isExtended: false, sendResponseParam: false)
                    } else if !isPassiveMode && clientDataEndpoint == nil {
                        await sendResponse(code: 503, message: "Bad sequence of commands")
                        return
                    }
                    await setupDataConnection()
                    let start = Date()
                    while dataConnection == nil || dataConnection?.state != .ready {
                        try? await Task.sleep(nanoseconds: 100_000_000)
                        if Date().timeIntervalSince(start) > configuration.dataConnectionTimeout {
                            print("Failed to establish data connection for NLST")
                            await sendResponse(code: 425, message: "Cannot open data connection")
                            await cleanupDataConnection(immediate: true)
                            return
                        }
                    }
                }
                await sendNameList(directory: target.directory, onlyFile: target.onlyFile)
                await sendResponse(code: 226, message: "Name list sent OK")
                await cleanupDataConnection(immediate: false)
            } else {
                await sendResponse(code: 530, message: "Not logged in")
            }
            
        case "MLSD":
            if authenticated {
                guard let target = resolveListingTarget(arg) else {
                    await sendResponse(code: 550, message: "No such file or directory")
                    return
                }
                await sendResponse(code: 150, message: "Opening data connection for MLSD")
                if dataConnection == nil || dataConnection?.state != .ready {
                    if isPassiveMode && (dataListener == nil || dataListener?.state.isFailed == true) {
                        await setupPassiveMode(isExtended: false, sendResponseParam: false)
                    } else if !isPassiveMode && clientDataEndpoint == nil {
                        await sendResponse(code: 503, message: "Bad sequence of commands")
                        return
                    }
                    await setupDataConnection()
                    let start = Date()
                    while dataConnection == nil || dataConnection?.state != .ready {
                        try? await Task.sleep(nanoseconds: 100_000_000) // 0.1s 轮询
                        if Date().timeIntervalSince(start) > configuration.dataConnectionTimeout {
                            print("❌ [\(Date().timeIntervalSince1970)] 数据连接等待超时")
                            await sendResponse(code: 425, message: "Cannot open data connection")
                            await cleanupDataConnection(immediate: true)
                            return
                        }
                    }
                }
                await sendDirectoryList(isMLSD: true, directory: target.directory, onlyFile: target.onlyFile)
                await sendResponse(code: 226, message: "Directory send OK")
                await cleanupDataConnection(immediate: false)
            } else {
                await sendResponse(code: 530, message: "Not logged in")
            }
            
        case "MLST":
            if authenticated {
                let targetPath = resolvePath(arg.isEmpty ? "." : arg)
                var isDirectory: ObjCBool = false
                let exists = FileManager.default.fileExists(atPath: targetPath.path, isDirectory: &isDirectory)
                if !exists {
                    await sendResponse(code: 550, message: "File or directory not found")
                    return
                }
                let dateFormatter = DateFormatter()
                dateFormatter.dateFormat = "yyyyMMddHHmmss"
                dateFormatter.timeZone = TimeZone(secondsFromGMT: 0)
                do {
                    let values = try targetPath.resourceValues(forKeys: [.isDirectoryKey, .fileSizeKey, .contentModificationDateKey])
                    let isDir = values.isDirectory ?? false
                    let size = values.fileSize ?? 0
                    let date = values.contentModificationDate ?? Date()
                    let dateStr = dateFormatter.string(from: date)
                    let type = isDir ? "type=dir" : "type=file"
                    let perm = isDir ? "perm=el" : "perm=rfp"
                    let entry = "\(type);size=\(size);\(perm);modify=\(dateStr); \(targetPath.lastPathComponent)"
                    await sendResponse(code: 250, message: "MLST \(entry)")
                } catch {
                    await sendResponse(code: 550, message: "Failed to get file info")
                }
            } else {
                await sendResponse(code: 530, message: "Not logged in")
            }
            
        case "REST":
            if authenticated {
                guard let offset = Int64(arg), offset >= 0 else {
                    await sendResponse(code: 501, message: "Invalid offset")
                    return
                }
                // 27.58.57：真正记住偏移，由下一个 RETR/STOR 消费（旧实现只回 350 不落地，续传无效）
                restartOffset = offset
                await sendResponse(code: 350, message: "Restart position accepted (\(offset))")
            } else {
                await sendResponse(code: 530, message: "Not logged in")
            }
            
        case "APPE":
            if authenticated {
                await ftpService?.connectionManager.acquireUploadSlot()
                let filePath = resolvePath(arg)
                let directory = filePath.deletingLastPathComponent()
                if !FileManager.default.fileExists(atPath: directory.path) {
                    do {
                        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
                    } catch {
                        print("❌ [\(Date().timeIntervalSince1970)] 创建目录失败: \(error.localizedDescription)")
                        await sendResponse(code: 550, message: "Failed to create directory")
                        await ftpService?.connectionManager.releaseUploadSlot()
                        return
                    }
                }
                if let dataConn = dataConnection, dataConn.state == .ready {
                    await sendResponse(code: 150, message: "Opening BINARY mode data connection for \(filePath.lastPathComponent)")
                    guard let outputStream = OutputStream(url: filePath, append: true) else {
                        print("❌ [\(Date().timeIntervalSince1970)] 无法打开文件流: \(filePath.lastPathComponent)")
                        await sendResponse(code: 550, message: "Failed to open file")
                        await ftpService?.connectionManager.releaseUploadSlot()
                        return
                    }
                    outputStream.open()
                    let transferOK = await receiveFileData(for: filePath, outputStream: outputStream, connection: dataConn)
                    outputStream.close()
                    if transferOK {
                        // fsync 确保数据落盘，避免后续读取到不完整文件
                        if let fh = try? FileHandle(forUpdating: filePath) {
                            try? fh.synchronize()
                            try? fh.close()
                        }
                        await sendResponse(code: 226, message: "File append OK")
                    } else {
                        // APPE 中断：删除可能被写坏的半截文件
                        print("❌ [\(Date().timeIntervalSince1970)] APPE 传输中断，清理半截文件: \(filePath.lastPathComponent)")
                        try? FileManager.default.removeItem(at: filePath)
                    }
                    await ftpService?.connectionManager.releaseUploadSlot()
                    await processPendingCommands()
                } else {
                    print("📡 [\(Date().timeIntervalSince1970)] 无数据连接，队列 APPE")
                    pendingCommands.append((cmd, arg))
                    await ftpService?.connectionManager.releaseUploadSlot()
                    if dataListener == nil || dataListener?.state == .cancelled || dataListener?.state.isFailed == true {
                        await setupPassiveMode()
                    }
                }
            } else {
                await sendResponse(code: 530, message: "Not logged in")
            }
            
        case "STAT":
            if authenticated {
                if arg.isEmpty {
                    let status = "Connections: \(await ftpService?.connectionManager.filter { _ in true }.count ?? 0), Directory: \(currentDirectory.path)"
                    await sendResponse(code: 211, message: status)
                } else {
                    let targetDir = resolvePath(arg)
                    var isDirectory: ObjCBool = false
                    let exists = FileManager.default.fileExists(atPath: targetDir.path, isDirectory: &isDirectory)
                    if !exists || !isDirectory.boolValue {
                        await sendResponse(code: 550, message: "Directory not found")
                        return
                    }
                    await sendResponse(code: 213, message: "Directory status for \(targetDir.path)")
                }
            } else {
                await sendResponse(code: 530, message: "Not logged in")
            }
            
        case "RETR":
            if authenticated {
                let filePath = resolvePath(arg)
                var isDirectory: ObjCBool = false
                let exists = FileManager.default.fileExists(atPath: filePath.path, isDirectory: &isDirectory)
                if !exists || isDirectory.boolValue {
                    await sendResponse(code: 550, message: "File not found or is a directory")
                    return
                }
                if !filePath.path.hasPrefix(configuration.baseDirectory.path) {
                    await sendResponse(code: 550, message: "Access denied: File outside base directory")
                    return
                }
                if let dataConn = dataConnection, dataConn.state == .ready {
                    await sendResponse(code: 150, message: "Opening BINARY mode data connection for \(filePath.lastPathComponent)")
                    await sendFile(path: filePath.path)
                    await sendResponse(code: 226, message: "File send OK")
                    await cleanupDataConnection(immediate: false)
                    await processPendingCommands()
                } else {
                    print("📡 [\(Date().timeIntervalSince1970)] 无数据连接，队列 RETR")
                    pendingCommands.append((cmd, arg))
                    if dataListener == nil || dataListener?.state == .cancelled || dataListener?.state.isFailed == true {
                        await setupPassiveMode()
                    }
                }
            } else {
                await sendResponse(code: 530, message: "Not logged in")
            }
            
        case "STOR":
            if authenticated {
                await ftpService?.connectionManager.acquireUploadSlot()
                let filePath = resolvePath(arg)
                let directory = filePath.deletingLastPathComponent()
                if !FileManager.default.fileExists(atPath: directory.path) {
                    do {
                        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
                        print("✅ [\(Date().timeIntervalSince1970)] 创建目录: \(directory.path)")
                    } catch {
                        print("❌ [\(Date().timeIntervalSince1970)] 创建目录失败: \(error.localizedDescription)")
                        await sendResponse(code: 550, message: "Failed to create directory: \(error.localizedDescription)")
                        await ftpService?.connectionManager.releaseUploadSlot()
                        await cleanupDataConnection(immediate: false)
                        await processPendingCommands()
                        return
                    }
                }
                do {
                    let attributes = try FileManager.default.attributesOfFileSystem(forPath: directory.path)
                    if let freeSpace = attributes[.systemFreeSize] as? Int64, freeSpace < 10 * 1024 * 1024 {
                        print("❌ [\(Date().timeIntervalSince1970)] 磁盘空间不足: \(freeSpace / 1024 / 1024) MB")
                        await sendResponse(code: 552, message: "Insufficient disk space")
                        await ftpService?.connectionManager.releaseUploadSlot()
                        await cleanupDataConnection(immediate: false)
                        await processPendingCommands()
                        return
                    }
                } catch {
                    print("❌ [\(Date().timeIntervalSince1970)] 无法检查磁盘空间: \(error.localizedDescription)")
                    await sendResponse(code: 550, message: "Failed to check disk space: \(error.localizedDescription)")
                    await ftpService?.connectionManager.releaseUploadSlot()
                    await cleanupDataConnection(immediate: false)
                    await processPendingCommands()
                    return
                }
                if let dataConn = dataConnection, dataConn.state == .ready {
                    // 27.58.57：REST 续传 —— 只有偏移与本地半截文件大小完全一致才追加，
                    // 否则按整文件重传（OutputStream 只能末尾追加，无法随机写）
                    let resumeOffset = self.restartOffset
                    self.restartOffset = 0
                    let expectedSize = self.allocSize ?? 0
                    self.allocSize = nil
                    let tempPath = filePath.appendingPathExtension("uploading")
                    var startOffset: Int64 = 0
                    if resumeOffset > 0,
                       let rec = FTPTransferResumeStore.shared.record(for: filePath),
                       rec.bytes == resumeOffset {
                        startOffset = rec.bytes
                        print("🔁 [断点续传] 从 \(startOffset) 字节继续: \(filePath.lastPathComponent)")
                    } else if resumeOffset > 0 {
                        print("⚠️ [断点续传] REST 偏移 \(resumeOffset) 与本机半截文件不匹配，改为整文件重传")
                    }
                    if startOffset == 0 {
                        FTPTransferResumeStore.shared.start(finalURL: filePath)
                    }

                    await sendResponse(code: 150, message: "Opening BINARY mode data connection for \(filePath.lastPathComponent)")
                    // 先写入临时文件，接收完成后原子替换，避免重传时文件忽隐忽现
                    guard let outputStream = OutputStream(url: tempPath, append: startOffset > 0) else {
                        print("❌ [\(Date().timeIntervalSince1970)] 无法打开文件流: \(filePath.lastPathComponent)")
                        await sendResponse(code: 550, message: "Failed to open file")
                        FTPTransferResumeStore.shared.abort(finalURL: filePath, keepPartial: false, reason: "打开文件流失败")
                        await ftpService?.connectionManager.releaseUploadSlot()
                        return
                    }
                    outputStream.open()
                    let transferOK = await receiveFileData(for: filePath, outputStream: outputStream, connection: dataConn, initialBytes: startOffset, expectedBytes: expectedSize)
                    outputStream.close()
                    if transferOK {
                        FTPTransferResumeStore.shared.finish(finalURL: filePath)
                        // fsync 确保数据落盘，避免后续读取到不完整文件
                        if let fh = try? FileHandle(forUpdating: tempPath) {
                            try? fh.synchronize()
                            try? fh.close()
                        }
                        // 原子替换：临时文件 → 最终文件
                        try? FileManager.default.removeItem(at: filePath)
                        try? FileManager.default.moveItem(at: tempPath, to: filePath)
                        // 落盘完成 → 通知 App 层归档（此时最终文件才真实存在）
                        await MainActor.run {
                            ftpService?.noteReceivedFile(name: filePath.lastPathComponent)
                            ftpService?.setLastProcessedFilePath(filePath)
                        }
                        await sendResponse(code: 226, message: "File receive OK")
                    } else {
                        // 27.58.57：中断时保留半截文件与偏移（enabled 由 receiveFileData 负责登记），
                        // 客户端重新连接并发 REST 时可从断点续传；过期残留由回前台清理。
                        print("❌ [\(Date().timeIntervalSince1970)] STOR 传输中断，半截文件保留待续传: \(filePath.lastPathComponent)")
                        FTPTransferResumeStore.shared.abort(finalURL: filePath, keepPartial: true, reason: "传输中断")
                    }
                    await ftpService?.connectionManager.releaseUploadSlot()
                    await processPendingCommands()
                } else {
                    print("📡 [\(Date().timeIntervalSince1970)] 无数据连接，队列 STOR")
                    pendingCommands.append((cmd, arg))
                    await ftpService?.connectionManager.releaseUploadSlot()
                    if isPassiveMode && (dataListener == nil || dataListener?.state.isFailed == true) {
                        await setupPassiveMode(isExtended: false, sendResponseParam: false)
                    } else if !isPassiveMode && clientDataEndpoint == nil {
                        await sendResponse(code: 503, message: "Bad sequence of commands")
                        return
                    }
                    await setupDataConnection()
                    let start = Date()
                    while dataConnection == nil || dataConnection?.state != .ready {
                        try? await Task.sleep(nanoseconds: 100_000_000) // 0.1s 轮询
                        if Date().timeIntervalSince(start) > configuration.dataConnectionTimeout {
                            print("❌ [\(Date().timeIntervalSince1970)] 数据连接等待超时")
                            await sendResponse(code: 425, message: "Cannot open data connection")
                            await cleanupDataConnection(immediate: true)
                            // 注意：本分支在入队时（上方）已 release 过一次，此处不得再 release，否则双释放突破 3 槽上限
                            return
                        }
                    }
                }
            } else {
                await sendResponse(code: 530, message: "Not logged in")
            }
            
        case "MKD":
            if authenticated {
                let targetPath = resolvePath(arg)
                if targetPath.path.hasPrefix(configuration.baseDirectory.path) {
                    do {
                        try FileManager.default.createDirectory(at: targetPath, withIntermediateDirectories: true)
                        await sendResponse(code: 257, message: "\"\(arg)\" directory created")
                        print("✅ [\(Date().timeIntervalSince1970)] 创建目录: \(targetPath.path)")
                    } catch {
                        print("❌ [\(Date().timeIntervalSince1970)] 创建目录失败: \(error.localizedDescription)")
                        await sendResponse(code: 550, message: "Failed to create directory: \(error.localizedDescription)")
                    }
                } else {
                    await sendResponse(code: 550, message: "Access denied: Directory outside base directory")
                }
            } else {
                await sendResponse(code: 530, message: "Not logged in")
            }
            
        case "RMD":
            if authenticated {
                let targetPath = resolvePath(arg)
                var isDirectory: ObjCBool = false
                let exists = FileManager.default.fileExists(atPath: targetPath.path, isDirectory: &isDirectory)
                if exists && isDirectory.boolValue && targetPath.path.hasPrefix(configuration.baseDirectory.path) {
                    do {
                        try FileManager.default.removeItem(at: targetPath)
                        await sendResponse(code: 250, message: "Directory removed")
                        print("✅ [\(Date().timeIntervalSince1970)] 删除目录: \(targetPath.path)")
                    } catch {
                        print("❌ [\(Date().timeIntervalSince1970)] 删除目录失败: \(error.localizedDescription)")
                        await sendResponse(code: 550, message: "Failed to remove directory: \(error.localizedDescription)")
                    }
                } else {
                    await sendResponse(code: 550, message: "Directory not found or not a directory or access denied")
                }
            } else {
                await sendResponse(code: 530, message: "Not logged in")
            }
            
        case "RNFR":
            if authenticated {
                let fromPath = resolvePath(arg)
                var isDirectory: ObjCBool = false
                let exists = FileManager.default.fileExists(atPath: fromPath.path, isDirectory: &isDirectory)
                if exists && fromPath.path.hasPrefix(configuration.baseDirectory.path) {
                    pendingCommands.append(("RNFR", fromPath.path)) // 暂存源路径
                    await sendResponse(code: 350, message: "Ready for RNTO")
                    print("📥 [\(Date().timeIntervalSince1970)] RNFR 源路径: \(fromPath.path)")
                } else {
                    await sendResponse(code: 550, message: "File or directory not found or access denied")
                }
            } else {
                await sendResponse(code: 530, message: "Not logged in")
            }
            
        case "RNTO":
            if authenticated {
                guard let lastPending = pendingCommands.last, lastPending.cmd == "RNFR" else {
                    await sendResponse(code: 503, message: "Bad sequence of commands (RNFR required first)")
                    return
                }
                let fromPath = URL(fileURLWithPath: lastPending.arg)
                let toPath = resolvePath(arg)
                if toPath.path.hasPrefix(configuration.baseDirectory.path) {
                    do {
                        try FileManager.default.moveItem(at: fromPath, to: toPath)
                        pendingCommands.removeLast()
                        await sendResponse(code: 250, message: "Rename successful")
                        print("✅ [\(Date().timeIntervalSince1970)] 重命名: \(fromPath.path) -> \(toPath.path)")
                    } catch {
                        print("❌ [\(Date().timeIntervalSince1970)] 重命名失败: \(error.localizedDescription)")
                        await sendResponse(code: 550, message: "Failed to rename: \(error.localizedDescription)")
                    }
                } else {
                    await sendResponse(code: 550, message: "Access denied: Target outside base directory")
                }
            } else {
                await sendResponse(code: 530, message: "Not logged in")
            }
            
        case "CWD":
            if authenticated {
                let targetDir = resolvePath(arg.isEmpty ? "/" : arg)
                var isDirectory: ObjCBool = false
                let exists = FileManager.default.fileExists(atPath: targetDir.path, isDirectory: &isDirectory)
                if exists && isDirectory.boolValue && targetDir.path.hasPrefix(configuration.baseDirectory.path) {
                    currentDirectory = targetDir
                    let relPath = targetDir.relativePath(from: configuration.baseDirectory) ?? "/"
                    await sendResponse(code: 250, message: "Directory changed to \(relPath)")
                    print("✅ [\(Date().timeIntervalSince1970)] 更改目录: \(targetDir.path)")
                } else {
                    await sendResponse(code: 550, message: "Directory not found or not a directory or access denied")
                }
            } else {
                await sendResponse(code: 530, message: "Not logged in")
            }
            
        case "CDUP":
            if authenticated {
                let parentDir = currentDirectory.deletingLastPathComponent()
                if parentDir.path.hasPrefix(configuration.baseDirectory.path) {
                    currentDirectory = parentDir
                    let relPath = currentDirectory.relativePath(from: configuration.baseDirectory) ?? "/"
                    await sendResponse(code: 250, message: "Directory changed to parent: \(relPath)")
                    print("✅ [\(Date().timeIntervalSince1970)] 更改到父目录: \(currentDirectory.path)")
                } else {
                    await sendResponse(code: 550, message: "Access denied: Cannot go above base directory")
                }
            } else {
                await sendResponse(code: 530, message: "Not logged in")
            }
            
        case "PWD":
            if authenticated {
                let relPath = currentDirectory.relativePath(from: configuration.baseDirectory) ?? "/"
                await sendResponse(code: 257, message: quotePath(relPath))
            } else {
                await sendResponse(code: 530, message: "Not logged in")
            }
            
        case "DELE":
            if authenticated {
                let filePath = resolvePath(arg)
                var isDirectory: ObjCBool = false
                let exists = FileManager.default.fileExists(atPath: filePath.path, isDirectory: &isDirectory)
                if exists && !isDirectory.boolValue && filePath.path.hasPrefix(configuration.baseDirectory.path) {
                    do {
                        try FileManager.default.removeItem(at: filePath)
                        await sendResponse(code: 250, message: "File deleted")
                        print("✅ [\(Date().timeIntervalSince1970)] 删除文件: \(filePath.path)")
                    } catch {
                        print("❌ [\(Date().timeIntervalSince1970)] 删除文件失败: \(error.localizedDescription)")
                        await sendResponse(code: 550, message: "Failed to delete file: \(error.localizedDescription)")
                    }
                } else {
                    await sendResponse(code: 550, message: "File not found or is a directory or access denied")
                }
            } else {
                await sendResponse(code: 530, message: "Not logged in")
            }
            
        case "FEAT":
            await sendResponse(code: 211, message: "Features: UTF8, EPSV, PORT, EPRT, MLSD, MLST, REST STREAM, SIZE, MKD, RMD, RNFR, RNTO, CWD, DELE, PWD, CDUP, NLST")
            
        case "QUIT":
            // 27.58.67/68：按 RFC 959 正常告别（以前回 502，客户端断开要等超时；
            // 现在先回 221 并留一点时间让字节真的发出去，再关连接，避免客户端读到 EOF 而不是 221）
            await sendResponse(code: 221, message: "Goodbye")
            try? await Task.sleep(nanoseconds: 300_000_000)
            cancel()

        default:
            await sendResponse(code: 502, message: "Command not implemented")
        }
    }
    
    private func sendDirectoryList(isMLSD: Bool = false, directory: URL? = nil, onlyFile: URL? = nil) async {
        let targetDirectory = directory ?? currentDirectory
        
        let dateFormatter = DateFormatter()
        if isMLSD {
            dateFormatter.dateFormat = "yyyyMMddHHmmss"
            dateFormatter.timeZone = TimeZone(secondsFromGMT: 0)
        } else {
            dateFormatter.dateFormat = "MMM dd HH:mm"
            dateFormatter.locale = Locale(identifier: "en_US_POSIX")
        }
        
        do {
            let keys: Set<URLResourceKey> = [.isDirectoryKey, .fileSizeKey, .contentModificationDateKey]
            // 27.65.66：带单文件参数时只列这一个文件（LIST <文件> 的标准行为）
            let files = try onlyFile.map { [$0] } ?? FileManager.default.contentsOfDirectory(
                at: targetDirectory,
                includingPropertiesForKeys: Array(keys)
            )
            var list: [String] = []
            for file in files.sorted(by: { $0.lastPathComponent.lowercased() < $1.lastPathComponent.lowercased() }) {
                let name = file.lastPathComponent
                let values = try file.resourceValues(forKeys: keys)
                let isDir = values.isDirectory ?? false
                let size = values.fileSize ?? 0
                let date = values.contentModificationDate ?? Date()
                let dateStr = dateFormatter.string(from: date)
                
                let entry: String
                if isMLSD {
                    let type = isDir ? "type=dir" : "type=file"
                    let perm = isDir ? "perm=el" : "perm=rfp"
                    entry = "\(type);size=\(size);\(perm);modify=\(dateStr); \(name)\r\n"
                } else {
                    let permissions = isDir ? "drwxr-xr-x" : "-rw-r--r--"
                    entry = String(format: "%@ 1 ftp ftp %10d %@ %@\r\n", permissions, size, dateStr, name)
                }
                list.append(entry)
            }
            
            // 对于 MLSD，添加当前目录条目（单文件列表不加）
            if isMLSD && onlyFile == nil {
                let cdirDateStr = dateFormatter.string(from: Date())
                list.insert("type=cdir;perm=el;modify=\(cdirDateStr); .\r\n", at: 0)
            }
            
            let fullList = list.joined(separator: "")
            guard let data = fullList.data(using: .utf8) else {
                print("❌ 无法编码目录列表")
                await sendResponse(code: 550, message: "Failed to encode directory list")
                return
            }
            
            print("📤 [\(Date().timeIntervalSince1970)] 发送目录列表: \(list.count) 条 (MLSD: \(isMLSD))")
            await sendData(data)
        } catch {
            print("❌ 无法获取目录列表: \(error.localizedDescription)")
            await sendResponse(code: 550, message: "Failed to get directory list")
        }
    }
    
    private func sendNameList(directory: URL? = nil, onlyFile: URL? = nil) async {
        let targetDirectory = directory ?? currentDirectory
        
        do {
            // 27.65.66：NLST <文件> 只回该文件名
            if let onlyFile = onlyFile {
                if let data = (onlyFile.lastPathComponent + "\r\n").data(using: .utf8) {
                    await sendData(data)
                }
                return
            }
            let files = try FileManager.default.contentsOfDirectory(atPath: targetDirectory.path)
            let list = files.sorted { $0.lowercased() < $1.lowercased() }
            var response = ""
            for file in list {
                response += file + "\r\n"
            }
            
            guard let data = response.data(using: .utf8) else {
                print("Failed to encode NLST response")
                await sendResponse(code: 550, message: "Failed to encode name list")
                return
            }
            
            print("Sending NLST: \(list.count) files")
            await sendData(data)
        } catch {
            print("Failed to read directory for NLST: \(error.localizedDescription)")
            await sendResponse(code: 550, message: "Failed to list directory")
        }
    }

    private func sendRecursiveDirectoryList() async {
        var list: [String] = []
        let formatter = DateFormatter()
        formatter.dateFormat = "MMM dd HH:mm"
        formatter.locale = Locale(identifier: "en_US_POSIX")
        
        func enumerateDirectory(_ url: URL, prefix: String, relativePath: String) throws {
            let files = try FileManager.default.contentsOfDirectory(
                at: url,
                includingPropertiesForKeys: [.fileResourceTypeKey, .creationDateKey, .fileSizeKey, .isDirectoryKey]
            )
            if !relativePath.isEmpty {
                list.append("\r\n\(relativePath):")
            }
            for file in files.sorted(by: { $0.lastPathComponent.lowercased() < $1.lastPathComponent.lowercased() }) {
                let name = file.lastPathComponent
                let isDir = (try? file.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) ?? false
                let size = (try? file.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
                let date = (try? file.resourceValues(forKeys: [.creationDateKey]).creationDate) ?? Date()
                let dateStr = formatter.string(from: date)
                let permissions = isDir ? "drwxr-xr-x" : "-rw-r--r--"
                let entry = String(format: "%@ 1 owner group %10d %@ %@\r\n", permissions, size, dateStr, name)
                list.append("\(prefix)\(entry)")
                if isDir {
                    let newRelativePath = relativePath.isEmpty ? name : "\(relativePath)/\(name)"
                    try enumerateDirectory(file, prefix: prefix, relativePath: newRelativePath)
                }
            }
        }
        
        do {
            try enumerateDirectory(currentDirectory, prefix: "", relativePath: "")
            guard let data = list.joined(separator: "\r\n").data(using: .utf8) else {
                print("❌ 无法编码递归目录列表")
                await sendResponse(code: 550, message: "Failed to encode directory list")
                return
            }
            await sendData(data)
        } catch {
            print("❌ 无法枚举目录: \(error.localizedDescription)")
            await sendResponse(code: 550, message: "Failed to list directory")
        }
    }

    private func sendData(_ data: Data) async {
        guard let dataConn = dataConnection, dataConn.state == .ready else {
            print("❌ 无有效数据连接")
            await sendResponse(code: 426, message: "Data connection closed")
            return
        }
        
        // 30 秒发送超时兜底：contentProcessed 在死连接上可能永不回调，导致 RETR/目录列表永久挂起
        // 闭包参数显式标注类型：resume 发生在嵌套函数内且无参，需要靠参数类型推断 T=Void
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            let lock = NSLock()
            var resumed = false
            func finish() {
                lock.lock()
                if !resumed {
                    resumed = true
                    lock.unlock()
                    continuation.resume()
                } else {
                    lock.unlock()
                }
            }
            dataConn.send(content: data, completion: .contentProcessed { error in
                if let error = error {
                    print("❌ 发送数据失败: \(error.localizedDescription)")
                    Task { await self.sendResponse(code: 550, message: "Failed to send data") }
                }
                finish()
            })
            DispatchQueue.main.asyncAfter(deadline: .now() + 30.0) {
                if resumed == false {
                    print("⚠️ 发送数据超时(30s)，强制结束发送")
                }
                finish()
            }
        }
    }

    private func resolvePath(_ arg: String) -> URL {
        if arg.starts(with: "/") {
            let normalizedArg = arg.dropFirst().split(separator: "/").filter { $0 != "." && $0 != ".." }.joined(separator: "/")
            return configuration.baseDirectory.appendingPathComponent(normalizedArg)
        } else {
            let components = arg.split(separator: "/").filter { $0 != "." && $0 != ".." }.map { String($0) }
            return components.reduce(currentDirectory) { $0.appendingPathComponent($1) }
        }
    }

    // MARK: - LIST / NLST / MLSD 的路径参数（27.65.66）
    /// 以前这三个命令**完全忽略参数**，一律返回「当前目录」，于是任何 `LIST /some/dir`
    /// 都会返回错目录：curl 这类先 CWD 再 LIST 的客户端看不出来，但 FileZilla、Windows
    /// 资源管理器、Finder 都会显示错乱（点了子目录还是根目录的内容）。
    /// 这里统一解析参数：空 → 当前目录；目录 → 该目录；文件 → 只列该文件。
    /// 路径不存在返回 nil（调用方回 550）。
    private func resolveListingTarget(_ arg: String) -> (directory: URL, onlyFile: URL?)? {
        let trimmed = arg.trimmingCharacters(in: .whitespacesAndNewlines)
        // 选项参数（LIST -la 之类）忽略，按当前目录处理
        let cleaned = trimmed.hasPrefix("-") ? "" : trimmed
        guard !cleaned.isEmpty else { return (currentDirectory, nil) }
        let target = resolvePath(cleaned)
        var isDir: ObjCBool = false
        guard FileManager.default.fileExists(atPath: target.path, isDirectory: &isDir) else { return nil }
        if isDir.boolValue { return (target, nil) }
        // 单个文件：列它本身（父目录只用于取路径上下文）
        return (target.deletingLastPathComponent(), target)
    }

    
    // MARK: - 图片预览加载（2026-10-27 起：不再生成缩略图，一律原始尺寸；后台线程解码避免主线程卡死）
    /// 使用 CGImageSource 快速生成指定最大尺寸的缩略图，避免 Data(contentsOf:) + UIImage(data:) 全尺寸解码。
    /// 注：主预览链路已切换为 loadOriginalImageAsync（原始尺寸），本方法保留供其它缩略图场景使用。
    private func createThumbnail(from fileURL: URL, maxDimension: CGFloat) -> UIImage? {
        guard let imageSource = CGImageSourceCreateWithURL(fileURL as CFURL, nil) else {
            return nil
        }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: maxDimension
        ]
        guard let cgImage = CGImageSourceCreateThumbnailAtIndex(imageSource, 0, options as CFDictionary) else {
            return nil
        }
        return UIImage(cgImage: cgImage)
    }

    /// 后台线程加载原始尺寸图片（2026-10-27：原图预览不再缩略，直接用原始尺寸）
    /// 替代原先 createThumbnail(1024) 的快速预览：原始尺寸保证放大后细节清晰；
    /// 解码放在全局队列，避免主线程全尺寸解码卡顿/闪退。
    private func loadOriginalImageAsync(from fileURL: URL) async -> UIImage? {
        await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                let image = UIImage(contentsOfFile: fileURL.path)
                continuation.resume(returning: image)
            }
        }
    }
    
    private func handleOriginalFile(_ fileURL: URL, isImage: Bool) async {
        // 2026-10-27 起不再缩略：先在后台加载原始尺寸，避免主线程全尺寸解码
        var previewImage: UIImage?
        if isImage {
            previewImage = await loadOriginalImageAsync(from: fileURL)
        }
        await MainActor.run {
            ftpService?.setLastProcessedFilePath(fileURL)
            ftpService?.noteReceivedFile()
            ftpService?.onFileReceived?(fileURL)
            ftpService?.setLastSavedLUTVideoURL(nil)

            if isImage, let previewImage = previewImage {
                ftpService?.onImageProcessed?(previewImage, previewImage, nil, fileURL)
            }
        }

        await sendResponse(code: 226, message: "Transfer complete")
        pendingCommands.removeAll()
        await cleanupDataConnection(immediate: true)
    }
    
    // MARK: - 加强版传输后保活（缩短版，避免一直续命）
    private func performPostTransferKeepAlive() async {
        // 27.58.65：原来这里会在传输后向控制连接「主动」发 8 次 `200 NOOP okay`（持续约 40 秒）。
        // FTP 协议是严格的一问一答，未经请求的 200 会插在客户端下一条命令（PASV/STOR/TYPE）的
        // 应答前面，客户端把这条 200 当成自己命令的回复 → 协议错位 → 重试/等超时。
        // 真机现象就是「循环上传时卡很久才继续」。保活改用「服务端不发任何东西、客户端自己 NOOP」。
        return
    }

    // MARK: - receiveFileData（已整合加强保活）
    // 返回值：true = 传输完整完成（调用方做原子替换）；false = 传输被中断或文件被拒
    //（超时/网络/写盘失败/超1GB/格式不支持，内部已回错误码并清理半截文件，调用方跳过替换）
    private func receiveFileData(for fileURL: URL, outputStream: OutputStream, connection: NWConnection, initialBytes: Int64 = 0, expectedBytes: Int64 = 0) async -> Bool {
        print("Ftp处理流程:一、receiveFileData方法（resume offset: \(initialBytes)，expected: \(expectedBytes)）")
        setIsTransferring(true)
        defer { setIsTransferring(false) }
        // 27.58.57：一次传输一个后台时间片；切后台后还能继续跑几十秒把这张传完
        let bgKey = "recv-\(fileURL.lastPathComponent)"
        TransferBackgroundKeeper.shared.begin(bgKey)
        defer { TransferBackgroundKeeper.shared.end(bgKey) }

        guard connection.state == .ready else {            print("Data connection unavailable: \(connection.state) [Connection: \(self.id)]")
            await sendResponse(code: 426, message: "Data connection closed")
            await cleanupDataConnection(immediate: true)
            return false
        }

        let bufferSize = 4 * 1024 * 1024
        let startTime = Date()
        var totalReceived: Int64 = initialBytes

        print("Start receiving file: \(fileURL.lastPathComponent)")

        // ── 空闲超时看门狗：客户端停止发送数据时强制中断，避免永久挂起占用上传槽 ──
        // 原实现把超时检查放在 for-await 循环体内，只有收到数据才会检查，
        // 一旦数据流停滞（相机暂停/网络拥塞）就无限期挂起，槽位永不释放。
        // 状态用引用类型 box：@Sendable Task 捕获值类型局部变量只会拿到副本，必须共享同一实例
        final class ReceiveState: @unchecked Sendable {
            let lock = NSLock()
            var lastDataTime = Date()
            var idleTimedOut = false
        }
        let state = ReceiveState()
        // 空闲判定 20 秒（检查粒度 5 秒，最坏约 25 秒恢复）：正常传输数据块间隔为毫秒~秒级，
        // 连续 20 秒无数据即可判定停滞；缩短后卡死恢复周期从 ~60s 降至 ~25s。
        // 注：再短（如 <10s）可能误杀"慢速但仍在流动"的大视频传输（后台网络受限时数据块间隔可达数秒）。
        let idleTimeout: TimeInterval = 20
        let watchdog = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 5_000_000_000) // 每 5 秒检查一次
                guard let self = self else { return }
                state.lock.lock()
                let idle = Date().timeIntervalSince(state.lastDataTime)
                state.lock.unlock()
                if idle > idleTimeout {
                    state.lock.lock()
                    state.idleTimedOut = true
                    state.lock.unlock()
                    print("⚠️ [\(Date().timeIntervalSince1970)] 数据空闲超时（\(Int(idle))s 无数据），中断传输: \(fileURL.lastPathComponent)")
                    await self.cleanupDataConnection(immediate: true) // 取消数据连接，触发 receive 回调结束数据流
                    break
                }
            }
        }
        defer { watchdog.cancel() }

        let stream = AsyncStream<Data> { continuation in
            func receiveChunk() {
                connection.receive(minimumIncompleteLength: 1, maximumLength: bufferSize) { data, _, isComplete, error in
                    if let error = error {
                        print("Data receive error: \(error.localizedDescription)")
                        continuation.finish()
                        return
                    }
                    if let data = data, !data.isEmpty { continuation.yield(data) }
                    if isComplete || data == nil {
                        print("Data stream ended, isComplete: \(isComplete)")
                        continuation.finish()
                    } else {
                        receiveChunk()
                    }
                }
            }
            receiveChunk()
        }

        for await data in stream {
            state.lock.lock()
            state.lastDataTime = Date()
            state.lock.unlock()

            guard ftpService?.networkMonitor.isConnected ?? false else {
                print("Network unavailable")
                await sendResponse(code: 426, message: "Network disconnected")
                FTPTransferResumeStore.shared.abort(finalURL: fileURL, keepPartial: true, reason: "网络断开")
                await cleanupDataConnection(immediate: true)
                return false
            }

            guard Date().timeIntervalSince(startTime) < configuration.transferTimeout else {
                print("Transfer timeout: \(totalReceived) bytes")
                await sendResponse(code: 451, message: "Transfer timed out")
                pendingCommands.removeAll()
                FTPTransferResumeStore.shared.abort(finalURL: fileURL, keepPartial: true, reason: "传输超时")
                await cleanupDataConnection(immediate: true)
                return false
            }

            if let streamError = outputStream.streamError {
                print("OutputStream error: \(streamError.localizedDescription)")
                await sendResponse(code: 550, message: "Failed to write to file")
                pendingCommands.removeAll()
                FTPTransferResumeStore.shared.abort(finalURL: fileURL, keepPartial: false, reason: "写入失败")
                await cleanupDataConnection(immediate: true)
                return false
            }

            totalReceived += Int64(data.count)
            let bytesWritten = data.withUnsafeBytes { outputStream.write($0.baseAddress!, maxLength: data.count) }

            if bytesWritten < data.count {
                print("Write failed: \(bytesWritten)/\(data.count)")
                await sendResponse(code: 451, message: "Failed to write data")
                pendingCommands.removeAll()
                FTPTransferResumeStore.shared.abort(finalURL: fileURL, keepPartial: true, reason: "写盘中断")
                await cleanupDataConnection(immediate: true)
                return false
            }

            // 27.58.57：记录本次已收字节（节流落盘），供断点续传使用
            FTPTransferResumeStore.shared.update(finalURL: fileURL, bytes: totalReceived)

            let progressMB = Double(totalReceived) / (1024 * 1024)
            let fileProgress: Double? = expectedBytes > 0
                ? min(1, max(0, Double(totalReceived) / Double(expectedBytes)))
                : nil
            await MainActor.run {
                ftpService?.onUploadProgress?(progressMB, fileURL.lastPathComponent)
                ftpService?.noteActiveTransfer(name: fileURL.lastPathComponent, bytesMB: progressMB, progress: fileProgress)
            }
        }

        // 接收完成（数据流正常结束，或看门狗中断）。
        // 上传槽位统一由调用方（STOR/APPE）释放，此处不再 release，避免双释放。
        state.lock.lock()
        let didIdleTimeout = state.idleTimedOut
        state.lock.unlock()
        if didIdleTimeout {
            print("🚫 [\(Date().timeIntervalSince1970)] 传输因空闲超时中断，半截文件保留待续传: \(fileURL.lastPathComponent)")
            FTPTransferResumeStore.shared.abort(finalURL: fileURL, keepPartial: true, reason: "空闲超时")
            await sendResponse(code: 451, message: "Transfer idle timeout")
            pendingCommands.removeAll()
            await cleanupDataConnection(immediate: true)
            return false
        }

        // ────────────────────────────────────────────────────────────────
        //          第一步：检查文件大小（超过 1GB 直接拒绝处理并删除）
        // ────────────────────────────────────────────────────────────────
        let oneGB: Int64 = 1_073_741_824

        if totalReceived > oneGB {
            print("🚫 [FTP] 文件超过 1GB (\(totalReceived / 1_073_741_824) GB)，接收完成但将被自动删除: \(fileURL.lastPathComponent)")

            FailedLogManager.shared.appendGlobal("\(fileURL.lastPathComponent) → 文件超过 1GB (\(totalReceived) 字节)，已自动删除")

            // ⚡ 文件还在 .uploading，删除正确路径
            let tempURL = fileURL.appendingPathExtension("uploading")
            FTPTransferResumeStore.shared.abort(finalURL: fileURL, keepPartial: false, reason: "超过 1GB 拒绝")
            try? FileManager.default.removeItem(at: tempURL)
            print("🗑️ 已自动删除超大文件: \(fileURL.lastPathComponent)")

            await sendResponse(code: 226, message: "Transfer complete")
            pendingCommands.removeAll()
            await cleanupDataConnection(immediate: true)
            
            await performPostTransferKeepAlive()   // ← 加强保活
            return false   // 文件已被拒绝删除，返回 false 让调用方跳过原子替换，避免误删同名旧文件
        }

        // ────────────────────────────────────────────────────────────────
        //          第二步：检查扩展名（白名单过滤）
        // ────────────────────────────────────────────────────────────────
        let ext = fileURL.pathExtension.lowercased()
        // 相机照片全集（含 RAW / 多帧 mpo 等仅展示格式）：与 USB PTP / MSC / WiFi 点传同一来源（photoExtensions）
        let allowedImageExts = USBImageCaptureImporter.photoExtensions
        // 视频仅 FTP 上传支持（mp4/mov/m4v → LUT 视频导出 + 相册保存）
        let allowedVideoExts: Set<String> = ["mp4", "mov", "m4v"]
        let allowedExts = allowedImageExts.union(allowedVideoExts)

        guard allowedExts.contains(ext) else {
            print("🚫 [FTP] 非主流相机格式，接收完成但将被自动删除: \(fileURL.lastPathComponent) (ext: .\(ext))")
            FailedLogManager.shared.appendGlobal("\(fileURL.lastPathComponent) → 非支持格式，已自动删除")

            // ⚡ 文件还在 .uploading，删除正确路径
            let tempURL = fileURL.appendingPathExtension("uploading")
            FTPTransferResumeStore.shared.abort(finalURL: fileURL, keepPartial: false, reason: "格式不支持拒绝")
            do {
                try FileManager.default.removeItem(at: tempURL)
                print("🗑️ 已自动删除不支持的文件: \(fileURL.lastPathComponent)")
            } catch {
                print("⚠️ 删除不支持的文件失败: \(error.localizedDescription) - \(tempURL.path)")
            }

            await sendResponse(code: 226, message: "Transfer complete")
            pendingCommands.removeAll()
            await cleanupDataConnection(immediate: true)
            
            await performPostTransferKeepAlive()   // ← 加强保活
            return false   // 文件已被拒绝删除，返回 false 让调用方跳过原子替换，避免误删同名旧文件
        }

        // ────────────────────────────────────────────────────────────────
        //                文件大小 ≤ 1GB 且 扩展名通过，继续处理
        // ────────────────────────────────────────────────────────────────
        let isImage = allowedImageExts.contains(ext)
        let isVideo = allowedVideoExts.contains(ext)

        // ────────────────────────────────────────────────────────────────
        //  OpenFtp 落盘语义：图片只归档、视频落盘后交给防抖管线
        //  （与 LutFtp 的 LUT 决策彻底剥离，这里没有任何调色分支）
        // ────────────────────────────────────────────────────────────────
        print("📥 接收完成: \(fileURL.lastPathComponent)（图片:\(isImage) 视频:\(isVideo)），等待原子替换后归档")

        // 清理
        pendingCommands.removeAll()
        await cleanupDataConnection(immediate: true)
        
        // ==========【核心加强】传输完成后的持续保活 ==========
        await performPostTransferKeepAlive()
        // ============================================================
        return true
    }

    private func sendFile(path: String) async {
        setIsTransferring(true)
        defer { setIsTransferring(false) }
        do {            let fileURL = URL(fileURLWithPath: path)
            let fileHandle = try FileHandle(forReadingFrom: fileURL)
            defer { fileHandle.closeFile() }
            
            let stream = AsyncStream<Data> { continuation in
                func sendChunk() {
                    let data = fileHandle.readData(ofLength: 65_536)
                    if !data.isEmpty {
                        continuation.yield(data)
                        sendChunk()
                    } else {
                        continuation.finish()
                    }
                }
                sendChunk()
            }
            
            let startTime = Date()
            for await data in stream {
                guard Date().timeIntervalSince(startTime) < configuration.transferTimeout else {
                    print("❌ 发送文件超时: \(path)")
                    await sendResponse(code: 451, message: "Transfer timed out")
                    return
                }
                await sendData(data)
            }
        } catch {
            print("❌ 发送文件失败: \(error.localizedDescription)")
            await sendResponse(code: 550, message: "Failed to send file")
        }
    }
    
    private func setupPassiveMode(isExtended: Bool = false, sendResponseParam: Bool = true) async {
        let maxRetries = configuration.maxRetries
        let portRange: ClosedRange<UInt16> = 49152...65535  // 优化为动态端口范围，兼容尼康相机
        var availablePort: UInt16?
        for _ in 0..<50 {  // 增加尝试次数
            let port = portRange.randomElement()!
            if await ftpService?.isPortAvailable(port: port) ?? false {
                availablePort = port
                break
            }
            try? await Task.sleep(nanoseconds: 100_000_000)  // 0.1s延迟，避免快速冲突
        }

        guard let port = availablePort else {
            print("❌ [\(Date().timeIntervalSince1970)] 无可用端口 [连接: \(id)]")
            if sendResponseParam {
                await self.sendResponse(code: 550, message: "No available ports")
            }
            await processPendingCommands()
            return
        }

        for attempt in 0..<maxRetries {
            let startTime = Date()
            print("📡 [\(Date().timeIntervalSince1970)] 被动模式，第 \(attempt + 1)/\(maxRetries) 次，端口: \(port) [连接: \(id)] (扩展模式: \(isExtended))")

            await cleanupDataConnection(immediate: true)

            guard let ip = ftpService?.serverAddress else {
                print("❌ [\(Date().timeIntervalSince1970)] 无有效服务器 IP [连接: \(id)]")
                if sendResponseParam {
                    await self.sendResponse(code: 550, message: "No valid server IP")
                }
                await processPendingCommands()
                return
            }

            do {
                let parameters = NWParameters.tcp
                parameters.allowLocalEndpointReuse = true
                guard let nwPort = NWEndpoint.Port(rawValue: port) else {
                    print("❌ [\(Date().timeIntervalSince1970)] 无效端口: \(port) [连接: \(id)]")
                    if sendResponseParam {
                        await self.sendResponse(code: 550, message: "Invalid port")
                    }
                    await processPendingCommands()
                    return
                }
                dataListener = try NWListener(using: parameters, on: nwPort)

                let stateStream = AsyncStream<NWListener.State> { continuation in
                    dataListener?.stateUpdateHandler = { state in
                        continuation.yield(state)
                    }
                }

                dataListener?.newConnectionHandler = { [weak self] newConnection in
                    Task { await self?.handleDataConnection(newConnection) }
                }

                dataListener?.start(queue: queue)
                print("📡 [\(Date().timeIntervalSince1970)] 创建被动模式监听器，端口: \(port) [连接: \(id)]")

                for await state in stateStream {
                    let elapsed = Date().timeIntervalSince(startTime)
                    switch state {
                    case .ready:
                        if sendResponseParam {
                            let response: String
                            if isExtended {
                                response = "Entering Extended Passive Mode (|||\(port)|)"
                                await self.sendResponse(code: 229, message: response)
                            } else {
                                let ipParts = ip.split(separator: ".").map { String($0) }
                                let p1 = port / 256
                                let p2 = port % 256
                                response = "Entering Passive Mode (\(ipParts.joined(separator: ",")),\(p1),\(p2))"
                                await self.sendResponse(code: 227, message: response)
                            }
                        }
                        print("📡 [\(Date().timeIntervalSince1970)] 被动模式启动，端口: \(port)，耗时: \(String(format: "%.3f", elapsed))s [连接: \(id)]")
                        await processPendingCommands()
                        return
                    case .failed(let error):
                        print("❌ [\(Date().timeIntervalSince1970)] 被动模式失败: \(error.localizedDescription) (code: \(error._code)) [连接: \(id)]")
                        throw error
                    case .cancelled:
                        print("🧹 [\(Date().timeIntervalSince1970)] 被动模式取消 [连接: \(id)]")
                        throw NSError(domain: "", code: -1, userInfo: [NSLocalizedDescriptionKey: "Cancelled"])
                    default:
                        continue
                    }
                }
            } catch {
                print("❌ [\(Date().timeIntervalSince1970)] 初始化被动模式失败: \(error.localizedDescription) [连接: \(id)]")
                if attempt < maxRetries - 1 {
                    let delay = 1.0 // 固定1s延迟，减少等待
                    print("⏳ [\(Date().timeIntervalSince1970)] 等待 \(delay)s 后重试 [连接: \(id)]")
                    try? await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000))
                    continue
                } else {
                    if sendResponseParam {
                        await self.sendResponse(code: 550, message: "Unable to enter passive mode")
                    }
                    await cleanupDataConnection(immediate: true)
                    await processPendingCommands()
                    return
                }
            }
        }
    }
    
    private func setupDataConnection() async {
        if isPassiveMode {
            // 现有被动模式逻辑
            if dataListener == nil || dataListener?.state == .cancelled || dataListener?.state.isFailed == true {
                await setupPassiveMode()
            }
        } else {
            // 主动模式逻辑
            guard let endpoint = clientDataEndpoint else {
                print("❌ [\(Date().timeIntervalSince1970)] 无客户端数据端点")
                await sendResponse(code: 425, message: "Cannot open data connection")
                return
            }
            for attempt in 1...3 {
                print("📡 [\(Date().timeIntervalSince1970)] 主动模式连接尝试 \(attempt)/3: \(endpoint)")
                let newConnection = NWConnection(to: endpoint, using: .tcp)
                await handleDataConnection(newConnection)
                if dataConnection?.state == .ready {
                    print("✅ [\(Date().timeIntervalSince1970)] 主动模式连接成功: \(endpoint)")
                    break
                }
                if attempt < 3 {
                    print("⚠️ [\(Date().timeIntervalSince1970)] 主动模式连接失败，重试 \(attempt + 1)/3")
                    try? await Task.sleep(nanoseconds: 1_000_000_000) // 1秒延迟
                } else {
                    print("❌ [\(Date().timeIntervalSince1970)] 主动模式连接失败，达到最大重试次数")
                    await sendResponse(code: 425, message: "Cannot open data connection after retries")
                }
            }
        }
    }

    private func handleDataConnection(_ newConnection: NWConnection) async {
        let startTime = Date()
        print("📡 [\(Date().timeIntervalSince1970)] 新数据连接: \(newConnection.endpoint)")
        
        let timeoutWorkItem = DispatchWorkItem { [weak self] in
            Task {
                print("❌ [\(Date().timeIntervalSince1970)] 数据连接超时: \(newConnection.endpoint)")
                await self?.sendResponse(code: 425, message: "Data connection timed out")
                await self?.cleanupDataConnection(immediate: true)
                await self?.processPendingCommands()
            }
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + configuration.dataConnectionTimeout, execute: timeoutWorkItem)
        
        let stateStream = AsyncStream<NWConnection.State> { continuation in
            newConnection.stateUpdateHandler = { state in
                continuation.yield(state)
            }
        }
        
        if newConnection.state != .cancelled {
            newConnection.start(queue: queue)
        } else {
            print("❌ [\(Date().timeIntervalSince1970)] 数据连接已取消: \(newConnection.endpoint)")
            timeoutWorkItem.cancel()
            await cleanupDataConnection(immediate: true)
            await processPendingCommands()
            return
        }
        
        for await state in stateStream {
            let elapsed = Date().timeIntervalSince(startTime)
            switch state {
            case .ready:
                print("✅ [\(Date().timeIntervalSince1970)] 数据连接就绪: \(newConnection.endpoint)，耗时: \(String(format: "%.3f", elapsed))s")
                timeoutWorkItem.cancel()
                dataConnection = newConnection
                await processPendingCommands()
                return
            case .failed(let error):
                print("❌ [\(Date().timeIntervalSince1970)] 数据连接失败: \(error.localizedDescription)")
                timeoutWorkItem.cancel()
                await sendResponse(code: 425, message: "Cannot open data connection")
                await cleanupDataConnection(immediate: true)
                await processPendingCommands()
                return
            case .cancelled:
                print("🧹 [\(Date().timeIntervalSince1970)] 数据连接取消")
                timeoutWorkItem.cancel()
                dataConnection = nil
                await cleanupDataConnection(immediate: true)
                await processPendingCommands()
                return
            default:
                continue
            }
        }
    }

    private func processPendingCommands() async {
        guard !pendingCommands.isEmpty else {
            print("📡 [\(Date().timeIntervalSince1970)] 命令队列为空")
            return
        }
        
        if pendingCommands.count > 10 {
            print("⚠️ [\(Date().timeIntervalSince1970)] 命令队列超限: \(pendingCommands.count)")
            await MainActor.run {
                ToastManager.shared.showToast(message: "命令队列过长，请稍后重试")
            }
            pendingCommands.removeAll()
            await cleanupDataConnection(immediate: true)
            return
        }
        
        let commands = pendingCommands
        pendingCommands.removeAll()
        
        for (cmd, arg) in commands {
            if (cmd == "STOR" || cmd == "RETR" || cmd == "LIST") && dataConnection?.state != .ready {
                print("⚠️ [\(Date().timeIntervalSince1970)] 数据连接不可用 (\(cmd))，重新队列")
                pendingCommands.append((cmd, arg))
                if dataListener == nil || dataListener?.state == .cancelled || dataListener?.state.isFailed == true {
                    print("📡 [\(Date().timeIntervalSince1970)] 启动被动模式")
                    await setupPassiveMode()
                    break
                }
            } else {
                await processCommand(cmd: cmd, arg: arg)
            }
        }
    }

    private func cleanupDataConnection(immediate: Bool) async {
        if let conn = dataConnection {
            print("🧹 [\(Date().timeIntervalSince1970)] 清理数据连接: \(conn.endpoint)")
            conn.stateUpdateHandler = nil
            conn.cancel()
            dataConnection = nil
        }
        
        if isPassiveMode, let listener = dataListener {
            print("🧹 [\(Date().timeIntervalSince1970)] 清理数据监听器")
            listener.stateUpdateHandler = nil
            listener.newConnectionHandler = nil
            listener.cancel()
            dataListener = nil
        }
        
        clientDataEndpoint = nil
        
        if immediate {
            pendingCommands.removeAll()
        } else {
            await processPendingCommands()
        }
        
        // 【重要】智能延迟移除：避免与新连接冲突
        if immediate {
            Task {
                try? await Task.sleep(nanoseconds: 12_000_000_000)   // 12秒延迟
                
                // 增加保护：只有连接确实不活跃了才移除
                if self.connection.state != .ready {
                    await ftpService?.connectionManager.remove(self.id)
                    await ftpService?.checkActiveClients()
                    print("🧹 [\(Date().timeIntervalSince1970)] 延迟移除控制连接完成: \(self.id)")
                } else {
                    print("🛡️ [\(Date().timeIntervalSince1970)] 连接仍处于 ready 状态，取消本次延迟移除: \(self.id)")
                }
            }
        } else {
            await ftpService?.checkActiveClients()
        }
    }

    fileprivate func sendResponse(code: Int, message: String) async {
        let response = "\(code) \(message)\r\n"
        guard let data = response.data(using: .utf8) else { return }
        
        connection.send(content: data, completion: .contentProcessed { [weak self] error in
            if let error = error {
                print("❌ 发送响应失败: \(error.localizedDescription)")
            } else {
                print("✅ 发送响应: \(code) \(message.prefix(50))...")
                // 重要：每次成功发送响应都更新活跃时间戳
                self?.lastActivity = Date()
            }
        })
    }
}

// FTP 服务
final class FTPService: ObservableObject {
    private var clientCheckTimer: Timer?
    private var globalHeartbeatTimer: Timer?  // 新增：全局心跳定时器
    
    // MARK: - 回调
    var onFileReceived: ((URL) -> Void)?
    // 2026-10-27：增加 sourceURL 参数——主预览区左滑需要定位"原图所在目录"，必须知道当前图对应哪个文件
    var onImageProcessed: ((_ original: UIImage, _ processed: UIImage, _ metadata: [String: Any]?, _ sourceURL: URL?) -> Void)?
    var onUploadProgress: ((Double, String) -> Void)?

    // MARK: - 公开状态
    @Published private(set) var isRunning = false
    @Published private(set) var serverAddress: String?
    /// 用户手动点了「停止服务」：网络变化时不再自动拉起，直到用户自己点「开始服务」
    @Published private(set) var userStoppedByUser = false

    // 1. 最终保存到相册/磁盘的 LUT 视频（UI 播放时使用）
    @Published private(set) var lastSavedLUTVideoURL: URL?
    
    // 2. 仅用于实时预览的临时 LUT 视频（可选，关闭生成时会被清空）
    @Published private(set) var lastProcessedLUTVideoURL: URL?
    
    // 3. 最近一次处理（任何类型）的文件路径（保持原有功能）
    @Published private(set) var lastProcessedFilePath: URL?
    // ── 新增：是否有活跃的客户端连接 ──
    @Published var hasActiveClients: Bool = false

    /// 最近一次「开始服务」失败的原因（面向用户的中文说明，nil = 无错误）。
    /// 端口被别的 App 占用、端口被系统保留这类失败不是 bug，但必须让用户看懂为什么起不来。
    @Published var lastStartFailure: String? = nil
    
    // MARK: - 内部状态
    var isOperationInProgress = false
    public lazy var networkMonitor: NetworkMonitor = NetworkMonitor(ftpService: self)
    private var listener: NWListener?
    fileprivate let connectionManager = ConnectionManager()
    private var configuration: FTPConfiguration
    private let queue: DispatchQueue
    private var cancellables: Set<AnyCancellable> = []
    private var cleanupTimer: Timer?
    
    // 27.56.118：锁屏实时活动需要拿到 App 里正在使用的这个实例（不支持多实例共享计数）
    static weak var current: FTPService?

    // 27.56.118：本次运行期间已接收的照片张数（FTP 推图没有总数，只能报已收数量）
    @Published private(set) var receivedFileCount = 0

    // 27.58.57：当前正在接收的文件名 / 已收字节（MB）/ 单文件进度，供灵动岛显示
    @Published private(set) var activeTransferName: String = ""
    @Published private(set) var activeTransferBytes: Double = 0
    @Published private(set) var activeTransferProgress: Double? = nil

    func noteActiveTransfer(name: String, bytesMB: Double, progress: Double?) {
        if Thread.isMainThread {
            activeTransferName = name
            activeTransferBytes = bytesMB
            activeTransferProgress = progress
        } else {
            DispatchQueue.main.async {
                self.activeTransferName = name
                self.activeTransferBytes = bytesMB
                self.activeTransferProgress = progress
            }
        }
    }

    private func clearActiveTransferInfo() {
        if Thread.isMainThread {
            activeTransferName = ""
            activeTransferBytes = 0
            activeTransferProgress = nil
        } else {
            DispatchQueue.main.async {
                self.activeTransferName = ""
                self.activeTransferBytes = 0
                self.activeTransferProgress = nil
            }
        }
    }

    /// 27.58.60：最近一次接收成功的文件名（灵动岛完成后要显示它）
    @Published private(set) var lastReceivedFileName: String = ""

    /// 收到一张原图（由 FTP 接收流程在主线程调用）
    func noteReceivedFile(name: String = "") {
        receivedFileCount += 1
        if !name.isEmpty {
            lastReceivedFileName = name
        }
    }

    // 活跃传输计数（正在接收/发送数据的连接数）。用于"传输优先"：传输进行中暂停 LUT 导出，避免转码抢 CPU 拖慢接收
    @Published private(set) var activeTransferCount = 0
    var isTransferringActive: Bool { activeTransferCount > 0 }
    
    func transferActivityChanged(isActive: Bool) {
        DispatchQueue.main.async {
            self.activeTransferCount = max(0, self.activeTransferCount + (isActive ? 1 : -1))
            if self.activeTransferCount == 0 {
                self.clearActiveTransferInfo()
            }
            self.applyKeepAwakeIfNeeded()
        }
    }

    // MARK: - 保持屏幕常亮（27.65.66 新增）
    /// 有客户端连着或正在传文件时，禁止自动锁屏/息屏。
    ///
    /// 起因（实测）：FTP 服务开着时把 App 切后台或锁屏，iOS 会挂起进程；此时监听 socket
    /// 仍在（电脑端 TCP 能连上），但应用层没人发 220 问候语，客户端就卡在"已连接、零字节"
    /// 状态干等，用户看到的是"FTP 连上了却不动"。锁屏是最常见的触发路径。
    /// 所以只要服务器在跑，就不让屏幕自动熄灭——把它当成"正在提供服务"的显式状态，
    /// 用户随时可以点「停止服务」结束（停服时立刻恢复系统默认，不会留下常亮）。
    private func applyKeepAwakeIfNeeded() {
        DispatchQueue.main.async {
            let shouldKeepAwake = self.isRunning
            guard UIApplication.shared.isIdleTimerDisabled != shouldKeepAwake else { return }
            UIApplication.shared.isIdleTimerDisabled = shouldKeepAwake
            print("💡 FTP 屏幕常亮 = \(shouldKeepAwake)（连接:\(self.hasActiveClients) 传输:\(self.activeTransferCount)）")
        }
    }

    /// 收尾统一复位：停服/被系统回收时绝不能把"常亮"留给用户
    private func resetKeepAwake() {
        DispatchQueue.main.async {
            if UIApplication.shared.isIdleTimerDisabled {
                UIApplication.shared.isIdleTimerDisabled = false
                print("💡 FTP 屏幕常亮已复位")
            }
        }
    }
    
    // 后台时间片统一交给 TransferBackgroundKeeper 管理（按传输粒度申请/归还），
    // 避免旧的单例 backgroundTaskID 在回前台忘记 end、被系统判定超时后直接杀 App
    // startServer 单飞互斥锁（防止并发启动导致端口双绑定/引用泄漏）
    private let serverStartLock = NSLock()
    
    // MARK: - 新增：自监控定时器 & 连续失败计数
    private var monitorTimer: Timer?
    private var consecutiveFailCount = 0
    /// 27.65.66：监听器处于 .waiting（网络切换/端口暂不可用）时的连续计数。
    /// .waiting 时系统会自己重试，此时若照着「不等于 .ready 就重启」去拆监听，
    /// 就会人为制造 2~3 秒的「Connection refused」空窗——这正是间歇性拒绝连接的第二个来源。
    private var monitorWaitingTicks = 0

    /// 27.65.66：进后台时 BGM 在播（audio 保活）就不立刻断连；这里记「本轮后台是否已经清过连接」。
    private var didClearBackgroundConnections = false
    /// 27.65.66：后台里 BGM 停掉的连续巡检次数（2 秒一次）。切歌/来电抢占会短暂停一下，
    /// 连续 3 次（约 6 秒）确实没在放，才补发 421 —— 避免一暂停就把电脑端踢下线。
    private var backgroundIdleTicks = 0
    private let maxConsecutiveFailsBeforeRestart = 3   // 连续失败3次（约6秒）才重启，防误杀
    
    /// 最终保存的 LUT 视频（保存到相册后调用）
    func setLastSavedLUTVideoURL(_ url: URL?) {
        lastSavedLUTVideoURL = url
        // 如果没有保存 LUT，同步清理预览缓存
        if url == nil {
            lastProcessedLUTVideoURL = nil
        }
    }
    
    /// 仅用于实时预览的临时 LUT 视频（LUTProcessor 渲染完成后调用）
    func setLastProcessedLUTVideoURL(_ url: URL?) {
        lastProcessedLUTVideoURL = url
    }

    /// 任意文件处理完成后的统一路径（保持原有逻辑）
    func setLastProcessedFilePath(_ url: URL?) {
        lastProcessedFilePath = url
        
        // 如果是普通文件（非视频），清理 LUT 相关缓存，防止误用
        if let url = url,
           !["mp4", "mov"].contains(url.pathExtension.lowercased()) {
            lastProcessedLUTVideoURL = nil
            lastSavedLUTVideoURL = nil
        }
    }
    
    init(configuration: FTPConfiguration = .default) {
        self.configuration = configuration
        self.queue = DispatchQueue(label: configuration.queueLabel, attributes: .concurrent)
        
        do {
            try FileManager.default.createDirectory(
                at: configuration.baseDirectory,
                withIntermediateDirectories: true
            )
        } catch {
            print("⚠️ 创建 FTP 目录失败: \(error.localizedDescription)")
        }

        // 27.56.118：登记当前实例，供锁屏实时活动读取接收计数
        FTPService.current = self
        
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(handleAppStateChange),
            name: UIApplication.willEnterForegroundNotification,
            object: nil
        )
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(handleAppStateChange),
            name: UIApplication.didEnterBackgroundNotification,
            object: nil
        )
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(handleFTPSettingsUpdate),
            name: .ftpSettingsUpdated,
            object: nil
        )
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(handleWatermarkSettingsUpdate),
            name: .watermarkSettingsUpdated,
            object: nil
        )
        // 27.58.57：灵动岛 / 锁屏实时活动点击 → 回 App 续传
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(handleFTPResumeRequest),
            name: .ftpResumeRequested,
            object: nil
        )

        // 27.58.57：冷启动时从灵动岛点进来，onOpenURL 可能早于本类初始化 →
        // 这里把暂存的"续传意图"补消费一次，否则点了卡片只会打开 App 不会重连
        if FTPResumeIntent.pending {
            FTPResumeIntent.pending = false
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) { [weak self] in
                guard let self else { return }
                self.handleFTPResumeRequest()
            }
        }
    }
    
    deinit {
        NotificationCenter.default.removeObserver(self, name: UIApplication.willEnterForegroundNotification, object: nil)
        NotificationCenter.default.removeObserver(self, name: UIApplication.didEnterBackgroundNotification, object: nil)
        NotificationCenter.default.removeObserver(self, name: .ftpSettingsUpdated, object: nil)
        NotificationCenter.default.removeObserver(self, name: .watermarkSettingsUpdated, object: nil)
        NotificationCenter.default.removeObserver(self, name: .ftpResumeRequested, object: nil)
        // 兜底：服务销毁时把还在跑的后台时间片全部归还
        TransferBackgroundKeeper.shared.endAll()
        // 27.65.66：兜底复位"屏幕常亮"，避免实例销毁后把常亮状态留给用户（deinit 不能捕获 self）
        DispatchQueue.main.async {
            if UIApplication.shared.isIdleTimerDisabled {
                UIApplication.shared.isIdleTimerDisabled = false
            }
        }
        cleanupTimer?.invalidate()
        globalHeartbeatTimer?.invalidate()  // 添加这行
        stopServiceMonitor()
        stopServerWithTimeout()
        print("🧹 FTPService 已销毁")
    }
    
    // 在 FTPService 类中添加全局心跳检测方法
    private func startGlobalHeartbeat() {
        globalHeartbeatTimer?.invalidate()
        globalHeartbeatTimer = Timer.scheduledTimer(withTimeInterval: 15.0, repeats: true) { [weak self] _ in
            guard let self = self else { return }
            Task {
                // 获取所有活跃的连接（ready 状态）
                let handlers = await self.connectionManager.filter { handler in
                    handler.connection.state == .ready
                }
                
                // 按连接建立时间排序，取第一个（最早连接的）
                let sortedHandlers = handlers.sorted { $0.id.uuidString < $1.id.uuidString }
                
                // 27.58.65：不再主动发 NOOP。FTP 控制通道只能「收到命令再回」，主动插 200
                // 会让客户端把这条当成自己命令的应答，导致循环上传错位卡顿。
                // 这里只做只读巡检：连接若已不是 ready 就摘掉，不写任何响应。
                if let firstHandler = sortedHandlers.first,
                   firstHandler.connection.state != .ready {
                    print("🩺 [\(Date().timeIntervalSince1970)] 心跳巡检发现连接已断开: \(firstHandler.id)")
                    await self.connectionManager.remove(firstHandler.id)
                }
            }
        }
        
        if let timer = globalHeartbeatTimer {
            RunLoop.main.add(timer, forMode: .common)
        }
    }
    
    // MARK: - 新增：每2秒检测服务是否停止，若停止则自动重启
    // MARK: - 后台保活复查（27.65.66）
    /// 进后台时若 BGM 在播（audio 后台保活），FTP 控制连接会被保留，电脑端可以继续挂着用。
    /// 但 BGM 一旦真的停下、又没有传输在跑，进程很快就会挂起，连接就变成「端口通、没人应答」
    /// 的假活状态。这里每 2 秒复查一次：连续 3 次（约 6 秒）确认没在放歌，才补发 421 主动断开，
    /// 让电脑端立刻拿到明确失败并重连，而不是静默等到超时。
    private func reevaluateBackgroundConnectionsIfNeeded() async {
        guard !didClearBackgroundConnections else { return }
        let inBackground = await MainActor.run { UIApplication.shared.applicationState == .background }
        guard inBackground else { return }
        guard activeTransferCount == 0 else {
            backgroundIdleTicks = 0
            return
        }
        if AudioManager.shared.isActivelyPlayingInBackground {
            backgroundIdleTicks = 0
            return
        }
        backgroundIdleTicks += 1
        guard backgroundIdleTicks >= 3 else { return }
        backgroundIdleTicks = 0
        didClearBackgroundConnections = true
        let handlers = await connectionManager.filter { _ in true }
        guard !handlers.isEmpty else { return }
        print("📴 [\(Date().timeIntervalSince1970)] 后台 BGM 已停且无传输：断开 \(handlers.count) 个空闲控制连接")
        for handler in handlers {
            await handler.sendResponse(code: 421, message: "Service closing, app moved to background")
            try? await Task.sleep(nanoseconds: 180_000_000)
            handler.cancel()
        }
        await MainActor.run { self.hasActiveClients = false }
    }

    private func startServiceMonitor() {
        stopServiceMonitor()  // 防止重复创建
        
        monitorTimer = Timer.scheduledTimer(withTimeInterval: 2.0, repeats: true) { [weak self] _ in
            guard let self else { return }
            
            // 27.65.66：后台保活复查（BGM 停了才补发 421，详见 reevaluateBackgroundConnectionsIfNeeded）
            Task { await self.reevaluateBackgroundConnectionsIfNeeded() }
            
            // 判断服务是否“真正停止”的核心条件
            // 27.65.66：.waiting 不算「停止」——系统自己会重试绑定，贸然重启反而拆掉端口
            let state = self.listener?.state
            let isWaiting: Bool = {
                guard let state else { return false }
                if case .waiting = state { return true }
                return false
            }()
            let isReallyStopped = !self.isRunning ||
                                  self.listener == nil ||
                                  (state != .ready && !isWaiting)
            
            if isReallyStopped {
                self.consecutiveFailCount += 1
                print("⚠️ FTP 服务异常检测，第 \(self.consecutiveFailCount) 次  [\(Date().timeIntervalSince1970)]")
                
                if self.consecutiveFailCount >= self.maxConsecutiveFailsBeforeRestart {
                    print("‼️ 连续 \(self.maxConsecutiveFailsBeforeRestart) 次检测到服务停止 → 自动尝试重启")
                    self.consecutiveFailCount = 0
                    
                    Task { @MainActor in
                        // 可选：在这里显示用户提示
                        // ToastManager.shared.showToast(message: "FTP服务异常，已自动重启", duration: 2.5)
                        
                        await self.stopServerWithTimeout()
                        try? await Task.sleep(nanoseconds: 800_000_000) // 短暂冷却，避免快速循环重启
                        await self.startServer()
                    }
                }
            } else if isWaiting {
                // 27.65.66：.waiting 交给系统自愈，超过 30 秒（15 次）还不 ready 才重建监听
                self.consecutiveFailCount = 0
                self.monitorWaitingTicks += 1
                if self.monitorWaitingTicks == 1 || self.monitorWaitingTicks % 5 == 0 {
                    print("⏳ FTP 监听 waiting（第 \(self.monitorWaitingTicks) 次）：保留端口等系统自愈")
                }
                if self.monitorWaitingTicks >= 15 {
                    self.monitorWaitingTicks = 0
                    print("‼️ FTP 监听 waiting 超过 30 秒 → 重建监听")
                    Task { @MainActor in
                        await self.stopServerWithTimeout()
                        try? await Task.sleep(nanoseconds: 800_000_000)
                        await self.startServer()
                    }
                }
            } else {
                // 服务正常，重置失败计数
                if self.consecutiveFailCount > 0 {
                    print("FTP 服务恢复正常，连续异常计数清零")
                }
                self.consecutiveFailCount = 0
                self.monitorWaitingTicks = 0
            }
        }
        
        // 确保定时器在后台也能运行一段时间
        if let timer = monitorTimer {
            RunLoop.main.add(timer, forMode: .common)
        }
    }
    
    // 强制重置方法，用于传输完成后重置状态
    func forceCheckAndCleanup() async {
        let handlers = await connectionManager.filter { _ in true }
        
        // 27.58.65：清理时绝不主动发 200；只摘掉已断开的连接
        for handler in handlers where handler.connection.state != .ready {
            print("🩺 清理已断开的控制连接 \(handler.id)")
            await connectionManager.remove(handler.id)
        }
        
        try? await Task.sleep(nanoseconds: 1_500_000_000)
        await checkActiveClients()
    }
    
    private func stopServiceMonitor() {
        monitorTimer?.invalidate()
        monitorTimer = nil
        clientCheckTimer?.invalidate()
        clientCheckTimer = nil
        globalHeartbeatTimer?.invalidate()  // 添加这行
        globalHeartbeatTimer = nil
        consecutiveFailCount = 0
        monitorWaitingTicks = 0
        print("🧹 FTP 自监控定时器已停止")
    }
    
    /// 前台应用策略标记：进后台已经主动停服，回前台需要恢复
    private var suspendedByBackground = false

    @objc private func handleAppStateChange(_ notification: Notification) {
        if notification.name == UIApplication.didEnterBackgroundNotification {
            guard isRunning || isOperationInProgress else {
                print("ℹ️ 进入后台：服务本就未运行，无需处理")
                return
            }
            // OpenFtp 是纯前台应用：iOS 一旦挂起进程，端口还在但没人应答，
            // 客户端会卡在「已连接、零字节」干等。这里干脆立刻真停服、关监听、回 421，
            // 让相机/电脑马上拿到明确失败去重试，而不是被假绿误导。
            print("📴 进入后台：按前台应用策略立即停服")
            suspendedByBackground = true
            FTPTransferResumeStore.shared.flushNow()
            TransferBackgroundKeeper.shared.endAll()
            suspendServing()
        } else if notification.name == UIApplication.willEnterForegroundNotification {
            // 回前台立即归还所有后台时间片，避免系统因"后台任务超时未结束"终止 App
            TransferBackgroundKeeper.shared.endAll()
            // iOS 会在进后台时清掉 isIdleTimerDisabled，回前台必须重新置位
            applyKeepAwakeIfNeeded()
            print("🚀 App 进入前台，检查 FTP 服务器状态")
            didClearBackgroundConnections = false
            backgroundIdleTicks = 0
            FTPTransferResumeStore.shared.purgeStale()
            let resumable = FTPTransferResumeStore.shared.pendingCount()
            if resumable > 0 {
                print("♻️ 前台恢复：发现 \(resumable) 个可续传的半截文件，等待客户端重连 REST 续传")
            }
            let needResume = suspendedByBackground
            suspendedByBackground = false
            Task { [weak self] in
                guard let self else { return }
                // 后台那次停服可能还没收尾，先等它彻底停下来，避免 startServer 撞上 isOperationInProgress 直接返回
                for _ in 0..<15 {
                    if !self.isOperationInProgress { break }
                    try? await Task.sleep(nanoseconds: 200_000_000)
                }
                if self.isOperationInProgress { return }
                if !self.isRunning {
                    await self.startServer()
                } else {
                    // 兜底：listener 状态可能是"假绿"，真实连一次端口确认
                    let alive = await self.isServerActuallyAlive()
                    if !alive {
                        print("⚠️ [\(Date().timeIntervalSince1970)] 前台恢复：检测到 FTP 服务已失效（按钮假绿），强制重启")
                        await self.forceCleanup()
                        try? await Task.sleep(nanoseconds: 500_000_000)
                        await self.startServer()
                    }
                }
                if needResume {
                    await MainActor.run {
                        ToastManager.shared.showToast(message: "已回到前台，FTP 服务已恢复")
                    }
                }
            }
        }
    }

    /// 立即停服：先给每个控制连接回 421（让相机/电脑马上重试而不是死等），再关监听、释放端口
    private func suspendServing() {
        Task { [weak self] in
            guard let self else { return }
            let handlers = await self.connectionManager.filter { _ in true }
            for handler in handlers {
                await handler.sendResponse(code: 421, message: "Service closing, app moved to background")
                // sendResponse 是投递即返回，立刻 cancel 会把没写进内核的 421 吞掉
                try? await Task.sleep(nanoseconds: 120_000_000)
                handler.cancel()
            }
            await MainActor.run {
                self.hasActiveClients = false
                self.didClearBackgroundConnections = true
                self.stopServerWithTimeout()
            }
        }
    }

    // 27.58.57：灵动岛 / 锁屏卡片点击 → 回 App 续传（等价于一次"回前台自检"）
    @objc private func handleFTPResumeRequest() {
        FTPResumeIntent.pending = false
        print("♻️ [续传] 收到续传请求，检查服务并恢复")
        FTPTransferResumeStore.shared.purgeStale()
        Task {
            if !self.isRunning && !self.isOperationInProgress {
                await self.startServer()
            } else if !self.isOperationInProgress {
                let alive = await self.isServerActuallyAlive()
                if !alive {
                    print("⚠️ [续传] 服务已失效，强制重启")
                    await self.forceCleanup()
                    try? await Task.sleep(nanoseconds: 500_000_000)
                    await self.startServer()
                }
            }
            let resumable = FTPTransferResumeStore.shared.pendingCount()
            print("♻️ [续传] 恢复完成，可续传文件 \(resumable) 个")
        }
    }

    // MARK: - 服务健康探测（解决"按钮还绿但服务已死"）
    // 后台挂起/被杀后，listener 的 state 可能仍是 .ready 且 startServiceMonitor 也检测不到，
    // 用本地 TCP 自连（127.0.0.1:port）确认服务是否真的还能接受连接。
    private func isServerActuallyAlive() async -> Bool {
        guard let listener = listener, listener.state == .ready else {
            print("🔍 [\(Date().timeIntervalSince1970)] 服务探测：listener 不存在或未就绪 → 已死")
            return false
        }
        // 注意：startServer 端口被占时会随机换端口，实际监听口是 listener.port，
        // 必须探测真实端口，否则会连到别的进程误判存活
        let probePort = listener.port?.rawValue ?? configuration.initialPort
        guard let port = NWEndpoint.Port(rawValue: probePort) else {
            return false
        }
        let probe = NWConnection(host: .init("127.0.0.1"), port: port, using: .tcp)
        let lock = NSLock()
        var resumed = false
        let alive = await withCheckedContinuation { (cont: CheckedContinuation<Bool, Never>) in
            func finish(_ value: Bool) {
                lock.lock()
                if !resumed {
                    resumed = true
                    lock.unlock()
                    cont.resume(returning: value)
                } else {
                    lock.unlock()
                }
            }
            probe.stateUpdateHandler = { state in
                switch state {
                case .ready:
                    // 27.65.66 关键修正：TCP 能连上**不等于**服务活着。
                    // App 被挂起（锁屏/切后台）时，内核仍会替监听 socket 完成三次握手，
                    // 但应用层没人跑，永远不会发 220 问候语——这正是"电脑端连上了却一直
                    // 干等"的根因。所以必须真正读到 220 才判定存活。
                    probe.receive(minimumIncompleteLength: 1, maximumLength: 128) { data, _, _, _ in
                        if let data, let text = String(data: data, encoding: .utf8),
                           text.hasPrefix("220") {
                            finish(true)
                        } else {
                            finish(false)
                        }
                    }
                case .failed, .cancelled:
                    finish(false)
                default: break
                }
            }
            probe.start(queue: queue)
            // 2.5 秒超时（含等 220 的时间），超时视为服务不可用
            DispatchQueue.main.asyncAfter(deadline: .now() + 2.5) {
                finish(false)
                probe.cancel()
            }
        }
        probe.cancel()
        print("🔍 [\(Date().timeIntervalSince1970)] 服务探测结果：\(alive ? "存活 ✅" : "已死 ❌")")
        return alive
    }
    
    @objc private func handleFTPSettingsUpdate() {
        Task { await updateFTPConfiguration() }
    }
    
    @objc private func handleWatermarkSettingsUpdate() {
        print("ℹ️ 水印设置更新，自定义水印: \(UserDefaults.standard.isCustomWatermarkEnabled), 时间戳水印: \(UserDefaults.standard.isWatermarkIncludeDateTime)")
    }
    
    private func updateFTPConfiguration() async {
        guard !isOperationInProgress else {
            print("📡 [\(Date().timeIntervalSince1970)] 操作进行中，跳过 FTP 配置更新")
            return
        }
        print("🔄 [\(Date().timeIntervalSince1970)] 检测到 FTP 设置更新，重新加载配置")
        let timeoutTask = Task { try await Task.sleep(nanoseconds: 10_000_000_000) } // 10秒超时
        async let stop = stopServerWithTimeout()
        _ = await timeoutTask.result
        await stop
        configuration = .default
        await startServer()
    }
    
    private func handleListenerState(_ state: NWListener.State, ip: String, port: UInt16, attempt: Int) async {
        await MainActor.run {
            switch state {
            case .ready:
                self.isRunning = true
                self.serverAddress = ip
                self.isOperationInProgress = false
                self.lastStartFailure = nil          // 起来了就把上次的失败原因收掉
                print("✅ FTP 服务器启动: \(ip):\(port)")
                // 服务器成功启动 → 开启自监控
                self.startServiceMonitor()
                // 27.65.66：服务在跑就不让屏幕自动熄灭（锁屏 → 进程挂起 → 电脑端连上但无响应）
                self.applyKeepAwakeIfNeeded()
                
            case .failed(let error):
                self.isRunning = false
                self.listener = nil
                self.isOperationInProgress = false
                print("❌ FTP 服务器启动失败: \(error.localizedDescription)")
                let desc = error.localizedDescription
                if desc.contains("Address already in use") {
                    self.lastStartFailure = "端口 \(port) 已被占用，监听器无法绑定。\n请让占用该端口的应用停服，或在「修改用户名密码」里换一个端口。"
                } else if desc.localizedCaseInsensitiveContains("permission") {
                    self.lastStartFailure = "端口 \(port) 无权限绑定（系统保留端口或权限限制）。\n请改用 1024–65535 之间的端口，推荐 2121。"
                } else {
                    self.lastStartFailure = "服务启动失败：\(desc)\n可尝试点「开始服务」重试，或换一个端口。"
                }
                ToastManager.shared.showToast(message: desc.contains("Address already in use") ? "端口 \(port) 已被占用" : "无法开始服务：\(desc)")
                if attempt >= self.configuration.maxRetries {
                    print("❌ 最大重试次数: \(self.configuration.maxRetries)")
                    ToastManager.shared.showToast(message: "联机服务启动失败：重试上限")
                }
                
            case .cancelled:
                self.isRunning = false
                self.listener = nil
                self.isOperationInProgress = false
                print("🛑 FTP 服务器取消")
                ToastManager.shared.showToast(message: "联机服务已取消")
                
            default:
                break
            }
        }
    }
    
    func updateServerAddress(isLocalNetworkReady: Bool) {
        DispatchQueue.main.async {
            if isLocalNetworkReady, let ipAddress = self.networkMonitor.ipAddress {
                self.serverAddress = ipAddress
            } else if !isLocalNetworkReady {
                self.serverAddress = nil
                print("⚠️ [\(Date().timeIntervalSince1970)] 无效 IP，局域网就绪: \(isLocalNetworkReady)")
            } else if let old = self.serverAddress, !old.hasPrefix("172.20.10.") {
                // 网络仍连接但 IP 暂时为 nil：仅热点网段（172.20.10.x，IP 固定）保留旧地址等待恢复；
                // 其他网段（真正 WiFi 切换）IP 丢失时清空，避免 227 被动模式返回旧网络 IP
                self.serverAddress = nil
                print("⚠️ [\(Date().timeIntervalSince1970)] 非热点 IP 丢失，清空地址")
            }
            // 热点网段旧地址保留：热点 IP 固定 172.20.10.1，桥接重建期间 227 不会被错误地址干扰
        }
    }
    
    // 在 startServer() 成功后调用
    private func startClientHealthCheck() {
        clientCheckTimer?.invalidate()
        clientCheckTimer = Timer.scheduledTimer(withTimeInterval: 5.0, repeats: true) { [weak self] _ in  // ← 从 15 秒改为 5 秒
            Task {
                await self?.checkActiveClients()
            }
        }
    }
    
    func checkActiveClients() async {
        let handlers = await connectionManager.filter { _ in true }
        var realActiveCount = 0
        
        for handler in handlers {
            let state = handler.connection.state
            let now = Date()
            let timeSinceLastCommand = now.timeIntervalSince(handler.lastCommandReceivedTime)
            let timeSinceLastActivity = now.timeIntervalSince(handler.lastActivity)
            
            switch state {
            case .ready:
                // 大幅放宽阈值，匹配 300s 控制连接超时
                if timeSinceLastCommand > 300.0 || timeSinceLastActivity > 350.0 {
                    print("⚠️ 清理长时间无活动连接... (\(Int(timeSinceLastCommand))s / \(Int(timeSinceLastActivity))s)")
                    handler.cancel()
                } else {
                    realActiveCount += 1
                    if Int(timeSinceLastCommand) % 20 == 0 {
                        print("✅ 活跃控制连接: \(handler.id) (\(Int(timeSinceLastCommand))s)")
                    }
                }
                
            case .failed, .cancelled:
                print("🧹 清理失败/已取消连接: \(handler.id)")
                handler.cancel()
                
            case .waiting(_), .preparing, .setup:
                if timeSinceLastActivity > 45.0 {   // 也放宽
                    print("🧹 清理卡住连接: \(handler.id)")
                    handler.cancel()
                }
                
            default:
                break
            }
        }
        
        await MainActor.run {
            let hadClients = self.hasActiveClients
            let newHasClients = realActiveCount > 0
            self.hasActiveClients = newHasClients
            
            if hadClients != newHasClients {
                print("🔄 [\(Date().timeIntervalSince1970)] 客户端状态变化: \(hadClients ? "有连接" : "无连接") → \(newHasClients ? "有连接" : "无连接")")
            }
            // 27.65.66：连接数量变化会改变"是否需要常亮"，同步刷新
            self.applyKeepAwakeIfNeeded()
        }
    }
    
    /// 从 UserDefaults 重新读取端口/用户名/密码（用户在「修改用户名密码」里保存后调用，
    /// 下一次启动服务、以及之后新建的连接都会用新凭据）
    func reloadConfigurationFromDefaults() {
        configuration = .default
    }

    func startServer() async {
        // 任何一次显式启动（按钮/自动拉起/回前台）都视为「用户要它跑」，清掉手动停标记
        await MainActor.run { self.userStoppedByUser = false }
        // 单飞保护：热点自动启动/自动重启/用户按钮都可能并发调用 startServer，
        // 不加锁会导致两个 listener 同时绑定同一端口（Address already in use）且引用互相覆盖泄漏
        serverStartLock.lock()
        let shouldProceed = !isRunning && !isOperationInProgress
        if shouldProceed {
            isOperationInProgress = true
        }
        serverStartLock.unlock()
        guard shouldProceed else {
            print("📡 [\(Date().timeIntervalSince1970)] FTP 服务器运行中或操作中")
            return
        }
        
        // 等待网络状态稳定：实时枚举接口（不依赖 pathUpdateHandler 回调，热点 IP 从无到有时可能不触发回调）
        // 只看本机有没有局域网/热点地址：isConnected 会把蜂窝算进来，
        // 之前 Wi-Fi 关掉、热点还没起来时，这里会白等 30 秒再放弃（2026-12-19）
        var liveIP: String?
        for attempt in 1...8 {
            liveIP = networkMonitor.getCurrentIP()
            if liveIP != nil { break }
            if attempt < 8 { try? await Task.sleep(nanoseconds: 1_000_000_000) }
        }
        if liveIP == nil {
            if networkMonitor.hasHotspotInterface() {
                // 热点已开、IPv4 还没分配：先按固定网关地址开监听（listener 绑全接口，不影响收片）
                liveIP = "172.20.10.1"
                print("🌐 [\(Date().timeIntervalSince1970)] 热点接口已在但 IPv4 未分配，先用 172.20.10.1 开监听")
            } else {
                print("❌ [\(Date().timeIntervalSince1970)] 无有效网络")
                await MainActor.run {
                    ToastManager.shared.showToast(message: "无有效网络连接，请检查热点设置")
                    self.isOperationInProgress = false
                }
                return
            }
        }
        
        // 启动 IP：优先用等待循环实时枚举到的 liveIP（不依赖 pathUpdateHandler 回调），
        // 其次 @Published ipAddress；循环 break 时 liveIP 已保证非 nil
        let ipAddress = liveIP ?? networkMonitor.ipAddress ?? "192.168.0.1"
        // 用户配的端口就是「唯一真相」：占用就明确失败并说清原因，
        // 绝不悄悄换随机端口——那样用户按屏幕上的端口去连反而连不上，更难排查。
        let port = configuration.initialPort
        switch diagnosePort(port) {
        case .available:
            break
        case .inUse:
            let alternative = (port == 2121) ? 2021 : 2121
            await failStart(
                toast: "端口 \(port) 已被占用，无法开始服务",
                detail: "端口 \(port) 已被其他应用占用（例如 LutFtp 或另一个 FTP 工具正在使用）。\n让占用方停服后重试，或在「修改用户名密码」里换成 \(alternative) 再试。"
            )
            return
        case .privileged:
            await failStart(
                toast: "端口 \(port) 不可用，请换 1024 以上端口",
                detail: "端口 \(port) 属于 1024 以下的系统保留端口，iOS 不允许 App 绑定。\n请在「修改用户名密码」里改用 1024–65535 之间的端口，推荐 2121。"
            )
            return
        case .other(let reason):
            await failStart(
                toast: "端口 \(port) 无法使用",
                detail: "端口 \(port) 绑定失败：\(reason)。\n可在「修改用户名密码」里换一个端口再试。"
            )
            return
        }

        guard let nwPort = NWEndpoint.Port(rawValue: port) else {
            print("❌ [\(Date().timeIntervalSince1970)] 无效端口: \(port)")
            await failStart(
                toast: "端口 \(port) 无效",
                detail: "端口 \(port) 不是合法端口号。\n请在「修改用户名密码」里填 1024–65535 之间的整数，推荐 2121。"
            )
            return
        }

        do {
            let parameters = NWParameters.tcp
            parameters.allowLocalEndpointReuse = true
            listener = try NWListener(using: parameters, on: nwPort)
            
            listener?.stateUpdateHandler = { [weak self] state in
                Task {
                    await self?.handleListenerState(state, ip: ipAddress, port: port, attempt: 1)
                }
            }
            
            listener?.newConnectionHandler = { [weak self] connection in
                self?.handleNewConnection(connection)
            }
            
            listener?.start(queue: queue)
            startConnectionCleanupTimer()
            startClientHealthCheck()  // 确保这行存在且被调用
            startGlobalHeartbeat()  // 添加这行
        } catch {
            let desc = error.localizedDescription
            print("❌ [\(Date().timeIntervalSince1970)] 启动失败: \(desc)")
            lastStartFailureCleanup()
            let detail: String
            if desc.contains("Address already in use") {
                detail = "端口 \(port) 已被占用，监听器无法绑定。\n请让占用该端口的应用停服，或在「修改用户名密码」里换一个端口。"
            } else if desc.localizedCaseInsensitiveContains("permission") {
                detail = "端口 \(port) 无权限绑定（系统保留端口或权限限制）。\n请在「修改用户名密码」里改用 1024–65535 之间的端口。"
            } else {
                detail = "监听器启动失败：\(desc)\n可尝试停止服务后重试，或在「修改用户名密码」里换一个端口。"
            }
            await failStart(toast: "无法开始服务：\(detail.split(separator: "\n").first ?? "")", detail: detail)
        }
    }

    // 检查 IP 是否可达
    private func isNetworkReachable(ip: String) async -> Bool {
        let host = NWEndpoint.Host(ip)
        guard let port = NWEndpoint.Port(rawValue: configuration.initialPort) else {
            print("❌ [\(Date().timeIntervalSince1970)] 无效端口: \(configuration.initialPort)")
            return false
        }
        
        let connection = NWConnection(host: host, port: port, using: .tcp)
        return await withCheckedContinuation { continuation in
            connection.stateUpdateHandler = { state in
                switch state {
                case .ready:
                    connection.cancel()
                    continuation.resume(returning: true)
                case .failed:
                    connection.cancel()
                    continuation.resume(returning: false)
                default:
                    break
                }
            }
            connection.start(queue: queue)
        }
    }
    
    // MARK: - 开服失败诊断（给用户看得懂的原因，而不是静默换端口）

    enum PortDiagnosis {
        case available
        case inUse        // EADDRINUSE：别的进程/App 占着
        case privileged   // EACCES / <1024：系统不允许 App 绑
        case other(String)
    }

    /// 用 POSIX bind 探一次端口，能区分「被占用」和「没权限」，
    /// 而 NWListener 抛出来的只有一句笼统的 Address already in use。
    func diagnosePort(_ port: UInt16) -> PortDiagnosis {
        if port < 1024 { return .privileged }
        let fd = socket(AF_INET, SOCK_STREAM, 0)
        guard fd >= 0 else { return .other("无法创建套接字") }
        defer { close(fd) }

        var addr = sockaddr_in()
        addr.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        addr.sin_family = sa_family_t(AF_INET)
        addr.sin_port = port.bigEndian
        addr.sin_addr.s_addr = inet_addr("0.0.0.0")

        let rc = withUnsafePointer(to: &addr) { ptr in
            ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sa in
                bind(fd, sa, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }
        if rc == 0 { return .available }

        let code = errno
        switch code {
        case EADDRINUSE: return .inUse
        case EACCES, EPERM: return .privileged
        default: return .other(String(cString: strerror(code)))
        }
    }

    /// 开服失败统一出口：短 toast + 服务卡里留一条详细说明
    @MainActor
    private func failStart(toast: String, detail: String) {
        lastStartFailure = detail
        isOperationInProgress = false
        print("❌ 开服失败：\(detail.replacingOccurrences(of: "\n", with: " "))")
        ToastManager.shared.showToast(message: toast)
    }

    /// 进入 catch 分支时先把上一次的失败原因清掉，避免旧文案和新错误叠在一起
    private func lastStartFailureCleanup() {
        Task { @MainActor in self.lastStartFailure = nil }
    }

    fileprivate func isPortAvailable(port: UInt16) async -> Bool {
        do {
            guard let nwPort = NWEndpoint.Port(rawValue: port) else {
                print("❌ [\(Date().timeIntervalSince1970)] 无效端口: \(port)")
                return false
            }
            // 注意：检测时不能带 allowLocalEndpointReuse，否则端口已被占用时 NWListener 不抛错，
            // 会误判"可用"导致后续绑定 Address already in use
            let listener = try NWListener(using: .tcp, on: nwPort)
            listener.start(queue: queue)
            listener.cancel()
            return true
        } catch {
            print("❌ [\(Date().timeIntervalSince1970)] 端口检查失败: \(port), 错误: \(error.localizedDescription)")
            return false
        }
    }
    
    func stopServerWithTimeout(timeout: TimeInterval = 2.0, byUser: Bool = false) {
        if byUser {
            // 先落标记，避免停服过程中网络状态刷新又把服务拉起来
            DispatchQueue.main.async { self.userStoppedByUser = true }
        }
        guard isRunning || isOperationInProgress else {
            print("📡 FTP 服务器未运行")
            return
        }
        isOperationInProgress = true
        
        // 停止服务器前，先关闭自监控
        stopServiceMonitor()
        
        let timeoutWorkItem = DispatchWorkItem { [weak self] in
            Task { await self?.forceCleanup() }
        }
        
        Task {
            // 1. 取消 listener
            listener?.stateUpdateHandler = nil
            listener?.newConnectionHandler = nil
            listener?.cancel()
            
            // 等待 listener 完全取消
            if let listener = listener {
                let stateStream = AsyncStream<NWListener.State> { continuation in
                    listener.stateUpdateHandler = { state in
                        continuation.yield(state)
                    }
                }
                for await state in stateStream {
                    if state == .cancelled {
                        break
                    }
                }
            }
            listener = nil
            
            // 2. 清理所有连接
            await connectionManager.forEach { $0.cancel() }
            await connectionManager.removeAll()
            
            cleanupTimer?.invalidate()
            cleanupTimer = nil
            
            // 3. ========== 新增：强制等待端口完全释放 ==========
            // 添加一个小延迟，确保系统完成端口回收
            try? await Task.sleep(nanoseconds: 500_000_000) // 0.5秒
            // ================================================
            
            await MainActor.run {
                timeoutWorkItem.cancel()
                isRunning = false
                serverAddress = nil
                isOperationInProgress = false
                hasActiveClients = false
                resetKeepAwake()   // 27.65.66：停服即恢复自动锁屏
                print("🛑 FTP 服务器停止并清理完成")
            }
        }
        
        // 设置超时强制清理
        DispatchQueue.main.asyncAfter(deadline: .now() + timeout, execute: timeoutWorkItem)
    }
    
    private func forceCleanup() async {
        // 与 stopServerWithTimeout 保持一致：先摘除回调再 cancel，
        // 否则 listener 的 .cancelled 会进 handleListenerState 弹"联机服务已取消"并重置状态，
        // 与随后的 startServer .ready 回调竞态
        listener?.stateUpdateHandler = nil
        listener?.newConnectionHandler = nil
        listener?.cancel()
        listener = nil
        await connectionManager.forEach { $0.cancel() }
        await connectionManager.removeAll()
        
        await MainActor.run {
            self.isRunning = false
            self.serverAddress = nil
            self.isOperationInProgress = false
            
            // ── 新增：强制清理时也清空 ──
            self.hasActiveClients = false
            self.resetKeepAwake()   // 27.65.66：强制清理也要把常亮复位
            
            print("🛑 FTP 服务器强制清理")
        }
    }
    
    private func startConnectionCleanupTimer() {
        cleanupTimer?.invalidate()
        cleanupTimer = Timer.scheduledTimer(withTimeInterval: 10.0, repeats: true) { [weak self] _ in   // 间隔改长一点
            guard let self = self else { return }
            Task {
                let now = Date()
                let handlers = await self.connectionManager.filter { _ in true }
                
                for handler in handlers {
                    let state = handler.connection.state
                    let inactivity = now.timeIntervalSince(handler.lastActivity)
                    let noCommand = now.timeIntervalSince(handler.lastCommandReceivedTime)
                    
                    // 传输后更宽松，匹配 300s 控制连接超时
                    let shouldCleanup = inactivity > 300.0 || noCommand > 280.0
                    
                    switch state {
                    case .failed, .cancelled:
                        handler.cancel()
                        
                    case .ready, .waiting, .preparing, .setup:
                        if shouldCleanup {
                            print("🧹 清理长时间无活动连接: \(handler.id) | 无命令:\(Int(noCommand))s | 无活动:\(Int(inactivity))s")
                            handler.cancel()
                        }
                    default:
                        break
                    }
                }
                
                await self.checkActiveClients()
            }
        }
        
        if let timer = cleanupTimer {
            RunLoop.main.add(timer, forMode: .common)
        }
    }
    
    func sendCommand(
        command: String,
        argument: String = "",
        retryCount: Int = 0,
        maxRetries: Int = 3,
        completion: @escaping (Result<String, FTPError>) -> Void
    ) {
        guard retryCount < maxRetries else {
            print("❌ 最大重试次数: \(maxRetries)")
            completion(.failure(.maxRetriesExceeded))
            return
        }
        
        guard let serverIP = serverAddress else {
            print("❌ 无服务器 IP")
            completion(.failure(.noServerIP))
            return
        }
        
        guard let port = NWEndpoint.Port(rawValue: configuration.initialPort) else {
            print("❌ 无效端口: \(configuration.initialPort)")
            completion(.failure(.invalidPort(Int(configuration.initialPort))))
            return
        }
        
        let connection = NWConnection(host: .init(serverIP), port: port, using: .tcp)
        connection.stateUpdateHandler = { [weak self] state in
            switch state {
            case .ready:
                let fullCommand = "\(command) \(argument)\r\n"
                guard let data = fullCommand.data(using: .utf8) else {
                    DispatchQueue.main.async {
                        completion(.failure(.encodingError))
                    }
                    return
                }
                
                connection.send(content: data, completion: .contentProcessed { error in
                    if let error = error {
                        DispatchQueue.main.async {
                            completion(.failure(.sendFailed(error)))
                        }
                    }
                })
                
                connection.receive(minimumIncompleteLength: 1, maximumLength: 1024) { data, _, _, error in
                    defer { connection.cancel() }
                    if let error = error, (error as NSError).code == 96 {
                        DispatchQueue.main.async {
                            print("⚠️ 流终止，重试 \(retryCount + 1)/\(maxRetries)")
                            self?.sendCommand(command: command, argument: argument, retryCount: retryCount + 1, maxRetries: maxRetries, completion: completion)
                        }
                        return
                    }
                    if let error = error {
                        DispatchQueue.main.async {
                            completion(.failure(.receiveFailed(error)))
                        }
                        return
                    }
                    if let data = data, let response = String(data: data, encoding: .utf8) {
                        DispatchQueue.main.async {
                            completion(.success(response))
                        }
                    } else {
                        DispatchQueue.main.async {
                            completion(.failure(.invalidResponse))
                        }
                    }
                }
                
            case .failed(let error):
                DispatchQueue.main.async {
                    print("⚠️ 连接失败，重试 \(retryCount + 1)/\(maxRetries)")
                    self?.sendCommand(command: command, argument: argument, retryCount: retryCount + 1, maxRetries: maxRetries, completion: completion)
                }
                connection.cancel()
                
            default:
                break
            }
        }
        
        connection.start(queue: queue)
    }
    
    private func handleNewConnection(_ connection: NWConnection) {
        let handler = ConnectionHandler(
            connection: connection,
            configuration: configuration,
            ftpService: self,
            queue: queue,
            onDisconnect: { [weak self] id in
                Task {
                    await self?.connectionManager.remove(id)
                    await self?.checkActiveClients()
                }
            }
        )
        
        Task {
            let added = await connectionManager.add(handler)
            if added {
                handler.start()
                
                // 立即强制刷新为已连接（解决偶尔不显示的问题）
                await MainActor.run {
                    self.hasActiveClients = true
                }
                
                // 多次刷新，确保稳定
                for delay in [0, 300_000_000, 800_000_000, 1_500_000_000] {
                    try? await Task.sleep(nanoseconds: UInt64(delay))
                    await checkActiveClients()
                }
                
                print("✅ 新客户端连接成功，已强制刷新 UI 为已连接")
            }
        }
    }
    
}


extension URL {
    func relativePath(from base: URL) -> String? {
        // 确保是文件URL
        guard isFileURL && base.isFileURL else { return nil }
        
        let pathComponents = self.pathComponents
        let baseComponents = base.pathComponents
        
        // 找到共同前缀
        var commonPrefix = 0
        while commonPrefix < pathComponents.count && commonPrefix < baseComponents.count && pathComponents[commonPrefix] == baseComponents[commonPrefix] {
            commonPrefix += 1
        }
        
        // 如果没有共同前缀，返回nil
        if commonPrefix == 0 { return nil }
        
        // 构建相对路径
        let relativeComponents = pathComponents[commonPrefix...]
        if relativeComponents.isEmpty {
            return "/"
        } else {
            return "/" + relativeComponents.joined(separator: "/")
        }
    }
}

private func quotePath(_ path: String) -> String {
    if path.contains(" ") || path.contains("\"") {
        let escaped = path.replacingOccurrences(of: "\"", with: "\"\"")
        return "\"\(escaped)\""
    } else {
        return path
    }
}
