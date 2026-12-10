import Foundation
import Testing

@testable import ParlanceCore

struct ExplainFormatTests {
  struct Sample: Decodable {
    let id: String
    let input: String
    let native: String
    let target: String
    let group: String
    let kind: String?
    let hasProse: Bool?
    let expected: String?
    let reason: String?
  }

  static func corpus() throws -> [Sample] {
    let url = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
      .appendingPathComponent("Fixtures/explain/format.json")
    return try JSONDecoder().decode([Sample].self, from: Data(contentsOf: url))
  }

  /// Samples whose comments only the language recognizer confirms as native. Linux has no
  /// recognizer, so they keep the comment translation there (CLI design §4).
  static let recognizerConfirmedNative: Set<String> = [
    "native-en-comments", "native-en-comments-latin-target", "native-en-comments-url",
    "native-zh-comments-ja-target", "native-ja-comment-zh-target",
  ]

  static func expectedHasProse(_ sample: Sample) -> Bool? {
    #if canImport(NaturalLanguage)
      return sample.hasProse
    #else
      if recognizerConfirmedNative.contains(sample.id) {
        #expect(sample.hasProse == false, "\(sample.id) is listed as recognizer-confirmed native")
        return true
      }
      return sample.hasProse
    #endif
  }

  @Test func labelledCorpus() throws {
    for sample in try Self.corpus() {
      let settings = ExplainSettings(targetLanguage: sample.target, nativeLanguage: sample.native)
      let format = ExplainFormat.detect(sample.input, settings: settings)
      if sample.group == "code" {
        guard case .code(let code) = format else {
          Issue.record("\(sample.id): expected code, got \(format)")
          continue
        }
        #expect(code.kind.rawValue == sample.kind, "\(sample.id)")
        #expect(code.hasProse == Self.expectedHasProse(sample), "\(sample.id)")
        #expect(code.text == sample.expected, "\(sample.id)")
        #expect(ExplainFormat.detect(code.text, settings: settings) == format, "\(sample.id)")
      } else {
        #expect(format == .text, "\(sample.id)")
        if sample.id.hasPrefix("review-") {
          let fallback = ExplainFormat.code(
            CodeInput(text: sample.input, kind: .source, hasProse: false)
          ).using(settings)
          guard case .code(let code) = fallback else {
            Issue.record("Expected code fallback")
            continue
          }
          #expect(
            code.hasProse, "\(sample.id): preserve the translation fallback if classification errs")
        }
        if sample.group == "missed" { #expect(sample.reason?.hasPrefix("Accepted limit:") == true) }
      }
    }
  }

  @Test func commandPrecedenceAndConservativeGutters() {
    #expect(
      ExplainFormat.detect("git diff --stat\ngit status --short", settings: .init()) == .command)
    for text in ["2 let a = 1\n1 let b = 2", "1 let a = 1\nlet b = 2"] {
      guard case .code(let code) = ExplainFormat.detect(text, settings: .init()) else {
        Issue.record("Expected code without stripping: \(text)")
        continue
      }
      #expect(code.text == text)
    }
  }

  @Test func preparationStripsBeforeRedactionAndCorrectionsReclassify() throws {
    let input = "12 let password = \"obviously-fake-password\"\n13 print(password)"
    let prepared = PreparedSubject(subject: .init(input: input, inputRedaction: .redact))
    #expect(
      prepared.input
        == Redactor.redact("let password = \"obviously-fake-password\"\nprint(password)").text)
    guard case .code(let code) = prepared.format else {
      Issue.record("Expected code")
      return
    }
    #expect(code.text == prepared.input)
    #expect(!code.text.contains("obviously-fake-password"))
    #expect(prepared.correcting("An ordinary sentence.").format == .text)
    #expect(prepared.forDocument().format == prepared.format)
  }

  @Test func codeSchemaAndDisplay() {
    let pure = "let count = 1\nprint(count)"
    let prose = "// Please try again\nlet count = 1"
    func snapshot(_ translation: String, closed: Bool = true) -> SectionsSnapshot {
      var parser = SectionStreamParser(schema: .explainCode)
      parser.feed("<translation>" + translation)
      if !closed { return parser.snapshot }
      parser.feed("</translation><plain>Explanation.</plain><terms></terms>")
      return parser.finish()
    }
    #expect(!snapshot("").isMalformed)
    #expect(SectionSchema.explainCode.tags[2] == SectionSchema.explainQuick.tags[2])
    for (input, translation, settings, expected) in [
      (pure, "Model wrote this anyway", ExplainSettings(), ""),
      (prose, "```swift\n\(prose)\n```", ExplainSettings(), ""),
      (
        prose, "```swift\n// 请重试\nlet count = 1\n```", ExplainSettings(),
        "```swift\n// 请重试\nlet count = 1\n```"
      ),
      (prose, "Translated", ExplainSettings(translates: false), ""),
    ] {
      #expect(
        ExplainTranslationDisplay.decide(
          snapshot(translation), input: input, format: .detect(input, settings: settings),
          settings: settings
        )
        .text == expected)
    }
    let pending = ExplainTranslationDisplay.decide(
      snapshot("```swift\n// Please", closed: false), input: prose,
      format: .detect(prose, settings: .init()), settings: .init())
    #expect(!pending.decided)
    #expect(pending.text.isEmpty)
  }

  @Test func runnerAcceptsEmptyTranslationWithoutRetry() async throws {
    let result = try await quickResult(
      subject: .init(input: "let count = 1\nprint(count)", inputRedaction: .keep),
      provider: MockProvider(scripts: [
        [
          .event(.text("<translation></translation><plain>Counts.</plain><terms></terms>")),
          .event(.finished(.stop)),
        ]
      ]))
    #expect(result.eligibility == .eligible)
    #expect(result.sections?.translation == "")
    #expect(!result.copyRetried)
  }
  @Test func preparedFormatUsesTheReadersSettings() async throws {
    let prepared = PreparedSubject(
      subject: .init(
        input: "// 文件不存在，需要退出\nlet count = 1", inputRedaction: .keep))
    let settings = ExplainSettings(targetLanguage: "zh-Hans", nativeLanguage: "en")
    let provider = MockProvider(scripts: [
      [
        .event(
          .text(
            "<translation></translation><plain>Counts.</plain><terms></terms>")),
        .event(.finished(.stop)),
      ]
    ])
    for try await update in ExplainRunner.quick(
      prepared: prepared, settings: settings,
      provider: provider, cancellation: LLMCancellation())
    {
      if case .prepared(let subject) = update {
        guard case .code(let code) = subject.format else {
          Issue.record("Expected code")
          return
        }
        #expect(code.hasProse)
      }
    }
  }

  /// Han letters alone do not make a comment the reader's own: a Japanese comment shares kanji
  /// with Chinese, and a Chinese one is not Japanese without kana.
  @Test(arguments: [
    ("zh-Hans", "// 設定を読み込んでからクライアントを作る", true),
    ("zh-Hans", "// 설정을 읽은 뒤 클라이언트를 만든다", true),
    ("zh-Hans", "// 读取设置后再创建客户端", false),
    ("ja", "// 读取设置后再创建客户端", true),
    ("ja", "// 設定を読み込んでからクライアントを作る", false),
  ])
  func commentsInAnotherLanguageWithHanKeepTheTranslation(
    native: String, comment: String, hasProse: Bool
  ) {
    let settings = ExplainSettings(targetLanguage: "en", nativeLanguage: native)
    let input = comment + "\nconst config = loadConfig()\nconst client = createClient(config)"
    guard case .code(let code) = ExplainFormat.detect(input, settings: settings) else {
      Issue.record("Expected code: \(comment)")
      return
    }
    #expect(code.hasProse == hasProse, "\(native): \(comment)")
  }

  @Test func numericOperandsAreNotGutters() {
    for (input, expected) in [
      ("100 + offset(),\n101 + offset(),", "100 + offset(),\n101 + offset(),"),
      (
        "1 => \"one\",\n2 => \"two\",\n3 => \"three\",",
        "1 => \"one\",\n2 => \"two\",\n3 => \"three\","
      ),
      ("1: \"one\",\n2: \"two\",", "1: \"one\",\n2: \"two\","),
      ("    100 * scale,\n    200 * scale,", "    100 * scale,\n    200 * scale,"),
      ("10 100 + offset,\n11 200 + offset,", "100 + offset,\n200 + offset,"),
      (
        "10 20 -let count = 1\n11 20 +let count = 2\n11 21 +print(count)",
        "-let count = 1\n+let count = 2\n+print(count)"
      ),
    ] {
      let subject = PreparedSubject(subject: .init(input: input, inputRedaction: .keep))
      guard case .code(let code) = subject.format else {
        Issue.record("Expected code: \(input)")
        continue
      }
      #expect(subject.input == expected)
      #expect(code.text == expected)
      #expect(!code.hasProse)
      #expect(ExplainFormat.detect(code.text, settings: .init()) == subject.format)
    }
  }

  @Test func shortProseKeepsTranslationFallback() {
    for kind in [CodeInput.Kind.source, .diff] {
      let code = CodeInput(text: "Request failed\nPlease try again", kind: kind, hasProse: false)
      guard case .code(let checked) = ExplainFormat.code(code).using(.init()) else {
        Issue.record("Expected code")
        continue
      }
      #expect(checked.hasProse)
    }
  }

  @Test func wordRunsKeepFallbackIndependentOfCodeSignals() {
    for kind in [CodeInput.Kind.source, .diff] {
      for (input, expected) in [
        ("feat(app): add quote box\nfix(core): strip gutters", true),
        ("Please retry;\nContact support;", true),
        ("Request failed.\nPlease retry.", true),
        ("Fix login bug;\nUpdate docs;", true),
        ("Thanks,\nAlex", true),
        ("return nil, err\nreturn data, nil", false),
        ("case idle\ncase busy", false),
        ("ID string\nWeight float64", false),
        ("parcel.items\nparcel.count", false),
        ("name: 'parcel',\nid: string", false),
        ("emit(please review changes)\nprint(x)", true),
        ("emit(don't forget parcels)\nprint(x)", true),
        ("emit(please\treview\tchanges)\nprint(x)", true),
        ("emit(please  review  changes)\nprint(x)", false),
        ("foo(Int Bool String)\nreturn nil, err", false),
        ("parcel.please review changes()\nreturn nil, err", false),
      ] {
        let format = ExplainFormat.code(CodeInput(text: input, kind: kind, hasProse: false))
        guard case .code(let code) = format.using(.init()) else {
          Issue.record("Expected code")
          continue
        }
        #expect(code.hasProse == expected, "\(kind): \(input)")
      }
    }
  }

  @Test func gitMetadataIsNotProse() {
    for metadata in [
      "new file mode 100644", "deleted file mode 100644", "old mode 100644", "new mode 100755",
      "similarity index 90%", "dissimilarity index 10%", "rename from a.swift", "rename to b.swift",
      "copy from a.swift", "copy to b.swift", "Binary files a/icon.png and b/icon.png differ",
      "\\ No newline at end of file",
    ] {
      let input = "@@ -1 +1 @@\n-let a = 1\n+let a = 2\n" + metadata
      guard case .code(let code) = ExplainFormat.detect(input, settings: .init()) else {
        Issue.record("Expected diff")
        continue
      }
      #expect(code.kind == .diff)
      #expect(!code.hasProse, "\(metadata)")
      #expect(ExplainFormat.detect(metadata + "\n" + metadata, settings: .init()) == .text)
    }
  }

  @Test func sourceProseCapDoesNotCountCommentsOrBraces() {
    for input in [
      "let count = 1\nPlease review",
      "let count = 1\nPlease review\nprint(count)",
      "// Explain the code\n// Another comment\n// More context\nlet count = 1\nPlease review\n{\n}\n{\n}\n{\n}",
    ] {
      #expect(ExplainFormat.detect(input, settings: .init()) == .text)
    }
  }

  @Test func invalidStatementPrefixesDoNotLoseNumericOperands() {
    for suffix in [
      "=>", ":", ",", ".", ")", "]", "=", "==", "*", "/", "%", "<", ">", "&", "|", "?",
    ] {
      let input = "1 \(suffix) parcel\n2 \(suffix) parcel"
      let subject = PreparedSubject(subject: .init(input: input, inputRedaction: .keep))
      #expect(subject.input == input)
    }
  }

  @Test func additionalTraceShapes() {
    for input in [
      "  at pkg.Class.method(File.java:12)\n  at file.js:10:5",
      "  at fn (file.js:10:5)\n  at file.js:11:6",
      "from path/file.rb:12:in `read'\nfrom path/file.rb:13:in `main'",
      "0  Parcel  0xabc123 read + 4\n1  Parcel  0xdef123 main + 8",
      "at src/parcel.rs:12\nat src/main.rs:13",
      "at readParcel:12:3\nat main:13:4",
    ] {
      guard case .code(let code) = ExplainFormat.detect(input, settings: .init()) else {
        Issue.record("Expected trace: \(input)")
        continue
      }
      #expect(code.kind == .trace)
    }
  }

  @Test(arguments: [false, true]) func redactedCodeKeepsItsDisplayFormat(translates: Bool)
    async throws
  {
    let settings = ExplainSettings(translates: translates)
    let prepared = PreparedSubject(
      subject: .init(
        input:
          "TOKEN=\"-----BEGIN RSA PRIVATE KEY-----\nFAKE body\n-----END RSA PRIVATE KEY-----\"",
        inputRedaction: .redact)
    ).withFormatSettings(settings)
    #expect(prepared.input == "TOKEN=\"[REDACTED]\"")
    let provider = MockProvider(scripts: [
      [
        .event(
          .text(
            "<translation>Should stay hidden</translation><plain>Explained.</plain><terms></terms>")
        ), .event(.finished(.stop)),
      ]
    ])
    for try await update in ExplainRunner.quick(
      prepared: prepared, settings: settings, provider: provider, cancellation: LLMCancellation())
    {
      if case .completed(let result) = update {
        #expect(result.eligibility == .eligible)
        #expect(result.sections?.translation == "")
        let display = ExplainTranslationDisplay.decide(
          result.snapshot, input: result.subject.input, format: result.subject.format,
          settings: settings)
        #expect(display.decided)
        #expect(display.text.isEmpty)
      }
    }
  }

  @Test func omittedTranslationDecidesAtLayoutBoundary() {
    let input = "// Please try again\nlet count = 1"
    for boundary in ["<plain>", "<terms>"] {
      var parser = SectionStreamParser(schema: .explainCode)
      parser.feed(boundary)
      let display = ExplainTranslationDisplay.decide(
        parser.snapshot, input: input, format: .detect(input, settings: .init()), settings: .init())
      #expect(display.decided)
      #expect(display.text.isEmpty)
      parser.feed(boundary == "<plain>" ? "Explanation.</plain>" : "</terms>")
      parser.feed("<translation>Late translation</translation>")
      #expect(
        ExplainTranslationDisplay.decide(
          parser.snapshot, input: input, format: .detect(input, settings: .init()),
          settings: .init()
        ).text.isEmpty)
    }
  }

  @Test func flagsAreNotSQLComments() {
    for (input, prose) in [
      ("invoke(--target language)\ninvoke(--native language)", false),
      ("let count = 1 -- Please try again\nprint(count)", true),
      ("-- Please try again\nSELECT id FROM parcels;", true),
    ] {
      guard case .code(let code) = ExplainFormat.detect(input, settings: .init()) else {
        Issue.record("Expected code: \(input)")
        continue
      }
      #expect(code.hasProse == prose)
    }
  }

  @Test(arguments: ["", "text", "markdown", "python"]) func fencesRequireCodeBodies(info: String) {
    for body in [
      "", "Hi Sam,\nPlease review the release.", "- Fix crash on launch\n- Add dark mode",
    ] {
      #expect(ExplainFormat.detect("```\(info)\n\(body)\n```", settings: .init()) == .text)
    }
    for (body, kind) in [
      ("let count = 1\nprint(count)", CodeInput.Kind.source),
      ("-let count = 1\n+let count = 2", .diff),
      ("@@ -1 +1 @@\n-Request failed\n+Please try again", .diff),
      ("at parcel.js:10:5\nat main.js:12:3", .trace),
      ("{\n  \"count\": 1\n}", .source),
    ] {
      let input = "```\(info)\n\(body)\n```"
      guard case .code(let code) = ExplainFormat.detect(input, settings: .init()) else {
        Issue.record("Expected fenced code: \(input)")
        continue
      }
      #expect(code.kind == kind)
      #expect(code.text == input)
      #expect(ExplainFormat.detect(code.text, settings: .init()) == .code(code))
    }
  }

  /// Regex search matches whole Characters on every platform: a combining mark belongs to the
  /// letter or digit before it, and "\r\n" is one Character that `$` and `:` do not split.
  /// The patterns are the identifier, call, assignment, label, stack-frame and gutter patterns
  /// of `ExplainFormat`.
  @Test(
    arguments: [
      (#"^[\p{L}_$][\p{L}\p{N}_$]*$"#, "e\u{301}", "e\u{301}"),
      (#"^[\p{L}_$][\p{L}\p{N}_$]*$"#, "FOO\u{301}", "FOO\u{301}"),
      (#"^[\p{L}_$][\p{L}\p{N}_$]*$"#, "សួស្តី", "សួស្តី"),
      (#"^\.?[\p{L}_$][\p{L}\p{N}_$]*\("#, "foo\u{301}(", "foo\u{301}("),
      (#"^\.?[\p{L}_$][\p{L}\p{N}_$]*\("#, "foo(\u{301}", nil),
      (#"^[\p{L}_$][\p{L}\p{N}_$]*\s*=\s*"#, "e\u{301}x = 1", "e\u{301}x = "),
      (#"^(?:else|try|finally|default):$"#, "default:\r\n", nil),
      (#"^[\w.$]+\([^)]*\)$"#, "foo()\r\n", nil),
      (#"^(?:-\s+)?[\w-]+:\s*(?:[\w./-]+)?$"#, "else:\u{301}", nil),
      (#"^\d{1,6}[ \t]+"#, "42\u{301} foo", "42\u{301} "),
      (#"^\d{1,6}[ \t]+"#, "42 \u{301}foo", nil),
    ] as [(String, String, String?)])
  func searchMatchesWholeCharacters(_ pattern: String, _ input: String, _ expected: String?) {
    #expect(TextRegex.firstRange(of: pattern, in: input).map { String(input[$0]) } == expected)
  }

  /// The same search inside `detect`: identifiers, assignments and numbers that carry a
  /// combining mark are still code.
  @Test(arguments: [
    "foo\u{301}()\nbar\u{301}()", "x\u{301} = 1\ny\u{301} = 2", "42\u{301} foo()\n43\u{301} bar()",
  ])
  func detectMatchesWholeCharacters(_ input: String) {
    let settings = ExplainSettings(targetLanguage: "en", nativeLanguage: "zh-Hans")
    #expect(
      ExplainFormat.detect(input, settings: settings)
        == .code(CodeInput(text: input, kind: .source, hasProse: false)))
  }

  /// `NSRegularExpression` matches code points, so a match can end before a combining mark:
  /// after a word, after a gutter's separator, or after a closing quote. Every platform turns
  /// such a match into the same `String` range.
  @Test(
    arguments: [
      // The word scan.
      (
        "e\u{301}()\nf\u{301}()",
        ExplainFormat.code(
          CodeInput(text: "e\u{301}()\nf\u{301}()", kind: .source, hasProse: false))
      ),
      // The gutter scan.
      ("1 \u{301}foo()\n2 \u{301}bar()", .text),
      // The comment and literal scan.
      (
        "let s = \"hello world\"\u{301}\nprint(s)",
        .code(
          CodeInput(
            text: "let s = \"hello world\"\u{301}\nprint(s)", kind: .source, hasProse: true))
      ),
    ] as [(String, ExplainFormat)])
  func matchEndingBeforeACombiningMark(_ input: String, _ expected: ExplainFormat) {
    let settings = ExplainSettings(targetLanguage: "en", nativeLanguage: "zh-Hans")
    #expect(ExplainFormat.detect(input, settings: settings) == expected)
  }

  /// Pasted CRLF text splits into rows at every "\n" on every platform, so gutters are removed
  /// from each row and a fence around the whole selection is recognized.
  @Test(
    arguments: [
      // The gutter scan.
      (
        "1 foo()\r\n2 bar()\r\n",
        ExplainFormat.code(CodeInput(text: "foo()\r\nbar()\r\n", kind: .source, hasProse: false))
      ),
      // The fence: its body is judged without the fence.
      (
        "```swift\r\nlet x = 1\r\nprint(x)\r\n```",
        .code(
          CodeInput(
            text: "```swift\r\nlet x = 1\r\nprint(x)\r\n```", kind: .source, hasProse: false))
      ),
      ("~~~\r\nx = 1\r\n~~~", .text),
    ] as [(String, ExplainFormat)])
  func crlfRowsSplitAtEveryLineFeed(_ input: String, _ expected: ExplainFormat) {
    let settings = ExplainSettings(targetLanguage: "en", nativeLanguage: "zh-Hans")
    #expect(ExplainFormat.detect(input, settings: settings) == expected)
  }
}
