import CryptoKit
import Foundation
import LanguageServerProtocol

/// Target that receives LSP text document synchronization notifications.
protocol DocumentNotificationSink: Sendable {
  func sendDidOpen(uri: DocumentURI, version: Int, text: String)
  func sendDidChange(uri: DocumentURI, version: Int, text: String)
  func sendDidClose(uri: DocumentURI)
}

extension SourceKitSession: DocumentNotificationSink {
  func sendDidOpen(uri: DocumentURI, version: Int, text: String) {
    notify(
      DidOpenTextDocumentNotification(
        textDocument: TextDocumentItem(uri: uri, language: .swift, version: version, text: text)))
  }

  func sendDidChange(uri: DocumentURI, version: Int, text: String) {
    notify(
      DidChangeTextDocumentNotification(
        textDocument: VersionedTextDocumentIdentifier(uri, version: version),
        contentChanges: [TextDocumentContentChangeEvent(text: text)]))
  }

  func sendDidClose(uri: DocumentURI) {
    notify(DidCloseTextDocumentNotification(textDocument: TextDocumentIdentifier(uri)))
  }
}

/// Saved-file snapshot synchronized with the language server.
struct SynchronizedDocument: Equatable, Sendable {
  let uri: DocumentURI
  let version: Int
  let text: String
}

enum DocumentSyncError: Error, Equatable {
  case unreadableUTF8(String)
}

/// Owns open-document state and monotonic LSP versions for a single session.
actor DocumentStore {
  private struct OpenDocument {
    let uri: DocumentURI
    let version: Int
    let modificationDate: Date?
    let fileSize: UInt64?
    let contentHash: Data
    let text: String
  }

  private struct DocumentSnapshot: Sendable {
    let modificationDate: Date?
    let fileSize: UInt64?
    let contentHash: Data
    let text: String
  }

  private enum LoadOutcome: Sendable {
    case unchanged
    case loaded(DocumentSnapshot)
  }

  private let sink: any DocumentNotificationSink
  private var documents: [URL: OpenDocument] = [:]

  init(sink: any DocumentNotificationSink) {
    self.sink = sink
  }

  /// Synchronizes the saved file at `url` with the language server, returning its URI, version, and text.
  func synchronize(file url: URL) async throws -> SynchronizedDocument {
    let canonicalURL = url.standardizedFileURL.resolvingSymlinksInPath()
    let existing = documents[canonicalURL]
    let outcome = try await Self.loadIfChanged(
      url: canonicalURL, knownModificationDate: existing?.modificationDate,
      knownFileSize: existing?.fileSize)
    switch outcome {
    case .unchanged:
      if let current = documents[canonicalURL] {
        return SynchronizedDocument(uri: current.uri, version: current.version, text: current.text)
      }
      let snapshot = try await Self.loadSnapshot(url: canonicalURL)
      return apply(snapshot: snapshot, for: canonicalURL)
    case .loaded(let snapshot):
      return apply(snapshot: snapshot, for: canonicalURL)
    }
  }

  /// Closes a previously opened document if tracked.
  func close(file url: URL) {
    let canonicalURL = url.standardizedFileURL.resolvingSymlinksInPath()
    guard let existing = documents.removeValue(forKey: canonicalURL) else { return }
    sink.sendDidClose(uri: existing.uri)
  }

  /// Closes all tracked documents.
  func closeAll() {
    let open = documents.values
    documents.removeAll()
    for doc in open { sink.sendDidClose(uri: doc.uri) }
  }

  private func apply(snapshot: DocumentSnapshot, for canonicalURL: URL) -> SynchronizedDocument {
    if let current = documents[canonicalURL] {
      if current.contentHash == snapshot.contentHash {
        documents[canonicalURL] = OpenDocument(
          uri: current.uri, version: current.version, modificationDate: snapshot.modificationDate,
          fileSize: snapshot.fileSize, contentHash: current.contentHash, text: current.text)
        return SynchronizedDocument(uri: current.uri, version: current.version, text: current.text)
      }
      let nextVersion = current.version + 1
      sink.sendDidChange(uri: current.uri, version: nextVersion, text: snapshot.text)
      documents[canonicalURL] = OpenDocument(
        uri: current.uri, version: nextVersion, modificationDate: snapshot.modificationDate,
        fileSize: snapshot.fileSize, contentHash: snapshot.contentHash, text: snapshot.text)
      return SynchronizedDocument(uri: current.uri, version: nextVersion, text: snapshot.text)
    }
    let uri = DocumentURI(canonicalURL)
    let version = 1
    sink.sendDidOpen(uri: uri, version: version, text: snapshot.text)
    documents[canonicalURL] = OpenDocument(
      uri: uri, version: version, modificationDate: snapshot.modificationDate,
      fileSize: snapshot.fileSize, contentHash: snapshot.contentHash, text: snapshot.text)
    return SynchronizedDocument(uri: uri, version: version, text: snapshot.text)
  }

  @concurrent
  private static func loadIfChanged(
    url: URL, knownModificationDate: Date?, knownFileSize: UInt64?
  ) async throws -> LoadOutcome {
    let attributes = try FileManager.default.attributesOfItem(atPath: url.path)
    let modificationDate = attributes[.modificationDate] as? Date
    let fileSize = (attributes[.size] as? NSNumber)?.uint64Value
    if let knownModificationDate, let modificationDate,
      modificationDate == knownModificationDate, fileSize == knownFileSize
    {
      return .unchanged
    }
    return .loaded(
      try readSnapshot(url: url, modificationDate: modificationDate, fileSize: fileSize))
  }

  @concurrent
  private static func loadSnapshot(url: URL) async throws -> DocumentSnapshot {
    let attributes = try FileManager.default.attributesOfItem(atPath: url.path)
    let modificationDate = attributes[.modificationDate] as? Date
    let fileSize = (attributes[.size] as? NSNumber)?.uint64Value
    return try readSnapshot(url: url, modificationDate: modificationDate, fileSize: fileSize)
  }

  private static func readSnapshot(
    url: URL, modificationDate: Date?, fileSize: UInt64?
  ) throws -> DocumentSnapshot {
    let data = try Data(contentsOf: url)
    guard let text = String(data: data, encoding: .utf8) else {
      throw DocumentSyncError.unreadableUTF8(url.path)
    }
    let digest = Data(SHA256.hash(data: data))
    return DocumentSnapshot(
      modificationDate: modificationDate, fileSize: fileSize, contentHash: digest, text: text)
  }
}
