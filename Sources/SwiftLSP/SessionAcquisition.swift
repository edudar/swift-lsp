import Darwin
import Foundation

enum SessionAcquisitionError: Error, Equatable {
  case inProgress
  case unsafeLock
  case filesystem(operation: String, code: Int32)
}

extension SessionEndpoint {
  /// Runs synchronous startup work under a nonblocking, harness-scoped lock.
  /// Call from an I/O boundary, outside request-coordinating actors.
  func withAcquisitionLock<Value>(_ operation: () throws -> Value) throws -> Value {
    try prepareDirectory()
    let path = socket.deletingPathExtension().appendingPathExtension("lock").path
    let descriptor = open(
      path, O_CREAT | O_RDWR | O_NOFOLLOW | O_CLOEXEC | O_NONBLOCK, mode_t(0o600))
    guard descriptor >= 0 else {
      throw SessionAcquisitionError.filesystem(operation: "open", code: errno)
    }
    let outcome: Result<Value, Error> = Result {
      var status = stat()
      guard fstat(descriptor, &status) == 0 else {
        throw SessionAcquisitionError.filesystem(operation: "fstat", code: errno)
      }
      guard status.st_mode & mode_t(S_IFMT) == mode_t(S_IFREG),
        status.st_uid == getuid(), status.st_mode & mode_t(0o777) == mode_t(0o600),
        status.st_nlink == 1
      else {
        throw SessionAcquisitionError.unsafeLock
      }
      guard flock(descriptor, LOCK_EX | LOCK_NB) == 0 else {
        let code = errno
        if code == EWOULDBLOCK { throw SessionAcquisitionError.inProgress }
        throw SessionAcquisitionError.filesystem(operation: "flock", code: code)
      }
      return try operation()
    }
    // Keep the inode: unlinking a lock lets a third caller bypass its current owner.
    guard close(descriptor) == 0 else {
      throw SessionAcquisitionError.filesystem(operation: "close", code: errno)
    }
    return try outcome.get()
  }
}
