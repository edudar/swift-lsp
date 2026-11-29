import Foundation
import MachO

enum ClientExecutableError: Error { case unavailable, invalidImage }

struct ClientExecutable: Sendable {
  let url: URL
  let signature: String

  static func current() throws -> ClientExecutable {
    guard let url = Bundle.main.executableURL else { throw ClientExecutableError.unavailable }
    guard let header = _dyld_get_image_header(0), header.pointee.magic == MH_MAGIC_64 else {
      throw ClientExecutableError.invalidImage
    }
    // Identify the loaded build, even if an update has replaced its file on disk.
    let commands = UnsafeRawPointer(header).advanced(by: MemoryLayout<mach_header_64>.size)
    let limit = Int(header.pointee.sizeofcmds)
    var offset = 0
    for _ in 0..<header.pointee.ncmds {
      guard limit - offset >= MemoryLayout<load_command>.size else { break }
      let pointer = commands.advanced(by: offset)
      let command = pointer.assumingMemoryBound(to: load_command.self).pointee
      let size = Int(command.cmdsize)
      guard size >= MemoryLayout<load_command>.size, size <= limit - offset else { break }
      if command.cmd == LC_UUID, size >= MemoryLayout<uuid_command>.size {
        let identifier = pointer.assumingMemoryBound(to: uuid_command.self).pointee.uuid
        let build = UUID(uuid: identifier).uuidString.lowercased()
        return ClientExecutable(
          url: url.resolvingSymlinksInPath(), signature: SwiftLSP.clientVersion + "+build." + build)
      }
      offset += size
    }
    throw ClientExecutableError.invalidImage
  }
}
