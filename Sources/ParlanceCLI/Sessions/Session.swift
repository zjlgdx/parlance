import ArgumentParser
import Foundation
import ParlanceCore

public struct Session: AsyncParsableCommand {
  public static let configuration = CommandConfiguration(
    commandName: "session", abstract: "Follow local agent sessions.", subcommands: [Watch.self])

  public init() {}

  struct Watch: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
      commandName: "watch",
      abstract: "Follow agent replies with explanations in an adjacent terminal.")

    @Argument(help: "Local session: claude, codex or pi, optionally followed by :ID.")
    var selection: String
    @Option(help: "Target language (BCP 47).") var target: String?
    @Option(help: "Native language (BCP 47).") var native: String?
    @Option(help: "Provider preset ID.") var provider: String?
    @Option(help: "Model ID.") var model: String?
    @OptionGroup var reasoning: ReasoningOptions
    @Flag(help: "Do not read or send the glossary.") var noGlossary = false
    @Flag(help: "Print the full translation, explanation and terms.") var full = false
    @Flag(help: "Disable color.") var noColor = false
    @Flag(help: "Keep the status line still.") var noAnimation = false
    @Flag(help: "Write request metadata to stderr.") var verbose = false
    @Flag(help: "Show the redacted text sent to the provider on stderr.") var showSent = false

    mutating func run() async throws {
      let environment = CLIEnvironment.current
      guard environment.stdoutIsTTY else {
        try CommandInput.fail("session watch requires a terminal on stdout.", environment)
      }
      let selection = try SessionInput.syntax(selection, positional: true, environment: environment)
      let config = try CLIConfiguration.load(environment)
      var resolved = try config.resolve(
        provider, model: model, reasoning: reasoning, environment: environment)
      // A digest is a few short lines, and the reader is waiting beside the agent: unless effort or
      // thinking was chosen, ask without thinking where the model allows it.
      if !full, !resolved.reasoning.isSet {
        var quick = resolved
        quick.reasoning.thinking = .off
        if quick.reasoningValidationError() == nil { resolved = quick }
      }
      resolved.apiKey = try await KeyLookup(
        preset: resolved.preset, baseURL: resolved.baseURL,
        command: config.providers?[resolved.preset.id]?.apiKeyCommand, environment: environment
      ).key(for: resolved)
      let binding = try SessionInput.select(selection, environment: environment)
      let file: SessionWatchFile
      do {
        var initial = try SessionWatchFile(binding: binding, environment: environment)
        try initial.read(environment: environment)
        file = initial
      } catch {
        try cliFail(66, "could not read the bound session file.", environment)
      }
      let id = SessionInput.diagnostic(binding.session.id, limit: 8)
      let started = SessionInput.time(binding.session.started)
      let prompts = file.parser.turns.filter { $0.prompt != nil }.count
      let columns = environment.watchColumns
      environment.stderr(
        TerminalWrap.wrap(
          "pl: watching \(binding.name) session \(id) (started \(started), prompts: \(prompts)).",
          columns: columns, indent: 4) + "\n")
      let providerName = RequestReporter.safeField(resolved.preset.id, key: resolved.apiKey)
      let modelName = RequestReporter.safeField(resolved.model, key: resolved.apiKey)
      environment.stderr(
        TerminalWrap.wrap(
          "pl: each completed reply\(binding.pinned ? "" : ", here and in sessions started here later,") is sent redacted to \(providerName) (\(modelName)) with up to 3,000 characters of earlier conversation\(full ? ", and for a one-line reply up to 900 characters of older lines that mention it" : ""). Ctrl-C to stop.",
          columns: columns, indent: 4) + "\n")
      RequestReporter.noteUnknownModel(resolved, environment: environment)
      var watcher = SessionWatcher(
        binding: binding, file: file, environment: environment, resolved: resolved,
        settings: ExplainSettings(
          targetLanguage: target ?? config.targetLanguage ?? "en",
          nativeLanguage: native ?? config.nativeLanguage ?? "zh-Hans",
          glossaryEnabled: !noGlossary && (config.glossary ?? true)),
        noColor: noColor, verbose: verbose, showSent: showSent, full: full,
        animated: !noAnimation)
      try await watcher.run()
    }
  }
}
