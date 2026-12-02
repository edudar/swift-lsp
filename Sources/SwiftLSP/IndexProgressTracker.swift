import Foundation
import LanguageServerProtocol
import SwiftLSPCore
import Synchronization

/// Tracks server-initiated `window/workDoneProgress` tokens and exposes an
/// immutable `IndexReadiness` snapshot for the active `SourceKitSession`.
final class IndexProgressTracker: Sendable {
  private struct ActiveTask: Sendable {
    let order: Int
    var title: String
    var message: String?

    var description: String {
      if let message, !message.isEmpty {
        return "\(title): \(message)"
      }
      return title
    }
  }

  private struct State: Sendable {
    var nextOrder = 0
    var createdTokens: Set<ProgressToken> = []
    var activeTasks: [ProgressToken: ActiveTask] = [:]
  }

  private let state = Mutex(State())

  init() {}

  /// Registers a progress token created via `window/workDoneProgress/create`.
  func create(token: ProgressToken) {
    state.withLock { state in
      _ = state.createdTokens.insert(token)
    }
  }

  /// Applies a `$/progress` notification to the tracked active tasks.
  func handle(_ notification: WorkDoneProgress) {
    state.withLock { state in
      switch notification.value {
      case .begin(let begin):
        state.createdTokens.insert(notification.token)
        let order = state.activeTasks[notification.token]?.order ?? state.nextOrder
        if state.activeTasks[notification.token] == nil {
          state.nextOrder += 1
        }
        state.activeTasks[notification.token] = ActiveTask(
          order: order, title: begin.title, message: begin.message)
      case .report(let report):
        guard var existing = state.activeTasks[notification.token] else { return }
        if let message = report.message {
          existing.message = message
        }
        state.activeTasks[notification.token] = existing
      case .end:
        state.activeTasks.removeValue(forKey: notification.token)
        state.createdTokens.remove(notification.token)
      }
    }
  }

  /// Returns a point-in-time readiness snapshot combining tracked tasks with
  /// the server's advertised `IndexedCapabilities`.
  func readiness(capabilities: IndexedCapabilities = IndexedCapabilities()) -> IndexReadiness {
    let tasks = state.withLock { state in
      state.activeTasks.values
        .sorted { $0.order < $1.order }
        .map(\.description)
    }
    return IndexReadiness(
      state: tasks.isEmpty ? .idle : .indexing,
      activeTasks: tasks,
      capabilities: capabilities)
  }
}

extension IndexedCapabilities {
  /// Extracts indexed navigation capabilities from LSP `ServerCapabilities`.
  init(serverCapabilities: ServerCapabilities) {
    self.init(
      references: serverCapabilities.referencesProvider?.isSupported ?? false,
      implementations: serverCapabilities.implementationProvider?.isSupported ?? false,
      workspaceSymbols: serverCapabilities.workspaceSymbolProvider?.isSupported ?? false)
  }
}
