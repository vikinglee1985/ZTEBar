import Darwin
import Foundation
import Network
import SystemConfiguration

public final class NetworkDiscovery: @unchecked Sendable {
    private let monitor = NWPathMonitor()
    private let monitorQueue = DispatchQueue(label: "com.vikinglee.ZTEBar.network-monitor")
    private var onChangeHandler: (@Sendable () -> Void)?
    private var debounceWorkItem: DispatchWorkItem?

    public init() {}

    public func startMonitoring(onChange: @escaping @Sendable () -> Void) {
        onChangeHandler = onChange
        monitor.pathUpdateHandler = { [weak self] _ in
            guard let self else { return }
            self.debounceWorkItem?.cancel()
            let item = DispatchWorkItem { [weak self] in
                self?.onChangeHandler?()
            }
            self.debounceWorkItem = item
            self.monitorQueue.asyncAfter(deadline: .now() + 0.6, execute: item)
        }
        monitor.start(queue: monitorQueue)
    }

    public func stopMonitoring() {
        debounceWorkItem?.cancel()
        monitor.cancel()
    }

    /// Discovers all candidate ZTE router gateways across active Wi-Fi & USB interfaces,
    /// merged with user-configured custom gateways.
    public func discoverCandidateGateways(customHosts: [String]) -> [DiscoveredGateway] {
        let interfaceMedia = buildInterfaceMediumMap()
        var candidates: [String: DiscoveredGateway] = [:]

        // 1. Parse IPv4 routes (`netstat -rn -f inet`) to capture default & per-interface gateways
        for route in parseIPv4Routes() {
            let medium = route.interfaceName.flatMap { interfaceMedia[$0] } ?? .unknown
            if let existing = candidates[route.host] {
                if route.isDefaultRoute && !existing.isDefaultRoute {
                    candidates[route.host] = DiscoveredGateway(
                        host: route.host,
                        interfaceName: route.interfaceName ?? existing.interfaceName,
                        medium: medium != .unknown ? medium : existing.medium,
                        isDefaultRoute: true
                    )
                }
            } else {
                candidates[route.host] = DiscoveredGateway(
                    host: route.host,
                    interfaceName: route.interfaceName,
                    medium: medium,
                    isDefaultRoute: route.isDefaultRoute
                )
            }
        }

        // 2. Inspect active IPv4 addresses via `getifaddrs` to infer `.1` gateways on private subnets
        //    (critical when a USB F50 Pro and Wi-Fi U30 Air are connected simultaneously).
        for iface in activePrivateIPv4Interfaces() {
            let parts = iface.ip.split(separator: ".")
            guard parts.count == 4 else { continue }
            let inferredGateway = "\(parts[0]).\(parts[1]).\(parts[2]).1"
            let medium = interfaceMedia[iface.name] ?? .unknown
            if candidates[inferredGateway] == nil {
                candidates[inferredGateway] = DiscoveredGateway(
                    host: inferredGateway,
                    interfaceName: iface.name,
                    medium: medium,
                    isDefaultRoute: false
                )
            } else if let existing = candidates[inferredGateway], existing.medium == .unknown, medium != .unknown {
                candidates[inferredGateway] = DiscoveredGateway(
                    host: existing.host,
                    interfaceName: existing.interfaceName ?? iface.name,
                    medium: medium,
                    isDefaultRoute: existing.isDefaultRoute
                )
            }
        }

        // 3. Merge user custom gateways (always include fallback 192.168.0.1 if present in list)
        for host in customHosts {
            let cleaned = host.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !cleaned.isEmpty else { continue }
            if candidates[cleaned] == nil {
                candidates[cleaned] = DiscoveredGateway(
                    host: cleaned,
                    interfaceName: nil,
                    medium: .unknown,
                    isDefaultRoute: false
                )
            }
        }

        // Prioritize default route first, then USB/Wi-Fi local interfaces, then custom
        return candidates.values.sorted { lhs, rhs in
            if lhs.isDefaultRoute != rhs.isDefaultRoute { return lhs.isDefaultRoute }
            if lhs.host == "192.168.0.1" && rhs.host != "192.168.0.1" { return true }
            if rhs.host == "192.168.0.1" && lhs.host != "192.168.0.1" { return false }
            return lhs.host < rhs.host
        }
    }

    private func buildInterfaceMediumMap() -> [String: ConnectionMedium] {
        var result: [String: ConnectionMedium] = [:]
        guard let interfaces = SCNetworkInterfaceCopyAll() as? [SCNetworkInterface] else {
            return result
        }
        for iface in interfaces {
            guard let bsdName = SCNetworkInterfaceGetBSDName(iface) as String? else { continue }
            let type = SCNetworkInterfaceGetInterfaceType(iface) as String? ?? ""
            let displayName = (SCNetworkInterfaceGetLocalizedDisplayName(iface) as String? ?? "").lowercased()

            if type == (kSCNetworkInterfaceTypeIEEE80211 as String) || displayName.contains("wi-fi") || displayName.contains("airport") {
                result[bsdName] = .wifi
            } else if displayName.contains("usb")
                        || displayName.contains("rndis")
                        || displayName.contains("cdc")
                        || displayName.contains("ncm")
                        || displayName.contains("zte")
                        || displayName.contains("mobile")
                        || displayName.contains("ethernet")
                        || displayName.contains("lan")
                        || type == (kSCNetworkInterfaceTypeEthernet as String) {
                result[bsdName] = .usb
            }
        }
        return result
    }

    private struct ActiveInterfaceIP {
        let name: String
        let ip: String
    }

    private func activePrivateIPv4Interfaces() -> [ActiveInterfaceIP] {
        var results: [ActiveInterfaceIP] = []
        var ifaddrPointer: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&ifaddrPointer) == 0, let firstAddr = ifaddrPointer else {
            return results
        }
        defer { freeifaddrs(ifaddrPointer) }

        var ptr: UnsafeMutablePointer<ifaddrs>? = firstAddr
        while let current = ptr {
            let flags = Int32(current.pointee.ifa_flags)
            let isUp = (flags & IFF_UP) != 0 && (flags & IFF_RUNNING) != 0
            let isLoopback = (flags & IFF_LOOPBACK) != 0

            if isUp && !isLoopback,
               let addr = current.pointee.ifa_addr,
               addr.pointee.sa_family == UInt8(AF_INET) {
                let name = String(cString: current.pointee.ifa_name)
                if name.hasPrefix("en") || name.hasPrefix("usb") {
                    var hostBuffer = [CChar](repeating: 0, count: Int(NI_MAXHOST))
                    if getnameinfo(
                        addr,
                        socklen_t(addr.pointee.sa_len),
                        &hostBuffer,
                        socklen_t(hostBuffer.count),
                        nil,
                        0,
                        NI_NUMERICHOST
                    ) == 0 {
                        let ip = hostBuffer.withUnsafeBufferPointer { buf in
                            String(decoding: buf.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }, as: UTF8.self)
                        }
                        if isPrivateRFC1918(ip) {
                            results.append(ActiveInterfaceIP(name: name, ip: ip))
                        }
                    }
                }
            }
            ptr = current.pointee.ifa_next
        }
        return results
    }

    private struct RouteEntry {
        let host: String
        let interfaceName: String?
        let isDefaultRoute: Bool
    }

    private func parseIPv4Routes() -> [RouteEntry] {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/sbin/netstat")
        process.arguments = ["-rn", "-f", "inet"]
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = Pipe()

        do {
            try process.run()
            let data = pipe.fileHandleForReading.readDataToEndOfFile()
            process.waitUntilExit()
            guard let output = String(data: data, encoding: .utf8) else { return [] }

            var entries: [RouteEntry] = []
            for line in output.split(separator: "\n") {
                let cols = line.split(whereSeparator: { $0 == " " || $0 == "\t" }).map(String.init)
                guard cols.count >= 4 else { continue }
                let dest = cols[0]
                let gateway = cols[1]
                let iface = cols[3]
                guard isPrivateRFC1918(gateway), !iface.hasPrefix("utun"), !iface.hasPrefix("lo") else {
                    continue
                }
                if dest == "default" {
                    entries.append(RouteEntry(host: gateway, interfaceName: iface, isDefaultRoute: true))
                }
            }
            return entries
        } catch {
            return []
        }
    }

    private func isPrivateRFC1918(_ ip: String) -> Bool {
        let parts = ip.split(separator: ".").compactMap { Int($0) }
        guard parts.count == 4, parts.allSatisfy({ $0 >= 0 && $0 <= 255 }) else { return false }
        if parts[0] == 192 && parts[1] == 168 { return true }
        if parts[0] == 10 { return true }
        if parts[0] == 172 && (16...31).contains(parts[1]) { return true }
        return false
    }
}
