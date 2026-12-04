import Testing

@testable import ParlanceCore

/// #468: the translating quick layer and Cmd-3 name the language of <translation> after the input.
struct ExplainTranslationDirectionTests {
  let zh = ExplainSettings(targetLanguage: "en", nativeLanguage: "zh-Hans")
  let rule =
    "\n\nWrite <translation> in Chinese, Simplified, the native language, unless the input is itself "
    + "written in Chinese, Simplified; then write it in English."
  let third =
    "\n\nThe input is written in neither Chinese, Simplified nor English: write <translation> in "
    + "Chinese, Simplified, the native language."

  func subject(_ input: String, conversation: Bool = false) -> PreparedSubject {
    PreparedSubject(
      subject: ExplainSubject(input: input, inputRedaction: .redact, conversation: conversation))
  }

  func user(_ request: LLMRequest) -> String { request.messages.last?.content ?? "" }

  @Test func translatingRequestsNameTheLanguage() {
    for input in [
      "Make this API's timeout configurable.", "Rends ce délai configurable.", "把超时时间改成可配置。",
      // A few words of another script in native text leave it to the rule.
      "这个词在日文里写作「ひらがな」。",
    ] {
      let quick = ExplainPrompt.quick(subject: subject(input), settings: zh)
      #expect(user(quick).hasSuffix(rule), "\(input)")
      let oneOff = ExplainPrompt.translation(subject: subject(input), settings: zh)
      #expect(user(oneOff).hasSuffix(rule))
      // The one-off translation also names the direction in its placeholder; the quick layer
      // keeps the judged one.
      #expect(
        oneOff.messages[0].content.contains(
          "<translation>the input translated into Chinese, Simplified; only input in Chinese, "
            + "Simplified is translated into English</translation>"))
      #expect(quick.messages[0].content.contains("translation in the direction judged above"))
    }
    for input in [
      "このAPIのタイムアウトを設定可能にしてください。", "이 API의 시간 제한을 설정할 수 있게 해 주세요.",
      "Сделайте тайм-аут этого API настраиваемым.",
    ] {
      #expect(user(ExplainPrompt.quick(subject: subject(input), settings: zh)).hasSuffix(third))
      #expect(
        user(ExplainPrompt.translation(subject: subject(input), settings: zh)).hasSuffix(third))
    }
  }

  @Test func requestsWithoutATranslationAreUnchanged() {
    var off = zh
    off.translates = false
    let input = "Rends ce délai configurable."
    for request in [
      ExplainPrompt.quick(subject: subject(input), settings: off),
      ExplainPrompt.quick(subject: subject("git rebase -i HEAD~3"), settings: zh),
    ] {
      #expect(!user(request).contains("<translation> in"))
      #expect(!user(request).contains("write <translation>"))
    }
    // A conversation subject whose direction is stated keeps only that line (#457).
    let stated = user(
      ExplainPrompt.quick(
        subject: subject("Retry with backoff.", conversation: true), settings: zh))
    #expect(stated.contains("Answer in Chinese, Simplified, the native language"))
    #expect(!stated.contains("write <translation>"))
    // Conversation subjects, with the direction stated or not, keep the quick layer's
    // placeholder and user message in the one-off translation too.
    for (input, placeholder) in [
      // The direction stated for target-language text (#457), judged for native text.
      (
        "Retry with backoff.",
        "the input translated into Chinese, Simplified, with code and identifiers as written"
      ),
      ("请重试。", "translation in the direction judged above"),
    ] {
      let conversation = subject(input, conversation: true)
      let oneOff = ExplainPrompt.translation(subject: conversation, settings: zh)
      #expect(
        oneOff.messages[0].content.contains(
          "<translation>" + placeholder + "</translation>"), "\(input)")
      #expect(!user(oneOff).contains("<translation> in"), "\(input)")
      #expect(
        user(oneOff) == ExplainPrompt.quickUser(subject: conversation, settings: zh), "\(input)")
    }
  }

  @Test func scriptsOutsideBothLanguages() {
    #expect(LanguageScripts.isWrittenOutside("このAPIを設定可能にしてください。", "zh-Hans", "en"))
    #expect(LanguageScripts.isWrittenOutside("Сделайте это", "zh-Hans", "en"))
    #expect(!LanguageScripts.isWrittenOutside("这个词在日文里写作「ひらがな」。", "zh-Hans", "en"))
    #expect(!LanguageScripts.isWrittenOutside("Rends ce délai configurable.", "zh-Hans", "en"))
    #expect(!LanguageScripts.isWrittenOutside("把 `数値` 改成 30。", "zh-Hans", "en"))
    #expect(!LanguageScripts.isWrittenOutside("このAPI", "ja", "en"))
    #expect(!LanguageScripts.isWrittenOutside("2026-12-03, 30 s", "zh-Hans", "en"))
    // The Japanese request measured in #468 (i11).
    #expect(
      LanguageScripts.isWrittenOutside(
        "このAPIのタイムアウトを設定可能にして、デフォルトは30秒にしてください。そのうえで、タイムアウト後に二重課金されないことを確認する回帰テストを追加してください。",
        "zh-Hans", "en"))
    // Native text with identifiers or a redaction for a reader of Russian: Latin letters are
    // never outside, and a tie is not enough.
    #expect(!LanguageScripts.isWrittenOutside("修复 AuthService 的 bug", "zh-Hans", "ru"))
    #expect(!LanguageScripts.isWrittenOutside("用 [REDACTED]", "zh-Hans", "ru"))
    #expect(!LanguageScripts.isWrittenOutside("选「ひ」", "zh-Hans", "en"))
    // A quoted label in another language does not make native text foreign.
    #expect(!LanguageScripts.isWrittenOutside("打开「アプリケーション」", "zh-Hans", "en"))
    #expect(!LanguageScripts.isWrittenOutside("点“アプリケーション”", "zh-Hans", "en"))
    #expect(!LanguageScripts.isWrittenOutside("打开\"アプリケーション\"", "zh-Hans", "en"))
    // Pairs that write no Latin: identifiers, URLs and [REDACTED] in native text are not a third
    // language, while text in a third script still is.
    for text in ["把 retryInterval 改成 30 秒", "见 https://example.com/docs/setup", "密钥 [REDACTED]"] {
      #expect(!LanguageScripts.isWrittenOutside(text, "zh-Hans", "ja"), "\(text)")
    }
    #expect(
      !LanguageScripts.isWrittenOutside("Откройте config.yaml и retryInterval", "ru", "zh-Hans"))
    #expect(LanguageScripts.isWrittenOutside("Откройте этот файл", "zh-Hans", "ja"))
    #expect(!LanguageScripts.isWrittenOutside("このAPIを設定可能にしてください。", "zh-Hans", "ja"))
  }
}
