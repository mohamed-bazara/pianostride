import Darwin
import Foundation

/// Exclusive lock (`flock`) on a file in the data folder while this app instance is running.
///
/// Why? A restart (profile change, after restoration) starts the new instance while the old one is still
/// running—it only ends when macOS has reported the start of the new one. If the new one opened the data
/// immediately, it would run `recoverInterruptedRestore()` alongside the old one: work folders the old one
/// was still working on would appear to be interrupted and would be deleted or swapped out. With the lock, an
/// instance only opens the data when no other instance is holding it; until then, it waits and does nothing.
///
/// The system releases the lock as soon as the process ends—even after a crash. The (empty) file remains and
/// is never deleted; they do not take backups (they only copy named folders). A normal start without a second
/// instance immediately gets the lock, without any waiting.
public final class InstanceLock {
    public static let fileName = ".tastenweg-instanz.lock"

    public enum State: Equatable, Sendable {
        /// This instance maintains the block.
        case acquired
        /// Another process keeps them (usually the previous instance, which is ending).
        case heldByOther
        /// The file cannot be created or locked. Then the start proceeds without a lock – otherwise the app
        /// would never open data again (and without a describable data folder opening would anyway fail).
        case unavailable(String)
    }

    public let url: URL
    public private(set) var isHeld = false
    private var descriptor: Int32 = -1

    /// - Parameter directory: the data directory (`StorageLayout.rootDirectory`), created if needed.
    public init(directory: URL) {
        url = directory.appendingPathComponent(Self.fileName)
    }

    deinit {
        if descriptor >= 0 { close(descriptor) }
    }

    /// Try to get the lock without waiting (call as often as you like; if it already holds: `.acquired`).
    @discardableResult
    public func tryAcquire(fileManager fm: FileManager = .default) -> State {
        if isHeld { return .acquired }
        if descriptor < 0 {
            do {
                try fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            } catch {
                return .unavailable(error.localizedDescription)
            }
            let fd = open(url.path, O_RDWR | O_CREAT | O_CLOEXEC, 0o644)
            guard fd >= 0 else { return .unavailable(String(cString: strerror(errno))) }
            descriptor = fd
        }
        if flock(descriptor, LOCK_EX | LOCK_NB) == 0 {
            isHeld = true
            return .acquired
        }
        let code = errno
        return code == EWOULDBLOCK ? .heldByOther : .unavailable(String(cString: strerror(code)))
    }

    /// Removes the block. The app never calls this (it removes the block when the process is terminated); for
    /// tests.
    public func release() {
        guard descriptor >= 0 else { return }
        flock(descriptor, LOCK_UN)
        close(descriptor)
        descriptor = -1
        isHeld = false
    }
}
