import Testing

@testable import ParlanceCore

/// #440: models writing Chinese or Japanese sometimes use the ASCII comma.
struct CJKPunctuationTests {
  @Test func chineseCommasNextToCJKBecomeFullWidth() {
    for (text, expected) in [
      ("不会新增第二条订单行,因为插入操作失败", "不会新增第二条订单行，因为插入操作失败"),
      ("随后事务回滚, 因此客户端重试", "随后事务回滚，因此客户端重试"),
      (
        "需要 `com.apple.testmanagerd.control`,而沙箱会阻止",
        "需要 `com.apple.testmanagerd.control`，而沙箱会阻止"
      ),
      ("使用 API,然后重试", "使用 API，然后重试"),
      ("沙箱,API 不可用", "沙箱，API 不可用"),
      ("末尾,", "末尾，"),
      // Latin or digits on both sides and code spans stay as written.
      ("共 1,000 条, a,b 与 x, y", "共 1,000 条，a,b 与 x, y"),
      ("运行 `sort -t, -k2,3 文件,输出`", "运行 `sort -t, -k2,3 文件,输出`"),
      ("用 ``字段,值`` 表示,然后", "用 ``字段,值`` 表示，然后"),
      ("```\n字段,值 ` 仍是代码,对\n```\n说明,完", "```\n字段,值 ` 仍是代码,对\n```\n说明，完"),
      ("Hello, world", "Hello, world"),
    ] {
      #expect(CJKPunctuation.normalizingCommas(text, language: "zh-Hans") == expected, "\(text)")
    }
    #expect(CJKPunctuation.normalizingCommas("訂單,因為", language: "zh-Hant") == "訂單，因為")
    // An unfinished span while streaming keeps protecting what follows it.
    #expect(CJKPunctuation.normalizingCommas("用 ``字段,值", language: "zh-Hans") == "用 ``字段,值")
  }

  @Test func japaneseUsesTheIdeographicComma() {
    #expect(
      CJKPunctuation.normalizingCommas("再試行しても,注文は一つだけ", language: "ja")
        == "再試行しても、注文は一つだけ")
  }

  @Test func otherLanguagesAreUnchanged() {
    for language in ["en", "ko", "ko-Hani", "fr", "de"] {
      let text = "주문,재시도 and 订单,重试"
      #expect(CJKPunctuation.normalizingCommas(text, language: language) == text)
    }
  }

  /// Replays every recorded explain reply (all with a Simplified Chinese native language).
  @Test func recordedExplainRepliesComeOutWithFullWidthCommas() async throws {
    let files = try EvalFiles.recordings(in: EvalFiles.fixtures.appendingPathComponent("recorded"))
      .filter { $0.lastPathComponent.hasPrefix("explain-") }
    #expect(!files.isEmpty)
    var translations: [String: String] = [:]
    for file in files {
      let recording = try EvalFiles.read(EvalRecording.self, from: file)
      let attempt = try #require(recording.attempts.last)
      let quick = try await explain(
        MockProvider(scripts: [attempt.events.map(\.step)]), input: recording.testCase.input)
      #expect(
        (quick.result.eligibility == .eligible) == recording.metrics.sectionsComplete,
        "\(file.path)")
      guard let sections = quick.result.sections else { continue }
      translations[
        file.deletingLastPathComponent().lastPathComponent + "/" + file.lastPathComponent] =
        sections.translation
      for text in [sections.translation, sections.plain]
        + sections.terms.flatMap({ [$0.meaning, $0.here] })
        + (sections.command ?? []).map(\.does)
      {
        #expect(
          CJKPunctuation.normalizingCommas(text, language: "zh-Hans") == text,
          "\(file.lastPathComponent): \(text)")
      }
    }
    // The recording that showed #440 (Claude wrote 「…control`,而沙箱」).
    let affected = try #require(translations["claude/explain-ex-12.json"])
    #expect(affected.contains("`com.apple.testmanagerd.control`，而沙箱会阻止这项权限。"))
    #expect(affected.contains("测试已通过，其中"))
  }

  @Test func explainFieldsUseTheirLanguagesComma() async throws {
    let reply = """
      <translation>订单行,因为插入失败</translation><plain>事务回滚,所以安全</plain><terms><term>\
      <word>字段,值</word><meaning>重试,再来一次</meaning><here>这里,指请求</here></term></terms>
      """
    let run = try await explain(
      MockProvider(scripts: [[.event(.text(reply)), .event(.finished(.stop))]]),
      settings: ExplainSettings(targetLanguage: "en", nativeLanguage: "zh-Hans"))
    let sections = try #require(run.result.sections)
    #expect(sections.translation == "订单行，因为插入失败")
    #expect(sections.plain == "事务回滚，所以安全")
    #expect(sections.terms.first?.word == "字段,值")
    #expect(sections.terms.first?.meaning == "重试，再来一次")
    #expect(sections.terms.first?.here == "这里，指请求")
    // Streaming snapshots show the same text as the result.
    let streamed = try #require(run.snapshots.last)
    #expect(streamed.sections.first?.text == "订单行，因为插入失败")
  }

  /// The model picks the translation's direction, so `<translation>` follows its own script.
  @Test func translationFollowsTheLanguageItIsWrittenIn() async throws {
    for (target, native, translation, expected) in [
      ("ja", "zh-Hans", "在庫,確認します", "在庫、確認します"),
      ("zh-Hans", "ja", "订单行,因为失败", "订单行，因为失败"),
      ("ja", "en", "在庫,確認します", "在庫、確認します"),
      ("en", "ja", "Stock, checked", "Stock, checked"),
      // Kana inside a code span does not make Chinese prose Japanese.
      ("ja", "zh-Hans", "运行 `かな`,然后退出", "运行 `かな`，然后退出"),
    ] {
      let reply = "<translation>\(translation)</translation><plain>p</plain><terms></terms>"
      let run = try await explain(
        MockProvider(scripts: [[.event(.text(reply)), .event(.finished(.stop))]]),
        settings: ExplainSettings(targetLanguage: target, nativeLanguage: native))
      #expect(run.result.sections?.translation == expected, "\(target)/\(native)")
    }
  }

  /// A command's `<translation>` is an overview in the native language (ExplainPrompt.commandFormat).
  @Test func commandTranslationUsesTheNativeComma() async throws {
    let reply = """
      <translation>列出 ステータス 文件,然后退出</translation><plain>p</plain><command><part>\
      <code>git status</code><does>显示状态</does></part></command><terms></terms>
      """
    let run = try await explain(
      MockProvider(scripts: [[.event(.text(reply)), .event(.finished(.stop))]]),
      input: "$ git status --short",
      settings: ExplainSettings(targetLanguage: "ja", nativeLanguage: "zh-Hans"))
    #expect(run.result.sections?.command != nil)
    #expect(run.result.sections?.translation == "列出 ステータス 文件，然后退出")
  }

  private func explain(
    _ provider: MockProvider, input: String = "subject",
    settings: ExplainSettings = ExplainSettings(nativeLanguage: "zh-Hans")
  ) async throws -> (result: ExplainQuick, snapshots: [SectionsSnapshot]) {
    try await bounded {
      var snapshots: [SectionsSnapshot] = []
      for try await update in ExplainRunner.quick(
        subject: ExplainSubject(input: input, inputRedaction: .redact), settings: settings,
        provider: provider, cancellation: LLMCancellation())
      {
        if case .sections(let snapshot) = update { snapshots.append(snapshot) }
        if case .completed(let result) = update { return (result, snapshots) }
      }
      throw TestDeadline()
    }
  }
}
