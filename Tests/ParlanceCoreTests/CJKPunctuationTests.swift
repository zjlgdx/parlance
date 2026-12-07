import Testing

@testable import ParlanceCore

/// #440, #482: models writing Chinese or Japanese sometimes use ASCII punctuation.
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
      #expect(CJKPunctuation.normalizing(text, language: "zh-Hans") == expected, "\(text)")
    }
    #expect(CJKPunctuation.normalizing("訂單,因為", language: "zh-Hant") == "訂單，因為")
    // An unfinished span while streaming keeps protecting what follows it.
    #expect(CJKPunctuation.normalizing("用 ``字段,值", language: "zh-Hans") == "用 ``字段,值")
  }

  /// #482: colons, semicolons, question and exclamation marks follow the comma's rule.
  @Test func chineseSeparatorsNextToCJKBecomeFullWidth() {
    for (text, expected) in [
      ("沙箱:一种隔离的运行环境", "沙箱：一种隔离的运行环境"),
      ("dry run: 干跑/预演", "dry run：干跑/预演"),
      ("先回滚; 再重试", "先回滚；再重试"),
      ("要不要合并?", "要不要合并？"),
      ("是 rebase 吗 ?", "是 rebase 吗？"),
      ("用 merge?还是 rebase", "用 merge?还是 rebase"),
      ("注意!缓存会失效", "注意！缓存会失效"),
      ("请确认 ;然后", "请确认；然后"),
      // Times, URLs, queries, English sentences and code keep ASCII.
      ("在 16:25 运行", "在 16:25 运行"),
      (
        "见 https://example.com/docs/cache?ttl=300 了解", "见 https://example.com/docs/cache?ttl=300 了解"
      ),
      ("原文 Is that what we want? 意思是", "原文 Is that what we want? 意思是"),
      ("如果 a != b 就退出", "如果 a != b 就退出"),
      ("运行 `a:b; c?` 后", "运行 `a:b; c?` 后"),
      ("比例 3:1 不变", "比例 3:1 不变"),
      // After a full-width closing mark, and through closing emphasis.
      ("throttle（節流）, delay（延遲）", "throttle（節流），delay（延遲）"),
      ("call an API (调用 API);rate limit", "call an API（调用 API）；rate limit"),
      ("- **近义词**: throttle", "- **近义词**：throttle"),
      ("- **English sentence**: the end", "- **English sentence**: the end"),
    ] {
      #expect(CJKPunctuation.normalizing(text, language: "zh-Hans") == expected, "\(text)")
    }
  }

  /// GB/T 15834 4.9: parentheses in Chinese prose are full-width, also around Latin text.
  @Test func parenthesesInChineseProseBecomeFullWidth() {
    for (text, expected) in [
      ("我们应该对搜索输入做防抖 (debounce) 处理", "我们应该对搜索输入做防抖（debounce）处理"),
      ("重试 (最多 5 次)", "重试（最多 5 次）"),
      ("(默认关闭) 会拒绝未知字段", "（默认关闭）会拒绝未知字段"),
      ("API (application interface)的缩写", "API (application interface)的缩写"),
      ("注意:so (that) 表示目的", "注意：so (that) 表示目的"),
      ("外层 (含 (内层) 说明) 结束", "外层（含（内层）说明）结束"),
      ("  (备注) 缩进保留", "  （备注）缩进保留"),
      ("* (备注) 是列表项", "* （备注）是列表项"),
      ("**debounce** (动词)", "**debounce**（动词）"),
      ("**防抖**(debounce) 是", "**防抖**（debounce）是"),
      ("*server load.* (减轻服务器负载)", "*server load.*（减轻服务器负载）"),
      // A call, a link target and a parenthesis away from Chinese keep ASCII.
      ("调用 retry(3) 后", "调用 retry(3) 后"),
      ("见 [文档](https://example.com/a_(b)) 说明", "见 [文档](https://example.com/a_(b)) 说明"),
      ("He said (quietly) yes", "He said (quietly) yes"),
      ("运行 `f(中文)` 之后", "运行 `f(中文)` 之后"),
      ("未闭合 (的括号", "未闭合 (的括号"),
    ] {
      #expect(CJKPunctuation.normalizing(text, language: "zh-Hans") == expected, "\(text)")
    }
  }

  /// Simplified Chinese quotes with “” (GB/T 15834 4.8), Traditional Chinese with 「」 (MOE
  /// 重訂標點符號手冊), Japanese with 「」 (jlreq 3.1).
  @Test func doubleQuotesTakeTheLanguagesMarks() {
    for (language, text, expected) in [
      ("zh-Hans", "与原文意思一致，但把\"间隔翻倍\"写得更具体", "与原文意思一致，但把“间隔翻倍”写得更具体"),
      (
        "zh-Hans", "- \"the tests is failing\" 应改为 \"the tests are failing\"。",
        "- “the tests is failing”应改为“the tests are failing”。"
      ),
      ("zh-Hans", "保留 \"检查\" 的语气", "保留“检查”的语气"),
      ("zh-Hant", "把\"間隔加倍\"寫得更具體", "把「間隔加倍」寫得更具體"),
      ("zh-TW", "把\"間隔加倍\"寫得", "把「間隔加倍」寫得"),
      ("ja", "\"setup\" と入力します", "「setup」と入力します"),
      ("zh-Hant", "他說：「按\"儲存\"鍵。」", "他說：「按『儲存』鍵。」"),
      // Marks inside code do not open or close a quotation.
      ("zh-Hant", "執行 `「` 後把\"儲存\"寫入", "執行 `「` 後把「儲存」寫入"),
      ("zh-Hant", "他說：「`」` 表示\"結束\"。」", "他說：「`」` 表示『結束』。」"),
      // English quotes, an unpaired mark and code keep ASCII.
      ("zh-Hans", "Click \"Save\" to continue", "Click \"Save\" to continue"),
      ("zh-Hans", "屏幕是 27\" 的", "屏幕是 27\" 的"),
      ("zh-Hans", "设置 `\"key\": \"值\"` 即可", "设置 `\"key\": \"值\"` 即可"),
      // Pairs never span lines.
      ("zh-Hans", "第一行\"开\n第二行\"关", "第一行\"开\n第二行\"关"),
    ] {
      #expect(
        CJKPunctuation.normalizing(text, language: language) == expected, "\(language) \(text)")
    }
  }

  /// Review of #482: entities, URLs, Markdown and mixed quotes.
  @Test func entitiesURLsAndMarkdownStayIntact() {
    for (text, expected) in [
      // Entities are decoded after this runs; `&quot;` is a quote mark.
      ("把&quot;重试&quot;改为指数退避", "把“重试”改为指数退避"),
      ("类型 Vec&lt;T&gt;是泛型", "类型 Vec&lt;T&gt;是泛型"),
      ("读&amp;amp;写,然后", "读&amp;amp;写，然后"),
      ("A &amp; 中文 & 英文", "A &amp; 中文 & 英文"),
      // URLs and Markdown syntax, also when they hold Chinese.
      (
        "见 https://zh.wikipedia.org/wiki/防抖?oldid=1 了解",
        "见 https://zh.wikipedia.org/wiki/防抖?oldid=1 了解"
      ),
      ("[文档](https://zh.wikipedia.org/wiki/防抖)说明", "[文档](https://zh.wikipedia.org/wiki/防抖)说明"),
      ("见![示意图](a.png)", "见![示意图](a.png)"),
      ("(见 https://example.com/a)", "（见 https://example.com/a）"),
      // Mixed straight and curly quotes, and an inch mark.
      ("“间隔翻倍\" 和 “重试\"", "“间隔翻倍” 和 “重试”"),
      ("\"间隔翻倍” 和 \"重试”", "“间隔翻倍” 和 “重试”"),
      ("屏幕是 27\" 的，\"开关\"", "屏幕是 27\" 的，“开关”"),
      ("写成 \"重试 3\" 次", "写成“重试 3”次"),
      // After a full-width or soon-to-be full-width mark, beside a code span, doubled marks.
      ("例如：\"abc\"。", "例如：“abc”。"),
      ("例如: \"abc\"", "例如：“abc”"),
      ("参数: `--force`", "参数：`--force`"),
      ("运行 `ls` (列出)", "运行 `ls`（列出）"),
      ("真的吗!?", "真的吗！？"),
      ("run (`中文`) now", "run (`中文`) now"),
      // Symbols English shares are not Chinese marks: an English sentence keeps its own.
      ("The temperature is 30° (warm).", "The temperature is 30° (warm)."),
      ("Great 👍 (recommended), €5 (net)", "Great 👍 (recommended), €5 (net)"),
      ("He said “yes” (twice)", "He said “yes” (twice)"),
      ("叫“防抖” (debounce) 的做法", "叫“防抖”（debounce）的做法"),
      ("当次数!=0时退出,用户?.name 与 列表!.map", "当次数!=0时退出，用户?.name 与 列表!.map"),
      ("使用 27\" 显示器和 32\" 显示器", "使用 27\" 显示器和 32\" 显示器"),
      ("把 \"词\" , 写 中 (词) ,写", "把“词”，写 中（词），写"),
      // Spaces before a separator, nesting, CRLF, and an escaped copy of the input.
      ("注意 : retry(3)", "注意：retry(3)"),
      ("先确认 ; then retry", "先确认；then retry"),
      ("他说：“按\"保存\"键。”", "他说：“按‘保存’键。”"),
      ("第一行\"开\r\n第二行\"关", "第一行\"开\r\n第二行\"关"),
      ("设置为 &quot;strict&quot;。", "设置为“strict”。"),
    ] {
      #expect(CJKPunctuation.normalizing(text, language: "zh-Hans") == expected, "\(text)")
    }
  }

  /// Document and digest fields are entity-decoded after normalising (#303); a `;` that ends an
  /// entity stays, so the text decodes.
  @Test func documentFieldsStillDecodeTheirEntities() async throws {
    let reply = """
      <gist>把&quot;重试&quot;改为指数退避,并用 Vec&lt;T&gt;存储&amp;回放</gist><decisions></decisions>\
      <parts><part><heading>Retry</heading><plain>失败时:最多 5 次</plain></part></parts><terms></terms>
      """
    let document = try await bounded {
      for try await update in ExplainRunner.document(
        subject: ExplainSubject(input: "## Retry\nRetries up to 5 times.", inputRedaction: .keep),
        settings: ExplainSettings(targetLanguage: "en", nativeLanguage: "zh-Hans"),
        provider: MockProvider(scripts: [[.event(.text(reply)), .event(.finished(.stop))]]),
        cancellation: LLMCancellation())
      {
        if case .completed(let result) = update { return result }
      }
      throw TestDeadline()
    }
    let sections = try #require(document.sections)
    #expect(sections.gist == "把“重试”改为指数退避，并用 Vec<T>存储&回放")
    #expect(sections.parts.first?.plain == "失败时：最多 5 次")
  }

  /// An input that holds entity text keeps entities as written (`ExplainFieldDecoder`), so a
  /// quoted `&quot;` example stays one.
  @Test func literalEntityInputKeepsQuoteEntities() async throws {
    let reply = """
      <gist>文档使用 &quot;你好&quot; 表示转义文本,其余照常</gist><decisions></decisions>      <parts><part><heading>Escaping</heading><plain>写作 &quot;你好&quot;:不要解码</plain></part></parts>      <terms></terms>
      """
    let document = try await bounded {
      for try await update in ExplainRunner.document(
        subject: ExplainSubject(
          input: "## Escaping\nWrite &quot;你好&quot; in attributes.", inputRedaction: .keep),
        settings: ExplainSettings(targetLanguage: "en", nativeLanguage: "zh-Hans"),
        provider: MockProvider(scripts: [[.event(.text(reply)), .event(.finished(.stop))]]),
        cancellation: LLMCancellation())
      {
        if case .completed(let result) = update { return result }
      }
      throw TestDeadline()
    }
    let sections = try #require(document.sections)
    #expect(sections.gist == "文档使用 &quot;你好&quot; 表示转义文本，其余照常")
    #expect(sections.parts.first?.plain == "写作 &quot;你好&quot;：不要解码")
  }

  @Test func japaneseSeparatorsBecomeFullWidth() {
    for (text, expected) in [
      ("本当に削除しますか?", "本当に削除しますか？"),
      ("設定: 既定値は 3 回", "設定：既定値は 3 回"),
      ("完了しました!次へ", "完了しました！次へ"),
      ("再試行 (最大 5 回) します", "再試行（最大 5 回）します"),
    ] {
      #expect(CJKPunctuation.normalizing(text, language: "ja") == expected, "\(text)")
    }
  }

  /// Running the rules on their own output changes nothing.
  @Test func normalizingIsIdempotent() {
    for text in [
      "\"a\" b \"中\" c \"", "中文 (x) , y", "把 \"间隔\" 写得 (更) 具体: 是吗?", "沙箱,API 不可用",
    ] {
      let once = CJKPunctuation.normalizing(text, language: "zh-Hans")
      #expect(CJKPunctuation.normalizing(once, language: "zh-Hans") == once, "\(text)")
    }
  }

  @Test func japaneseUsesTheIdeographicComma() {
    #expect(
      CJKPunctuation.normalizing("再試行しても,注文は一つだけ", language: "ja")
        == "再試行しても、注文は一つだけ")
  }

  @Test func otherLanguagesAreUnchanged() {
    for language in ["en", "ko", "ko-Hani", "fr", "de"] {
      let text = "주문,재시도 and 订单,重试: 是否(默认)?\"是\"!"
      #expect(CJKPunctuation.normalizing(text, language: language) == text)
    }
  }

  /// Replays every recorded explain reply (all with a Simplified Chinese native language).
  @Test func recordedExplainRepliesComeOutWithFullWidthPunctuation() async throws {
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
          CJKPunctuation.normalizing(text, language: "zh-Hans") == text,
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

/// #482: `pl fix` and the Write panel show gloss, notes and fixes in the native language; the
/// versions to paste keep the model's text.
struct RewritePunctuationTests {
  @Test func nativeFieldsTakeTheNativeMarksAndVersionsStay() async throws {
    for (native, gloss, expected) in [
      ("zh-Hans", "把\"间隔翻倍\"写得更具体: 意思不变", "把“间隔翻倍”写得更具体：意思不变"),
      ("zh-Hant", "把\"間隔加倍\"寫得更具體", "把「間隔加倍」寫得更具體"),
      ("ja", "\"retry\" を (最大 5 回) 実行しますか?", "「retry」を（最大 5 回）実行しますか？"),
      ("fr", "garder \"strict\" (défaut)", "garder \"strict\" (défaut)"),
    ] {
      let reply = """
        <best>Rename the "strict" flag (off by default), please: it confuses users!</best>\
        <gloss>\(gloss)</gloss><alts><alt><text>Rename "strict"; it's confusing?</text>\
        <note>\(gloss)</note></alt></alts><fixes><fix>\(gloss)</fix></fixes>
        """
      let (result, snapshots) = try await bounded {
        var snapshots: [SectionsSnapshot] = []
        for try await update in RewriteRunner.run(
          input: "plese rename the strict flag", settings: RewriteSettings(nativeLanguage: native),
          provider: MockProvider(scripts: [[.event(.text(reply)), .event(.finished(.stop))]]),
          cancellation: LLMCancellation())
        {
          if case .sections(let snapshot) = update { snapshots.append(snapshot) }
          if case .completed(let result) = update { return (result, snapshots) }
        }
        throw TestDeadline()
      }
      let sections = try #require(result.sections, "\(native)")
      #expect(result.bestEligibility == .eligible)
      #expect(
        sections.best == "Rename the \"strict\" flag (off by default), please: it confuses users!")
      #expect(sections.alts.first?.text == "Rename \"strict\"; it's confusing?")
      #expect(sections.gloss == expected, "\(native)")
      #expect(sections.alts.first?.note == expected, "\(native)")
      #expect(sections.fixes == [expected], "\(native)")
      let streamed = try #require(snapshots.last)
      #expect(streamed.sections.first { $0.name == "gloss" }?.text == expected, "\(native)")
    }
  }

  /// Snapshots are normalised on every chunk: a mark settles to its full-width form once the text
  /// that decides it has arrived, and never turns back.
  @Test func streamingNeverRevertsAMark() async throws {
    let gloss = "把 \"间隔翻倍\" 写得 (更) 具体: 意思不变? 是的"
    let reply = """
      <best>Make it async.</best><gloss>\(gloss)</gloss>\
      <alts><alt><text>Make it asynchronous.</text><note>n</note></alt></alts>
      """
    let (result, snapshots) = try await bounded {
      var snapshots: [SectionsSnapshot] = []
      for try await update in RewriteRunner.run(
        input: "plese make it async", settings: RewriteSettings(nativeLanguage: "zh-Hans"),
        provider: MockProvider(
          scripts: [reply.map { .event(.text(String($0))) } + [.event(.finished(.stop))]]),
        cancellation: LLMCancellation())
      {
        if case .sections(let snapshot) = update { snapshots.append(snapshot) }
        if case .completed(let result) = update { return (result, snapshots) }
      }
      throw TestDeadline()
    }
    let expected = "把“间隔翻倍”写得（更）具体：意思不变？是的"
    #expect(result.sections?.gloss == expected)
    var settled = Set<Character>()
    for snapshot in snapshots {
      let text = snapshot.sections.first { $0.name == "gloss" }?.text ?? ""
      for mark in "“”（）：？" where settled.contains(mark) {
        #expect(text.contains(mark), "\(mark) reverted in \(text)")
      }
      settled.formUnion(text.filter { "“”（）：？".contains($0) })
    }
    #expect(settled == Set("“”（）：？"))
  }

  /// A Chinese version written for a Japanese reader is pasted as the model wrote it.
  @Test func aChineseTargetVersionIsNotRewritten() async throws {
    let reply = """
      <best>请确认:重试(最多 5 次)</best><gloss>確認してください:再試行</gloss>\
      <alts><alt><text>请确认,然后重试</text><note>より丁寧:です</note></alt></alts>
      """
    let result = try await bounded {
      for try await update in RewriteRunner.run(
        input: "确认一下重试", settings: RewriteSettings(targetLanguage: "zh-Hans", nativeLanguage: "ja"),
        provider: MockProvider(scripts: [[.event(.text(reply)), .event(.finished(.stop))]]),
        cancellation: LLMCancellation())
      {
        if case .completed(let result) = update { return result }
      }
      throw TestDeadline()
    }
    let sections = try #require(result.sections)
    #expect(sections.best == "请确认:重试(最多 5 次)")
    #expect(sections.alts.first?.text == "请确认,然后重试")
    #expect(sections.gloss == "確認してください：再試行")
    #expect(sections.alts.first?.note == "より丁寧：です")
  }
}
