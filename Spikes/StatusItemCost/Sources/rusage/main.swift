// Throwaway spike for issue #20: print a process's cumulative resource counters, one line per pid.
//
//   rusage <pid>...
//
// Columns: pid, CPU time (ns), instructions, cycles, P-core cycles, energy (nJ), P-core energy (nJ), interrupt wakeups.
// `ps` CPU time alone misleads on Apple silicon: the same work on an efficiency core takes longer and uses less
// energy. See docs/research/IDLE-COST.md.
import Darwin

var timebase = mach_timebase_info_data_t()
mach_timebase_info(&timebase)

for argument in CommandLine.arguments.dropFirst() {
    guard let pid = Int32(argument) else { continue }
    var info = rusage_info_v6()
    let status = withUnsafeMutablePointer(to: &info) {
        $0.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) {
            proc_pid_rusage(pid, RUSAGE_INFO_V6, $0)
        }
    }
    guard status == 0 else {
        print("\(pid) error \(errno)")
        continue
    }
    let cpu = (info.ri_user_time + info.ri_system_time) * UInt64(timebase.numer) / UInt64(timebase.denom)
    print(
        pid, cpu, info.ri_instructions, info.ri_cycles, info.ri_pcycles, info.ri_energy_nj, info.ri_penergy_nj,
        info.ri_interrupt_wkups)
}
