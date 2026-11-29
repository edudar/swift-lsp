import SwiftLSPCore

enum WorkerOperation: String, Codable, Sendable { case status, stop }
enum WorkerPhase: String, Codable, Sendable { case ready, stopping }
enum WorkerFailure: String, Codable, Sendable { case incompatible, invalidRequest }

struct WorkerRequest: Codable, Sendable {
  let handshake: SessionHandshake
  let operation: WorkerOperation
}

struct WorkerStatus: Codable, Sendable {
  let handshake: SessionHandshake
  let workerPID: Int32
  let sourceKitPID: Int32
  let phase: WorkerPhase
}

struct WorkerReply: Codable, Sendable {
  let status: WorkerStatus
  let error: WorkerFailure?
}
