import Foundation

public enum CommandEffect: String, Sendable, Equatable, CaseIterable {
  case writes, deletes, network, privilege
}

public struct CommandPart: Sendable, Equatable {
  public let code: String
  public let does: String
  public let effects: [CommandEffect]

  public init(code: String, does: String, effects: [CommandEffect]) {
    self.code = code
    self.does = does
    self.effects = effects
  }

  /// `input` is the prepared input that was sent; `<code>` is checked against it (see `verbatim`).
  public init(section: SectionNode, input: String) {
    code = Self.verbatim(section.children.first { $0.name == "code" }?.text ?? "", in: input)
    does = section.children.first { $0.name == "does" }?.text ?? ""
    let words = (section.children.first { $0.name == "effects" }?.text ?? "")
      .lowercased().split { $0 == "," || $0.isWhitespace }
    effects = CommandEffect.allCases.filter { words.contains(Substring($0.rawValue)) }
  }

  /// Some models write `&`, `<`, `>` and quotes in `<code>` as XML entities although the prompt
  /// forbids it (`2&gt;&amp;1`, #307). The decoded text replaces the code only when the code is
  /// not a verbatim substring of the input and the decoded text is; a code that is already
  /// verbatim (including an input that itself contains `&amp;`) or that differs from the input in
  /// any other way is kept as the model wrote it.
  static func verbatim(_ code: String, in input: String) -> String {
    guard !input.contains(code) else { return code }
    let decoded = decodingXMLEntities(code)
    return decoded != code && input.contains(decoded) ? decoded : code
  }

  static let xmlEntities = [
    ("&amp;", "&"), ("&lt;", "<"), ("&gt;", ">"), ("&quot;", "\""), ("&apos;", "'"),
  ]

  /// One left-to-right pass over the five predefined XML entities, so `&amp;lt;` becomes `&lt;`.
  static func decodingXMLEntities(_ text: String) -> String {
    var result = ""
    var rest = Substring(text)
    while let ampersand = rest.firstIndex(of: "&") {
      result += rest[..<ampersand]
      rest = rest[ampersand...]
      if let (entity, character) = xmlEntities.first(where: { rest.hasPrefix($0.0) }) {
        result += character
        rest = rest.dropFirst(entity.count)
      } else {
        result += "&"
        rest = rest.dropFirst()
      }
    }
    return result + rest
  }
}

/// The first layout boundary in the cumulative snapshot also decides all subsequent snapshots.
public struct ExplainTranslationDisplay: Sendable, Equatable {
  public let decided: Bool
  public let text: String

  public static func decide(
    _ snapshot: SectionsSnapshot, input: String, format: ExplainFormat, settings: ExplainSettings
  ) -> Self {
    if case .code(let code) = format {
      guard settings.translates, code.hasProse else { return Self(decided: true, text: "") }
      for node in snapshot.sections {
        switch node.name {
        case "plain", "terms": return Self(decided: true, text: "")
        case "translation":
          guard node.isClosed else { return Self(decided: snapshot.isFinished, text: "") }
          let copy = TranslationCopyCheck.isCopy(
            ExplainFormat.unfenced(node.text),
            ofFolded: TranslationCopyCheck.fold(ExplainFormat.unfenced(code.text)))
          return Self(decided: true, text: copy ? "" : node.text)
        default: break
        }
      }
      return Self(decided: snapshot.isFinished, text: "")
    }
    if settings.translates || format == .command {
      return Self(
        decided: true, text: snapshot.sections.first { $0.name == "translation" }?.text ?? "")
    }
    var source: SectionNode?
    for node in snapshot.sections {
      switch node.name {
      case "source" where source == nil: source = node
      case "plain", "terms":
        if source != nil { return Self(decided: true, text: "") }
      case "translation" where node.isClosed:
        let trim = CharacterSet.whitespacesAndNewlines.union(.punctuationCharacters)
        guard source?.isClosed == true,
          source?.text.trimmingCharacters(in: trim).lowercased() == "native", !node.text.isEmpty
        else { return Self(decided: true, text: "") }
        if let codes = LanguageScripts.codes(for: settings.nativeLanguage),
          codes.isSubset(of: LanguageScripts.cjk), !LanguageScripts.containsLetter(input, in: codes)
        {
          return Self(decided: true, text: "")
        }
        let pair = ExplainRunner.Punctuation(settings, schema: .explainQuickPlain, input: input)
          .pair
        let normalized = CJKPunctuation.choose(pair, for: input)?.normalizing(input) ?? input
        let copy = TranslationCopyCheck.isCopy(
          node.text, ofFolded: TranslationCopyCheck.fold(normalized))
        return Self(decided: true, text: copy ? "" : node.text)
      default: break
      }
    }
    return Self(decided: snapshot.isFinished, text: "")
  }
}

public struct ExplainSections: Sendable, Equatable {
  public struct Term: Sendable, Equatable {
    public let word: String
    public let ipa: String?
    public let meaning: String
    public let here: String
  }
  public let translation: String
  public let plain: String
  public let terms: [Term]
  public let command: [CommandPart]?

  public init(
    snapshot: SectionsSnapshot, input: String, format: ExplainFormat,
    settings: ExplainSettings = .init()
  ) {
    command = snapshot.sections.first { $0.name == "command" }?.children.map {
      CommandPart(section: $0, input: input)
    }
    translation =
      ExplainTranslationDisplay.decide(snapshot, input: input, format: format, settings: settings)
      .text
    plain = snapshot.sections.first { $0.name == "plain" }?.text ?? ""
    terms = Self.terms(in: snapshot)
  }

  /// The quick layer and document mode share the `<terms>` structure.
  static func terms(in snapshot: SectionsSnapshot) -> [Term] {
    (snapshot.sections.first { $0.name == "terms" }?.children ?? []).map { term in
      Term(
        word: term.children.first { $0.name == "word" }?.text ?? "",
        ipa: term.children.first { $0.name == "ipa" }?.text,
        meaning: term.children.first { $0.name == "meaning" }?.text ?? "",
        here: term.children.first { $0.name == "here" }?.text ?? "")
    }
  }
}

public struct ExplainQuick: Sendable, Equatable {
  /// Streaming/raw text remains available for display; only eligible results may be exported.
  public let snapshot: SectionsSnapshot
  public let eligibility: Eligibility
  public let subject: PreparedSubject
  public let usage: LLMUsage?
  var settings = ExplainSettings()
  public var copyRetried: Bool = false
  /// Available only after normal completion and structural validation.
  public var sections: ExplainSections? {
    eligibility == .eligible
      ? ExplainSections(
        snapshot: snapshot, input: subject.input, format: subject.format.using(settings),
        settings: settings) : nil
  }
}

public enum ExplainMode: String, Sendable, Equatable {
  case quick, document, digest
}

struct ExplainFieldDecoder {
  let input: String
  let decodesAll: Bool

  init(input: String) {
    self.input = input
    decodesAll = !CommandPart.xmlEntities.contains { input.contains($0.0) }
  }

  func prose(_ text: String) -> String {
    decodesAll ? CommandPart.decodingXMLEntities(text) : text
  }

  func copied(_ text: String) -> String {
    decodesAll ? prose(text) : CommandPart.verbatim(text, in: input)
  }

  func terms(_ snapshot: SectionsSnapshot) -> [ExplainSections.Term] {
    ExplainSections.terms(in: snapshot).map {
      ExplainSections.Term(
        word: copied($0.word), ipa: $0.ipa.map(prose),
        meaning: prose($0.meaning), here: prose($0.here))
    }
  }
}

public struct ExplainDocumentSections: Sendable, Equatable {
  public struct Part: Sendable, Equatable {
    public let heading: String
    public let plain: String
  }
  public let gist: String
  public let decisions: [String]
  public let parts: [Part]
  public let terms: [ExplainSections.Term]

  /// `input` is the document as sent. Models write `&`, `<`, `>` and quotes in every field as XML
  /// entities (#303 eval). When the document contains no entity text, every field is decoded;
  /// when it does, the model may be quoting it, so only headings and term words, which are copied
  /// from the document, are decoded, and only when that makes them verbatim (the `<code>` rule).
  /// Known limit: an answer that deliberately writes an entity about a document without any is
  /// decoded too. Public so streaming renderers can decode an in-progress snapshot the same way;
  /// part `i` here is child `i` of the snapshot's `<parts>`.
  public init(snapshot: SectionsSnapshot, input: String) {
    let decoder = ExplainFieldDecoder(input: input)
    gist = decoder.prose(snapshot.sections.first { $0.name == "gist" }?.text ?? "")
    decisions =
      snapshot.sections.first { $0.name == "decisions" }?.children.map { decoder.prose($0.text) }
      ?? []
    parts = (snapshot.sections.first { $0.name == "parts" }?.children ?? []).map { part in
      Part(
        heading: decoder.copied(part.children.first { $0.name == "heading" }?.text ?? ""),
        plain: decoder.prose(part.children.first { $0.name == "plain" }?.text ?? ""))
    }
    terms = decoder.terms(snapshot)
  }
}

public struct ExplainDocument: Sendable, Equatable {
  /// Global maximum in Swift Characters (`String.count`), matching the CLI input check.
  /// The per-preset effective limit is set by the platform verification note.
  public static let maximumCharacters = 60_000

  /// Streaming/raw text remains available for display; only eligible results may be exported.
  public let snapshot: SectionsSnapshot
  public let eligibility: Eligibility
  public let subject: PreparedSubject
  public let usage: LLMUsage?
  /// Available only after normal completion and structural validation.
  public var sections: ExplainDocumentSections? {
    eligibility == .eligible
      ? ExplainDocumentSections(snapshot: snapshot, input: subject.input) : nil
  }
}

public enum ExplainDeepSection: String, Sendable, Equatable, CaseIterable {
  case vocab, domain
  var schema: SectionSchema { self == .vocab ? .explainVocab : .explainDomain }
}

public struct ExplainTranslation: Sendable, Equatable {
  public let snapshot: SectionsSnapshot
  public let eligibility: Eligibility
  public let subject: PreparedSubject
  public let usage: LLMUsage?
}

public struct ExplainDeep: Sendable, Equatable {
  public let section: ExplainDeepSection
  public let snapshot: SectionsSnapshot
  public let eligibility: Eligibility
  public let subject: PreparedSubject
  public let usage: LLMUsage?
}

public struct ExplainAnswer: Sendable, Equatable {
  public let text: String
  public let eligibility: Eligibility
  public let usage: LLMUsage?

  /// A document-mode follow-up is asked for plain text, but a model sometimes answers in the first
  /// reading's tag format, starting with `<gist>` (#541: Haiku 5.5, 2 of 54 follow-ups). The panel
  /// shows follow-ups as Markdown, where the tags would be literal text, so in such an answer each
  /// document tag is replaced with Markdown: the gist as a paragraph, decisions and terms as list
  /// items, a `###` heading per part. Only the tags and the whitespace next to them change; other
  /// text, and tags of any other name, stay as written. Every other answer, and every answer in the
  /// other modes, is returned unchanged. While `streaming`, a prefix of the opening tag and a tag
  /// still being written at the end show as nothing yet. `document` is the document as sent
  /// (`forDocument()`): entities are decoded as in `ExplainDocumentSections`, only when it holds no
  /// entity text.
  public static func displayText(
    _ raw: String, mode: ExplainMode, document: String, streaming: Bool
  ) -> String {
    guard mode == .document else { return raw }
    let start = raw.drop { $0.isWhitespace }
    guard start.firstRange(of: Self.gistOpener) != nil else {
      return streaming && start.firstRange(of: Self.gistOpenerPrefix) != nil ? "" : raw
    }
    var text = raw
    if streaming, let partial = text.firstRange(of: Self.partialTag) {
      text.removeSubrange(partial)
    }
    // Whitespace just inside a document tag is layout (pretty-printed tags), not content.
    text = text.replacing(Self.spaceAfterOpening) { Self.group($0, 1) }
      .replacing(Self.spaceBeforeClosing) { Self.group($0, 1) }
    // A finished term becomes one list item; its fields are joined here, not by global cleanup.
    text = text.replacing(Self.term) { match in
      let body = Self.group(match, 1)
      var fields: [String: String] = [:]
      let rest = body.replacing(Self.termField) { field in
        fields[Self.group(field, 1)] = Self.group(field, 2).trimmingCharacters(
          in: .whitespacesAndNewlines)
        return ""
      }.trimmingCharacters(in: .whitespacesAndNewlines)
      var item = fields["word"].map { $0.isEmpty ? "" : "**\($0)**" } ?? ""
      if let ipa = fields["ipa"], !ipa.isEmpty { item += (item.isEmpty ? "" : " ") + ipa }
      var gloss = fields["meaning"] ?? ""
      if let here = fields["here"], !here.isEmpty {
        // Chinese and Japanese sentences follow a full stop without a space.
        let joins = gloss.isEmpty || gloss.last.map { "。！？".contains($0) } == true
        gloss += joins ? here : " " + here
      }
      if !gloss.isEmpty { item += item.isEmpty ? gloss : " — " + gloss }
      if !rest.isEmpty { item += (item.isEmpty ? "" : " ") + rest }
      return Self.separator(1) + (item.isEmpty ? "" : "- " + item) + Self.separator(1)
    }
    text = text.replacing(Self.documentTag) { match in
      let closing = !Self.group(match, 1).isEmpty
      switch Self.group(match, 2) {
      case "decision", "term": return closing ? Self.separator(1) : Self.separator(1) + "- "
      case "heading": return closing ? Self.separator(2) : Self.separator(2) + "### "
      case "word": return "**"
      case "ipa", "here", "meaning": return closing ? "" : " "
      default: return Self.separator(2)  // gist, decisions, parts, part, plain, terms
      }
    }
    // An empty decision, term or heading leaves no bare `-` or `###`.
    text = text.replacing(Self.emptyMark) { Self.group($0, 1) }
    // Whitespace around the marks becomes the widest break they ask for; the text's own
    // whitespace elsewhere is untouched.
    text = text.replacing(Self.separatorRun) { match in
      let widest = match.output[0].substring.map { $0.filter(\.isNumber).max() } ?? nil
      return widest == "1" ? "\n" : "\n\n"
    }
    text = text.trimmingCharacters(in: .whitespacesAndNewlines)
    return ExplainFieldDecoder(input: document).prose(text)
  }

  private static func separator(_ lines: Int) -> String { "\u{1}\(lines)\u{1}" }

  private static func group(_ match: Regex<AnyRegexOutput>.Match, _ index: Int) -> String {
    match.output[index].substring.map(String.init) ?? ""
  }

  private static let tagNames =
    "gist|decisions|decision|parts|part|heading|plain|terms|term|word|ipa|meaning|here"
  // Regex is not Sendable; these are immutable and only read.
  /// `<gist>` as the parser accepts it, including `<gist >` and `<gist">` (#439).
  nonisolated(unsafe) private static let gistOpener = try! Regex(#"^<\s*gist[\s"']*>"#)
  nonisolated(unsafe) private static let gistOpenerPrefix = try! Regex(
    #"^(?:<(?:\s*(?:g(?:i(?:s(?:t[\s"']*)?)?)?)?)?)?$"#)
  nonisolated(unsafe) private static let partialTag = try! Regex(#"<\s*/?\s*[A-Za-z]*[\s"']*$"#)
  nonisolated(unsafe) private static let spaceAfterOpening = try! Regex(
    #"(<\s*(?:"# + tagNames + #")[\s"']*>)\s+"#)
  nonisolated(unsafe) private static let spaceBeforeClosing = try! Regex(
    #"\s+(<\s*/\s*(?:"# + tagNames + #")[\s"']*>)"#)
  nonisolated(unsafe) private static let term = try! Regex(
    #"<\s*term[\s"']*>((?:(?!<\s*term[\s"']*>).)*?)<\s*/\s*term[\s"']*>"#
  ).dotMatchesNewlines()
  nonisolated(unsafe) private static let termField = try! Regex(
    #"<\s*(word|ipa|meaning|here)[\s"']*>(.*?)<\s*/\s*\1[\s"']*>"#
  ).dotMatchesNewlines()
  nonisolated(unsafe) private static let documentTag = try! Regex(
    #"<\s*(/?)\s*("# + tagNames + #")[\s"']*>"#)
  nonisolated(unsafe) private static let emptyMark = try! Regex(
    #"(\x{1}\d\x{1})(?:- |### )(?=\s*(?:\x{1}|$))"#)
  nonisolated(unsafe) private static let separatorRun = try! Regex(#"\s*(?:\x{1}\d\x{1}\s*)+"#)
}

public struct ExplainConversation: Sendable, Equatable {
  public struct Round: Sendable, Equatable {
    public var question: String
    public var answer: String
    public init(question: String, answer: String) {
      self.question = question
      self.answer = answer
    }
  }
  public let subject: PreparedSubject
  /// Raw text of the initial result, either quick or document mode.
  public let quickResult: String
  public var rounds: [Round]

  public init(subject: PreparedSubject, quickResult: String, rounds: [Round] = []) {
    self.subject = subject
    self.quickResult = quickResult
    self.rounds = rounds
  }
}

public enum ExplainUpdate<Result: Sendable & Equatable>: Sendable, Equatable {
  case prepared(PreparedSubject)
  /// Follow-up uses rawText, with no parsed sections.
  case sections(SectionsSnapshot)
  case retrying(after: Duration, cause: LLMErrorCode)
  /// A copied session translation was discarded. The quick request restarts without the conversation.
  case copyRetry
  case completed(Result)
}

public enum ExplainError: Error, Sendable, Equatable {
  case ineligibleQuick
}

public enum ExplainRunner {
  /// Preparation is yielded before calling the provider, including on failures or cancellation.
  /// As in RewriteRunner, provider errors complete with an incomplete result.
  public static func quick(
    subject: ExplainSubject, settings: ExplainSettings, provider: any LLMProvider,
    cancellation: LLMCancellation, glossaryStore: GlossaryStore? = nil
  ) -> AsyncThrowingStream<ExplainUpdate<ExplainQuick>, any Error> {
    quick(
      prepared: PreparedSubject(subject: subject, settings: settings), settings: settings,
      provider: provider,
      cancellation: cancellation, glossaryStore: glossaryStore)
  }

  /// Reuses the exact redacted windows; preparing them again could clip a boundary placeholder.
  public static func quick(
    prepared: PreparedSubject, settings: ExplainSettings, provider: any LLMProvider,
    cancellation: LLMCancellation, glossaryStore: GlossaryStore? = nil
  ) -> AsyncThrowingStream<ExplainUpdate<ExplainQuick>, any Error> {
    let prepared = prepared.withFormatSettings(settings).withGlossary(
      glossaryStore, settings: settings)
    let schema: SectionSchema =
      switch prepared.format {
      case .command: .explainCommand
      case .code: .explainCode
      case .text: settings.translates ? .explainQuick : .explainQuickPlain
      }
    return updates(prepared: prepared, cancellation: cancellation) { continuation in
      @Sendable func attempt(
        _ subject: PreparedSubject, token: LLMCancellation, check: TranslationCopyCheck? = nil
      ) async -> RunnerAttempt {
        await runAttempt(
          request: ExplainPrompt.quick(subject: subject, settings: settings), schema: schema,
          prepared: subject, languages: settings, provider: provider, cancellation: token,
          continuation: continuation, check: check)
      }

      let check = TranslationCopyCheck(prepared, schema: schema, settings: settings)
      if let child = check?.cancellation {
        cancellation.onCancel { [weak child] in child?.cancel() }
      }
      let first = await attempt(prepared, token: check?.cancellation ?? cancellation, check: check)
      if check?.copied == true, !cancellation.isCancelled {
        continuation.yield(.copyRetry)
        let retry = await attempt(prepared.withoutConversation(), token: cancellation)
        return ExplainQuick(
          snapshot: retry.snapshot, eligibility: retry.eligibility,
          subject: prepared, usage: LLMUsage.combinedUsage(first.usage, retry.usage),
          settings: settings, copyRetried: true)
      }
      return ExplainQuick(
        snapshot: first.snapshot, eligibility: first.eligibility, subject: prepared,
        usage: first.usage, settings: settings)
    }
  }

  public static func digest(
    prepared: PreparedSubject, settings: ExplainSettings, provider: any LLMProvider,
    cancellation: LLMCancellation, glossaryStore: GlossaryStore? = nil
  ) -> AsyncThrowingStream<ExplainUpdate<ExplainDigest>, any Error> {
    let subject = prepared.withGlossary(glossaryStore, settings: settings)
    return run(
      request: ExplainPrompt.digest(subject: subject, settings: settings),
      schema: .explainDigest, prepared: subject, languages: settings,
      provider: provider, cancellation: cancellation
    ) { ExplainDigest(subject: subject, attempt: $0) }
  }

  public static func document(
    subject: ExplainSubject, settings: ExplainSettings, provider: any LLMProvider,
    cancellation: LLMCancellation, glossaryStore: GlossaryStore? = nil
  ) -> AsyncThrowingStream<ExplainUpdate<ExplainDocument>, any Error> {
    document(
      prepared: PreparedSubject(subject: subject), settings: settings, provider: provider,
      cancellation: cancellation, glossaryStore: glossaryStore)
  }

  /// Yields and sends the same redacted, attachment-free subject, including when switching modes.
  public static func document(
    prepared: PreparedSubject, settings: ExplainSettings, provider: any LLMProvider,
    cancellation: LLMCancellation, glossaryStore: GlossaryStore? = nil
  ) -> AsyncThrowingStream<ExplainUpdate<ExplainDocument>, any Error> {
    let subject = prepared.forDocument().withGlossary(glossaryStore, settings: settings)
    return run(
      request: ExplainPrompt.document(subject: subject, settings: settings),
      schema: .explainDocument, prepared: subject, languages: settings,
      provider: provider, cancellation: cancellation
    ) {
      ExplainDocument(
        snapshot: $0.snapshot, eligibility: $0.eligibility, subject: subject, usage: $0.usage)
    }
  }

  /// An ineligible quick result throws ExplainError.ineligibleQuick without a provider call.
  public static func deep(
    _ section: ExplainDeepSection, from quick: ExplainQuick, settings: ExplainSettings,
    provider: any LLMProvider, cancellation: LLMCancellation
  ) -> AsyncThrowingStream<ExplainUpdate<ExplainDeep>, any Error> {
    guard quick.eligibility == .eligible else {
      return AsyncThrowingStream { $0.finish(throwing: ExplainError.ineligibleQuick) }
    }
    return run(
      request: ExplainPrompt.deep(section, subject: quick.subject, settings: settings),
      schema: section.schema, languages: settings, provider: provider,
      cancellation: cancellation
    ) {
      ExplainDeep(
        section: section, snapshot: $0.snapshot, eligibility: $0.eligibility,
        subject: quick.subject, usage: $0.usage)
    }
  }

  public static func translate(
    from quick: ExplainQuick, settings: ExplainSettings, provider: any LLMProvider,
    cancellation: LLMCancellation
  ) -> AsyncThrowingStream<ExplainUpdate<ExplainTranslation>, any Error> {
    guard quick.eligibility == .eligible else {
      return AsyncThrowingStream { $0.finish(throwing: ExplainError.ineligibleQuick) }
    }
    return run(
      request: ExplainPrompt.translation(subject: quick.subject, settings: settings),
      schema: .explainTranslation, languages: settings, provider: provider,
      cancellation: cancellation
    ) {
      ExplainTranslation(
        snapshot: $0.snapshot, eligibility: $0.eligibility, subject: quick.subject, usage: $0.usage)
    }
  }

  /// Reads but never modifies caller-owned history. Questions and prior answers are kept verbatim.
  public static func followUp(
    question: String, conversation: ExplainConversation, settings: ExplainSettings,
    mode: ExplainMode = .quick,
    provider: any LLMProvider, cancellation: LLMCancellation
  ) -> AsyncThrowingStream<ExplainUpdate<ExplainAnswer>, any Error> {
    run(
      request: ExplainPrompt.followUp(
        question: question, conversation: conversation, settings: settings, mode: mode),
      schema: nil, provider: provider, cancellation: cancellation
    ) {
      ExplainAnswer(
        text: ExplainAnswer.displayText(
          $0.snapshot.rawText, mode: mode, document: conversation.subject.forDocument().input,
          streaming: false),
        eligibility: $0.eligibility, usage: $0.usage)
    }
  }

  private static func filterTerms(
    _ snapshot: SectionsSnapshot, prepared: PreparedSubject?,
    schema: SectionSchema?
  ) -> SectionsSnapshot {
    guard let prepared, !prepared.glossary.isEmpty else { return snapshot }
    var copy = snapshot
    let decodesWords = schema == .explainDocument || schema == .explainDigest
    for index in copy.sections.indices where copy.sections[index].name == "terms" {
      copy.sections[index].children.removeAll { term in
        var word = term.children.first { $0.name == "word" }?.text ?? ""
        if decodesWords {
          word =
            CommandPart.xmlEntities.contains { prepared.input.contains($0.0) }
            ? CommandPart.verbatim(word, in: prepared.input) : CommandPart.decodingXMLEntities(word)
        }
        return prepared.glossary.contains { Glossary.isSameTerm(word, entry: $0) }
      }
    }
    return copy
  }

  /// Punctuation in Chinese or Japanese fields (#440, #482). Fields copied from the input (term
  /// words and their IPA, command code, document headings) keep the model's text; `<translation>` may be in either
  /// language of the pair (the model picks the direction), except a command's, which the prompt
  /// keeps in the native language; every other field is in the native language.
  struct Punctuation: Sendable {
    let native: CJKPunctuation?
    let pair: [CJKPunctuation]

    init(_ settings: ExplainSettings?, schema: SectionSchema?, input: String? = nil) {
      // An input holding entity text keeps `&quot;` as written, like `ExplainFieldDecoder`.
      let setsQuoteEntities = input.map { ExplainFieldDecoder(input: $0).decodesAll } ?? true
      func punctuation(_ language: String?) -> CJKPunctuation? {
        guard var punctuation = language.flatMap(CJKPunctuation.init(language:)) else { return nil }
        punctuation.setsQuoteEntities = setsQuoteEntities
        return punctuation
      }
      native = punctuation(settings?.nativeLanguage)
      let translation =
        schema == .explainCommand || schema == .explainCode
        ? [settings?.nativeLanguage] : [settings?.nativeLanguage, settings?.targetLanguage]
      pair = translation.compactMap(punctuation)
    }

    func apply(_ snapshot: SectionsSnapshot) -> SectionsSnapshot {
      guard !pair.isEmpty else { return snapshot }
      func normalized(_ node: SectionNode) -> SectionNode {
        var node = node
        let punctuation: CJKPunctuation? =
          switch node.name {
          case "word", "ipa", "code", "heading", "source": nil
          case "translation": CJKPunctuation.choose(pair, for: node.text)
          default: native
          }
        if let punctuation { node.text = punctuation.normalizing(node.text) }
        node.children = node.children.map(normalized)
        return node
      }
      var copy = snapshot
      copy.sections = copy.sections.map(normalized)
      return copy
    }
  }

  private static func run<Result: Sendable & Equatable>(
    request: LLMRequest, schema: SectionSchema?, prepared: PreparedSubject? = nil,
    languages: ExplainSettings? = nil, provider: any LLMProvider, cancellation: LLMCancellation,
    result: @escaping @Sendable (RunnerAttempt) -> Result
  ) -> AsyncThrowingStream<ExplainUpdate<Result>, any Error> {
    updates(prepared: prepared, cancellation: cancellation) { continuation in
      result(
        await runAttempt(
          request: request, schema: schema, prepared: prepared, languages: languages,
          provider: provider, cancellation: cancellation, continuation: continuation))
    }
  }

  private static func runAttempt<Result>(
    request: LLMRequest, schema: SectionSchema?, prepared: PreparedSubject?,
    languages: ExplainSettings?, provider: any LLMProvider, cancellation: LLMCancellation,
    continuation: AsyncThrowingStream<ExplainUpdate<Result>, any Error>.Continuation,
    check: TranslationCopyCheck? = nil
  ) async -> RunnerAttempt {
    let punctuation = Punctuation(languages, schema: schema, input: prepared?.input)
    @Sendable func filtered(_ snapshot: SectionsSnapshot) -> SectionsSnapshot {
      punctuation.apply(filterTerms(snapshot, prepared: prepared, schema: schema))
    }
    @Sendable func forward(_ snapshot: SectionsSnapshot) {
      continuation.yield(.sections(filtered(snapshot)))
    }
    let attempt = await RunnerAttempt.run(
      request: request, schema: schema, provider: provider, cancellation: cancellation,
      sections: { snapshot in
        if let check { check.receive(snapshot, forward: forward) } else { forward(snapshot) }
      },
      retrying: { after, cause in
        if check?.copied != true { continuation.yield(.retrying(after: after, cause: cause)) }
      })
    if !cancellation.isCancelled, let held = check?.held { forward(held) }
    return RunnerAttempt(
      snapshot: filtered(attempt.snapshot), eligibility: attempt.eligibility, usage: attempt.usage)
  }

  private static func updates<Result>(
    prepared: PreparedSubject?, cancellation: LLMCancellation,
    operation:
      @escaping @Sendable (AsyncThrowingStream<ExplainUpdate<Result>, any Error>.Continuation) async
      -> Result
  ) -> AsyncThrowingStream<ExplainUpdate<Result>, any Error> {
    let (stream, continuation) = AsyncThrowingStream<ExplainUpdate<Result>, any Error>.makeStream()
    if let prepared { continuation.yield(.prepared(prepared)) }
    startProducer(continuation, cancellation: cancellation) {
      continuation.yield(.completed(await operation(continuation)))
      continuation.finish()
    }
    return stream
  }
}
