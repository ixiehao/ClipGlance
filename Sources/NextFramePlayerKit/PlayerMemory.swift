import Foundation
#if canImport(Darwin)
import Darwin
#endif

/// The player keeps decoded thumbnails and decoder state for the frames around
/// the playhead. That is the right trade while someone is browsing, and pure
/// waste once a paused window has been sitting untouched for a while.
///
/// Dropping the cache only changes the logical size; `malloc` still owns the
/// freed pages. Asking for a pressure relief hands them back so the resident
/// set actually drops instead of being reused later.
enum PlayerMemory {
    /// Returns the number of bytes returned to the system.
    @discardableResult
    static func releaseFreePages() -> Int {
        #if canImport(Darwin)
        return malloc_zone_pressure_relief(nil, 0)
        #else
        return 0
        #endif
    }
}

/// Resident set size in bytes, used by the idle releases and by tests that need
/// to prove the process really gave memory back.
enum PlayerFootprint {
    static var residentBytes: Int? {
        var info = mach_task_basic_info()
        var count = mach_msg_type_number_t(MemoryLayout<mach_task_basic_info>.size / MemoryLayout<natural_t>.size)
        let result = withUnsafeMutablePointer(to: &info) { pointer in
            pointer.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                task_info(mach_task_self_, task_flavor_t(MACH_TASK_BASIC_INFO), $0, &count)
            }
        }
        guard result == KERN_SUCCESS else { return nil }
        return Int(info.resident_size)
    }
}
