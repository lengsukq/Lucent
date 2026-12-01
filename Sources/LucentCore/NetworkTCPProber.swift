import Darwin
import Foundation

/// Low-level non-blocking POSIX TCP port prober & IPv4 resolver used by cross-subnet discovery.
public enum NetworkTCPProber {
    public static let defaultTimeoutMs: Int32 = 380
    private static let pollSliceMs: Int32 = 60

    public static func probeTCPPort(host: String, port: UInt16, timeoutMs: Int32 = defaultTimeoutMs) -> Int? {
        guard port > 0, !Task.isCancelled else { return nil }
        var addr = sockaddr_in()
        addr.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        addr.sin_family = sa_family_t(AF_INET)
        addr.sin_port = port.bigEndian
        let ipToUse = host.withCString { inet_pton(AF_INET, $0, &addr.sin_addr) == 1 } ? host : resolveFirstIPv4(for: host)
        guard let ipToUse, ipToUse.withCString({ inet_pton(AF_INET, $0, &addr.sin_addr) == 1 }) else { return nil }

        let fd = Darwin.socket(AF_INET, SOCK_STREAM, 0)
        guard fd >= 0 else { return nil }
        defer { _ = Darwin.close(fd) }

        var noSigPipe: Int32 = 1
        _ = setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &noSigPipe, socklen_t(MemoryLayout<Int32>.size))
        let flags = fcntl(fd, F_GETFL, 0)
        guard flags >= 0, fcntl(fd, F_SETFL, flags | O_NONBLOCK) == 0 else { return nil }

        let startedAt = CFAbsoluteTimeGetCurrent()
        let connectRes = withUnsafePointer(to: &addr) { ptr in
            ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                Darwin.connect(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }
        if connectRes == 0 {
            return max(1, Int(((CFAbsoluteTimeGetCurrent() - startedAt) * 1000).rounded()))
        }
        guard errno == EINPROGRESS else { return nil }

        var remaining = max(Int32(20), timeoutMs)
        while remaining > 0 {
            if Task.isCancelled { return nil }
            let slice = min(remaining, pollSliceMs)
            var pfd = pollfd(fd: fd, events: Int16(POLLOUT), revents: 0)
            let ready = Darwin.poll(&pfd, 1, slice)
            if ready > 0 {
                var sockErr: Int32 = 0
                var len = socklen_t(MemoryLayout<Int32>.size)
                guard getsockopt(fd, SOL_SOCKET, SO_ERROR, &sockErr, &len) == 0, sockErr == 0 else {
                    return nil
                }
                return max(1, Int(((CFAbsoluteTimeGetCurrent() - startedAt) * 1000).rounded()))
            }
            if ready < 0 && errno != EINTR { return nil }
            remaining -= slice
        }
        return nil
    }

    public static func resolveFirstIPv4(for host: String) -> String? {
        var hints = addrinfo()
        hints.ai_family = AF_INET
        hints.ai_socktype = SOCK_STREAM
        var res: UnsafeMutablePointer<addrinfo>?
        guard getaddrinfo(host, nil, &hints, &res) == 0, let first = res else { return nil }
        defer { freeaddrinfo(res) }
        for ptr in sequence(first: first, next: { $0.pointee.ai_next }) {
            if let sa = ptr.pointee.ai_addr, let ip = numericIPv4(sa) {
                return ip
            }
        }
        return nil
    }

    public static func numericIPv4(_ addr: UnsafePointer<sockaddr>) -> String? {
        var buf = [CChar](repeating: 0, count: Int(NI_MAXHOST))
        guard getnameinfo(addr, socklen_t(addr.pointee.sa_len), &buf, socklen_t(buf.count), nil, 0, NI_NUMERICHOST) == 0 else {
            return nil
        }
        return buf.withUnsafeBufferPointer {
            String(decoding: $0.prefix { $0 != 0 }.map(UInt8.init(bitPattern:)), as: UTF8.self)
        }
    }
}
