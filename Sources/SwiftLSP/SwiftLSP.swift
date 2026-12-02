import ArgumentParser

@main
struct SwiftLSP: AsyncParsableCommand {
  static let clientVersion = "0.1.0-dev"
  static let configuration = CommandConfiguration(
    commandName: "swift-lsp",
    abstract: "Read-only Swift navigation through SourceKit-LSP.",
    version: clientVersion,
    subcommands: [
      DefinitionCommand.self,
      HoverCommand.self,
      SymbolsCommand.self,
      StatusCommand.self,
      StopCommand.self,
      WorkerCommand.self,
    ]
  )

  mutating func run() async throws {
    throw CleanExit.helpRequest()
  }
}
