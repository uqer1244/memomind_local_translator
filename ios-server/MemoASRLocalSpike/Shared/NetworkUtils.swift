import Foundation
import Darwin
import os
#if canImport(UIKit)
import UIKit
#endif

struct LocalAddressInfo: Identifiable, Codable, Sendable {
    var id: String { "\(interfaceName):\(ip)" }
    let interfaceName: String
    let ip: String
    let label: String
}

enum NetworkUtils {
    static func localIPv4Addresses() -> [LocalAddressInfo] {
        var results: [LocalAddressInfo] = []
        var ifaddr: UnsafeMutablePointer<ifaddrs>?

        guard getifaddrs(&ifaddr) == 0, let firstAddr = ifaddr else {
            return [LocalAddressInfo(interfaceName: "lo0", ip: "127.0.0.1", label: "Loopback")]
        }
        defer { freeifaddrs(ifaddr) }

        var ptr: UnsafeMutablePointer<ifaddrs>? = firstAddr
        while let current = ptr {
            defer { ptr = current.pointee.ifa_next }

            let flags = Int32(current.pointee.ifa_flags)
            let isUp = (flags & (IFF_UP | IFF_RUNNING)) == (IFF_UP | IFF_RUNNING)
            let isLoopback = (flags & IFF_LOOPBACK) != 0
            guard isUp, !isLoopback, let addr = current.pointee.ifa_addr else { continue }
            guard addr.pointee.sa_family == UInt8(AF_INET) else { continue }

            let name = String(cString: current.pointee.ifa_name)
            var hostname = [CChar](repeating: 0, count: Int(NI_MAXHOST))
            let res = getnameinfo(
                addr,
                socklen_t(addr.pointee.sa_len),
                &hostname,
                socklen_t(hostname.count),
                nil,
                0,
                NI_NUMERICHOST
            )
            guard res == 0 else { continue }
            let ip = String(cString: hostname)

            let label: String
            if name.hasPrefix("utun") && ip.hasPrefix("100.") {
                label = "Tailscale"
            } else if name == "en0" {
                label = "Wi-Fi"
            } else if name.hasPrefix("pdp_ip") {
                label = "Cellular"
            } else {
                label = name
            }

            results.append(LocalAddressInfo(interfaceName: name, ip: ip, label: label))
        }

        // Sort Tailscale first, then Wi-Fi, then others, then loopback.
        results.sort { lhs, rhs in
            func rank(_ info: LocalAddressInfo) -> Int {
                switch info.label {
                case "Tailscale": return 0
                case "Wi-Fi": return 1
                case "Cellular": return 3
                default: return 2
                }
            }
            let lr = rank(lhs)
            let rr = rank(rhs)
            return lr == rr ? lhs.interfaceName < rhs.interfaceName : lr < rr
        }

        results.append(LocalAddressInfo(interfaceName: "lo0", ip: "127.0.0.1", label: "Loopback"))
        return results
    }

    static func availableMemoryMB() -> Int {
        Int(os_proc_available_memory() / (1024 * 1024))
    }

    static func thermalStateName() -> String {
        switch ProcessInfo.processInfo.thermalState {
        case .nominal: return "nominal"
        case .fair: return "fair"
        case .serious: return "serious"
        case .critical: return "critical"
        @unknown default: return "unknown"
        }
    }

    @MainActor
    static func appStateName() -> String {
        #if canImport(UIKit)
        switch UIApplication.shared.applicationState {
        case .active: return "active"
        case .inactive: return "inactive"
        case .background: return "background"
        @unknown default: return "unknown"
        }
        #else
        return "active"
        #endif
    }
}
