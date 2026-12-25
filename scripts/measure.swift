import Darwin
import Foundation

/// WebKit runs in separate processes; this private call says which app they work for.
/// It is used only by this developer script, never by the app.
@_silgen_name("responsibility_get_pid_responsible_for_pid") func responsible(_ pid: pid_t) -> pid_t

guard CommandLine.arguments.count == 3, let app = pid_t(CommandLine.arguments[1]), let seconds = Double(CommandLine.arguments[2]) else {
    fatalError("usage: measure.swift <pid> <seconds>")
}

func processes() -> [pid_t] {
    var list = [pid_t](repeating: 0, count: 8192)
    let count = proc_listallpids(&list, Int32(list.count * 4))
    return list.prefix(Int(count)).filter { $0 > 0 && ($0 == app || responsible($0) == app) }
}

/// Memory is the physical footprint, the number Activity Monitor shows.
func usage(_ pid: pid_t) -> (cpu: Double, memory: Double, wakeups: UInt64) {
    var info = rusage_info_v4()
    _ = withUnsafeMutablePointer(to: &info) {
        $0.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) { proc_pid_rusage(pid, RUSAGE_INFO_V4, $0) }
    }
    var base = mach_timebase_info()
    mach_timebase_info(&base)
    let cpu = Double(info.ri_user_time + info.ri_system_time) * Double(base.numer) / Double(base.denom) / 1e9
    return (cpu, Double(info.ri_phys_footprint) / 1_048_576, info.ri_pkg_idle_wkups + info.ri_interrupt_wkups)
}

let before = Dictionary(uniqueKeysWithValues: processes().map { ($0, usage($0)) })
Thread.sleep(forTimeInterval: seconds)
guard kill(app, 0) == 0 else { print("  It quit while being measured, so there is no result."); exit(1) }
var cpu = 0.0, memory = 0.0, wakeups = 0.0
for pid in processes().sorted() {
    let now = usage(pid), then = before[pid] ?? (0, 0, 0)
    var name = [CChar](repeating: 0, count: 256)
    proc_name(pid, &name, 256)
    let percent = (now.cpu - then.cpu) / seconds * 100, rate = Double(now.wakeups &- then.wakeups) / seconds
    print(String(format: "%7.1f MB  %5.2f%% CPU  %6.1f wakeups/s  ", now.memory, percent, rate) + String(cString: name))
    cpu += percent; memory += now.memory; wakeups += rate
}
print(String(format: "%7.1f MB  %5.2f%% CPU  %6.1f wakeups/s  TOTAL (CPU is of one core)", memory, cpu, wakeups))
