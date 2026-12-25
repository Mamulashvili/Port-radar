import Darwin
import Foundation

/// One process as seen in a single scan. `started` plus `pid` identifies it:
/// macOS reuses pids, so a pid alone is never enough to signal something.
public struct ProcessSnapshot: Hashable, Sendable {
    public let pid: pid_t
    public let parent: pid_t
    public let group: pid_t
    public let user: uid_t
    public let started: Double
    public let name: String
    public let path: String
    public let cwd: String
    public let memory: UInt64

    public init(pid: pid_t, parent: pid_t, group: pid_t, user: uid_t, started: Double,
                name: String, path: String, cwd: String, memory: UInt64) {
        self.pid = pid; self.parent = parent; self.group = group; self.user = user
        self.started = started; self.name = name; self.path = path; self.cwd = cwd; self.memory = memory
    }
}

public struct Listener: Hashable, Sendable {
    public let port: Int
    public let pid: pid_t
    public init(port: Int, pid: pid_t) { self.port = port; self.pid = pid }
}

public struct Scan: Sendable {
    public let processes: [pid_t: ProcessSnapshot]
    public let listeners: [Listener]
    public init(processes: [pid_t: ProcessSnapshot], listeners: [Listener]) {
        self.processes = processes; self.listeners = listeners
    }
}

public enum ProcessTable {
    /// Reads every process this user may inspect. Takes roughly 10 ms.
    public static func scan() -> Scan {
        var pids = [pid_t](repeating: 0, count: 16384)
        let count = Int(proc_listallpids(&pids, Int32(pids.count * MemoryLayout<pid_t>.size)))
        var processes: [pid_t: ProcessSnapshot] = [:]
        var listeners = Set<Listener>()
        for pid in pids.prefix(max(0, count)) where pid > 0 {
            guard let process = snapshot(pid) else { continue }
            processes[pid] = process
            for port in listeningPorts(pid) { listeners.insert(Listener(port: port, pid: pid)) }
        }
        return Scan(processes: processes, listeners: listeners.sorted { ($0.port, $0.pid) < ($1.port, $1.pid) })
    }

    public static func snapshot(_ pid: pid_t) -> ProcessSnapshot? {
        var info = proc_bsdinfo()
        let size = Int32(MemoryLayout<proc_bsdinfo>.size)
        guard proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &info, size) == size, info.pbi_status != UInt32(SZOMB) else { return nil }

        var paths = proc_vnodepathinfo()
        proc_pidinfo(pid, PROC_PIDVNODEPATHINFO, 0, &paths, Int32(MemoryLayout<proc_vnodepathinfo>.size))
        var usage = rusage_info_v4()
        _ = withUnsafeMutablePointer(to: &usage) {
            $0.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) { proc_pid_rusage(pid, RUSAGE_INFO_V4, $0) }
        }
        var path = [CChar](repeating: 0, count: Int(MAXPATHLEN) * 4)
        proc_pidpath(pid, &path, UInt32(path.count))
        let fullPath = String(cString: path)

        return ProcessSnapshot(
            pid: pid, parent: pid_t(info.pbi_ppid), group: pid_t(info.pbi_pgid), user: info.pbi_uid,
            started: Double(info.pbi_start_tvsec) + Double(info.pbi_start_tvusec) / 1_000_000,
            name: fullPath.isEmpty ? string(&info.pbi_comm) : (fullPath as NSString).lastPathComponent,
            path: fullPath, cwd: string(&paths.pvi_cdir.vip_path), memory: usage.ri_phys_footprint)
    }

    static func listeningPorts(_ pid: pid_t) -> Set<Int> {
        let size = proc_pidinfo(pid, PROC_PIDLISTFDS, 0, nil, 0)
        guard size > 0 else { return [] }
        let stride = MemoryLayout<proc_fdinfo>.stride
        var fds = [proc_fdinfo](repeating: proc_fdinfo(), count: Int(size) / stride)
        let read = proc_pidinfo(pid, PROC_PIDLISTFDS, 0, &fds, size)
        var ports = Set<Int>()
        for fd in fds.prefix(max(0, Int(read)) / stride) where fd.proc_fdtype == UInt32(PROX_FDTYPE_SOCKET) {
            var socket = socket_fdinfo()
            guard proc_pidfdinfo(pid, fd.proc_fd, PROC_PIDFDSOCKETINFO, &socket, Int32(MemoryLayout<socket_fdinfo>.size)) > 0,
                  socket.psi.soi_kind == SOCKINFO_TCP,
                  socket.psi.soi_proto.pri_tcp.tcpsi_state == TSI_S_LISTEN else { continue }
            let raw = socket.psi.soi_proto.pri_tcp.tcpsi_ini.insi_lport
            ports.insert(Int(UInt16(bigEndian: UInt16(truncatingIfNeeded: raw))))
        }
        return ports
    }

    /// The command line, plus PORT if it was set. No other environment value is read out.
    public static func command(_ pid: pid_t) -> (arguments: [String], port: String?)? {
        var mib = [CTL_KERN, KERN_PROCARGS2, pid]
        var size = 0
        guard sysctl(&mib, 3, nil, &size, nil, 0) == 0, size > 4 else { return nil }
        var buffer = [UInt8](repeating: 0, count: size)
        guard sysctl(&mib, 3, &buffer, &size, nil, 0) == 0, size > 4 else { return nil }
        let argc = Int(buffer.withUnsafeBytes { $0.loadUnaligned(as: Int32.self) })
        var index = 4
        while index < size, buffer[index] != 0 { index += 1 }   // executable path
        while index < size, buffer[index] == 0 { index += 1 }   // padding
        func next() -> String? {
            guard index < size else { return nil }
            let start = index
            while index < size, buffer[index] != 0 { index += 1 }
            defer { index += 1 }
            return String(decoding: buffer[start..<index], as: UTF8.self)
        }
        var arguments: [String] = []
        for _ in 0..<argc { if let value = next() { arguments.append(value) } }
        var port: String?
        while let entry = next(), port == nil {
            if entry.hasPrefix("PORT=") { port = String(entry.dropFirst(5)) }
        }
        // Programs that rename themselves (npm, next-server) leave empty trailing arguments.
        while arguments.last?.isEmpty == true { arguments.removeLast() }
        return arguments.isEmpty ? nil : (arguments, port)
    }

    private static func string<T>(_ tuple: inout T) -> String {
        withUnsafePointer(to: &tuple) {
            $0.withMemoryRebound(to: CChar.self, capacity: MemoryLayout<T>.size) { String(cString: $0) }
        }
    }
}
