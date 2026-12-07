import Foundation
import Testing

@testable import ParlanceCore

struct ExplainTranslationSwitchTests {
  let off = ExplainSettings(translates: false)
  let end = "<plain>解释</plain><terms></terms>"

  func snapshot(_ xml: String, finished: Bool = false) -> SectionsSnapshot {
    var parser = SectionStreamParser(schema: .explainQuickPlain)
    parser.feed(xml)
    return finished ? parser.finish() : parser.snapshot
  }

  @Test func optionalTranslationAndRequiredSections() {
    for middle in ["", "<translation></translation>"] {
      #expect(!snapshot("<source>other</source>" + middle + end, finished: true).isMalformed)
    }
    for xml in [end, "<source>other</source><terms></terms>", "<source> </source>" + end] {
      #expect(snapshot(xml, finished: true).isMalformed)
    }
  }

  @Test func streamingAndOutOfOrderDecisions() {
    func check(_ xml: String, _ decided: Bool, _ translation: String = "") {
      let display = ExplainTranslationDisplay.decide(
        snapshot(xml), input: "原文", format: .text, settings: off)
      #expect(display.decided == decided)
      #expect(display.text == translation)
    }
    check("<source>native", false)
    check("<source>other</source><translation>中文…", false)
    check("<source>native</source><translation>半句", false)
    check("<source>native</source><translation>complete</translation>", true, "complete")
    check("<source>native</source><plain>", true)
    check("<source>native</source><terms>", true)
    check("<source>native</source>" + end + "<translation>late</translation>", true)
    check("<translation>early</translation><source>native</source>", true)
  }

  @Test func nativeMarkerCopyAndScriptChecks() {
    for (source, input, translation, native, shows) in [
      ("other", "字", "word", "zh-Hans", false), ("unknown", "字", "word", "zh-Hans", false),
      (" Native. ", "some 字", "word", "zh-Hans", true),
      ("native", "字 &  词", "字 &amp; 词", "zh-Hans", false),
      ("native", "你好,朋友", "你好，朋友", "zh-Hans", false),
      ("native", "all English", "texte", "zh-Hans", false),
      ("native", "all English", "texte", "fr", true),
    ] {
      let xml = "<source>\(source)</source><translation>\(translation)</translation>"
      let display = ExplainTranslationDisplay.decide(
        snapshot(xml + end, finished: true), input: input, format: .text,
        settings: ExplainSettings(nativeLanguage: native, translates: false))
      #expect(display.text == (shows ? translation : ""))
    }
  }
}

extension ExplainTranslationSwitchTests {
  func subject(_ input: String) -> PreparedSubject {
    var subject = PreparedSubject(
      subject: ExplainSubject(
        input: input, context: .around(before: "before", after: "after"), inputRedaction: .keep))
    subject.glossary = [.init(target: "flag", native: "开关", added: "2026-01-01")]
    return subject
  }

  @Test func explainOnlyPromptAndUnchangedRequests() throws {
    let input = subject("A flag controls the rollout.")
    let on = ExplainSettings()
    let old = ExplainPrompt.quick(subject: input, settings: on)
    let plain = ExplainPrompt.quick(subject: input, settings: off)
    let system = try #require(plain.messages.first?.content)
    let native = ExplainPrompt.languageName(off.nativeLanguage)
    let target = ExplainPrompt.languageName(off.targetLanguage)
    #expect(system.contains("target-language input, explain in the native language"))
    #expect(!system.contains("Otherwise, when the input contains a table"))
    #expect(system.contains("the text inside <input> (nothing outside it counts)"))
    #expect(system.contains("native when it is mainly written in \(native)"))
    #expect(
      system.contains("only when <source> is native: the input itself translated into \(target)"))
    #expect(system.contains("then at most three\nshort sentences for the other key points"))
    #expect(
      system.hasSuffix(
        "Each term has word, meaning and here, and ends with </term> before the next <term> begins."
          + ExplainPrompt.inputRules
      ))
    #expect(
      plain.messages.last?.content
        == old.messages.last?.content.replacingOccurrences(
          of: "in <translation> and <plain>",
          with: "in <plain>, and in <translation> when you write one"
        ).replacingOccurrences(
          of: "\n\nWrite <translation> in Chinese, Simplified, the native language, unless the "
            + "input is itself written in Chinese, Simplified; then write it in English.",
          with: ""))
    let command = subject("git status --short")
    #expect(
      ExplainPrompt.quick(subject: command, settings: off)
        == ExplainPrompt.quick(subject: command, settings: on))
    #expect(
      ExplainPrompt.document(subject: input, settings: off)
        == ExplainPrompt.document(subject: input, settings: on))
    for section in ExplainDeepSection.allCases {
      #expect(
        ExplainPrompt.deep(section, subject: input, settings: off)
          == ExplainPrompt.deep(section, subject: input, settings: on))
    }
    let history = ExplainConversation(subject: input, quickResult: end)
    #expect(
      ExplainPrompt.followUp(question: "Why?", conversation: history, settings: off)
        == ExplainPrompt.followUp(question: "Why?", conversation: history, settings: on))
  }

  func quick(_ xml: String, finish: LLMFinishReason = .stop) async throws -> ExplainQuick {
    let provider = MockProvider(scripts: [[.event(.text(xml)), .event(.finished(finish))]])
    for try await update in ExplainRunner.quick(
      prepared: subject("原文"), settings: off,
      provider: provider, cancellation: LLMCancellation())
    {
      if case .completed(let quick) = update { return quick }
    }
    throw TestDeadline()
  }

  @Test func finishedIncompleteAndMalformedShareVisibility() async throws {
    for (source, translation, expected) in [
      ("other", "wrong", ""), ("native", "原文", ""), ("native", "word", "word"),
    ] {
      let xml = "<source>\(source)</source><translation>\(translation)</translation>"
      for (body, finish, eligibility) in [
        (xml + end, LLMFinishReason.stop, Eligibility.eligible),
        (xml + end, .length, .incomplete(.length)), (xml, .stop, .malformed),
      ] {
        let result = try await quick(body, finish: finish)
        #expect(result.eligibility == eligibility)
        let display = ExplainTranslationDisplay.decide(
          result.snapshot, input: result.subject.input, format: result.subject.format, settings: off
        )
        #expect(display.decided && display.text == expected)
        #expect(result.sections?.translation == (eligibility == .eligible ? expected : nil))
      }
    }
  }

  @Test func singleTranslationReusesSubjectAndRequiresEligibility() async throws {
    let quick = try await quick("<source>other</source>" + end)
    let provider = MockProvider(scripts: [
      [.event(.text("<translation>word</translation>")), .event(.finished(.stop))]
    ])
    let on = ExplainSettings()
    let request = ExplainPrompt.translation(subject: quick.subject, settings: off)
    let quickUser = try #require(
      ExplainPrompt.quick(subject: quick.subject, settings: on).messages.last?.content)
    #expect(quickUser.contains("Glossary:"))
    #expect(
      request.messages.last?.content
        == quickUser.replacingOccurrences(
          of:
            "Use these translations in <translation> and <plain>. Do not produce <term> cards for these terms.",
          with: "Use these translations in <translation>."))
    #expect(request.messages[0].content.hasPrefix("Translate the input."))
    let pair = ExplainPrompt.translation(
      subject: quick.subject,
      settings: ExplainSettings(targetLanguage: "fr", nativeLanguage: "ja", translates: false)
    ).messages[0].content.replacingOccurrences(of: "\n", with: " ")
    #expect(
      pair.contains("translate input in French, the target language, into Japanese, the native"))
    #expect(pair.contains("and input in Japanese into French."))
    #expect(pair.contains("translate it into Japanese, not into French."))
    #expect(!request.messages[0].content.contains("explain"))
    #expect(request.messages[0].content.contains("Otherwise, when the input contains a table"))
    var completed: [ExplainTranslation] = []
    for try await update in ExplainRunner.translate(
      from: quick, settings: off, provider: provider, cancellation: LLMCancellation())
    {
      if case .completed(let result) = update { completed.append(result) }
    }
    let result = try #require(completed.count == 1 ? completed.first : nil)
    #expect(result.eligibility == .eligible && result.subject == quick.subject)
    #expect(result.snapshot.sections.map(\.text) == ["word"])
    #expect(provider.recordedRequests == [request])
    let invalid = try await self.quick(end)
    await #expect(throws: ExplainError.ineligibleQuick) {
      for try await _ in ExplainRunner.translate(
        from: invalid, settings: off, provider: provider, cancellation: LLMCancellation())
      {}
    }
    #expect(provider.recordedRequests.count == 1)
    var parser = SectionStreamParser(schema: .explainTranslation)
    parser.feed("<translation> </translation>")
    #expect(parser.finish().isMalformed)
  }
}
