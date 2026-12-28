import Darwin
import Foundation

/// Only the owner of this per-user lock may install shortcuts or open the shared
/// store. The kernel releases the lock even on a crash. Never unlink a live lock.
final class InstanceLease {
    private let descriptor: Int32

    init?(directory: URL) throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let url = directory.appendingPathComponent("instance.lock")
        let fd = open(url.path, O_CREAT | O_RDWR | O_CLOEXEC | O_NOFOLLOW, 0o600)
        guard fd >= 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        guard flock(fd, LOCK_EX | LOCK_NB) == 0 else {
            let reason = errno
            close(fd)
            if reason == EWOULDBLOCK { return nil }
            throw POSIXError(POSIXErrorCode(rawValue: reason) ?? .EIO)
        }
        descriptor = fd
    }

    deinit { close(descriptor) }
}
