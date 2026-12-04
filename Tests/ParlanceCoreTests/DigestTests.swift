import Testing

@testable import ParlanceCore

struct DigestTests {
  @Test func prompt() {
    let subject = PreparedSubject(
      subject: ExplainSubject(input: "reply", context: .tail("history"), inputRedaction: .redact))
    let request = ExplainPrompt.digest(subject: subject, settings: ExplainSettings())
    let rules = request.messages[0].content
    for tag in ["gist", "asks", "ask", "terms", "term", "word", "meaning", "here"] {
      #expect(rules.contains("<\(tag)>"))
    }
    #expect(rules.contains("leave both <gist></gist> and <asks></asks> empty"))
    #expect(!rules.contains("<translation>"))
    #expect(!rules.contains("<ipa>"))
    #expect(request.maxOutputTokens == 1024)
    // The reply is last, after the conversation, so an earlier reply is not taken for it.
    #expect(
      request.messages[1].content
        == "Conversation before the reply (background only):\nhistory\n\nReply to digest:\nreply")
  }

  @Test(arguments: [
    ("<gist></gist><asks></asks><terms></terms>", true),
    ("<gist>Done</gist><asks><ask>Approve.</ask></asks><terms></terms>", true),
    ("<gist></gist><asks></asks>", false),
    (
      "<gist></gist><asks><ask>1</ask><ask>2</ask><ask>3</ask><ask>4</ask></asks><terms></terms>",
      true
    ),
    ("<asks></asks><gist></gist><terms></terms>", true),
    ("<gist>fixed the <plain> tag parser</gist><asks></asks><terms></terms>", true),
    ("<gist>never closed<asks></asks><terms></terms>", false),
    ("<gist></gist><asks><ask></asks><terms></terms>", false),
    ("<gist></gist><asks></asks><terms><term><word>x</word></term></terms>", false),
  ])
  func structure(_ text: String, _ valid: Bool) {
    var parser = SectionStreamParser(schema: .explainDigest)
    parser.feed(text)
    #expect(parser.finish().isMalformed == !valid)
  }

  @Test func keepsAtMostThreeAsksAndTerms() async throws {
    let term = "<term><word>w</word><meaning>m</meaning><here>h</here></term>"
    var parser = SectionStreamParser(schema: .explainDigest)
    parser.feed(
      "<gist>g</gist><asks><ask>1</ask><ask>2</ask><ask>3</ask><ask>4</ask></asks><terms>"
        + String(repeating: term, count: 4) + "</terms>")
    let sections = ExplainDigestSections(snapshot: parser.finish(), input: "reply")
    #expect(sections.asks == ["1", "2", "3"])
    #expect(sections.terms.count == 3)
  }

  @Test func glossaryComesBeforeTheReplyAndNamesDigestFields() {
    var subject = PreparedSubject(
      subject: ExplainSubject(input: "reply", context: .tail("history"), inputRedaction: .redact))
    subject.glossary = [glossaryEntry("backpressure", "背压")]
    let sent = ExplainPrompt.digestUser(subject: subject)
    #expect(
      sent.hasPrefix("Conversation before the reply (background only):\nhistory\n\nGlossary: "))
    #expect(sent.contains("- backpressure = 背压\n"))
    #expect(sent.contains("Do not give a <term> for them."))
    #expect(!sent.contains("<translation>"))
    #expect(sent.hasSuffix("\n\nReply to digest:\nreply"))
  }

  @Test func aReplyIsJudgedByTheScriptOfItsProse() {
    let chinese = "已经把重试逻辑改好了，`go test ./queue/...` 全部通过。MaxAttempts 现在是 5，要不要为 webhook 放宽？"
    #expect(LanguageScripts.isWritten(chinese, in: "zh-Hans", ratherThan: "en"))
    #expect(LanguageScripts.isWritten("リトライを修正しました。PR を開きます。", in: "ja", ratherThan: "en"))
    // A quoted phrase does not make an English reply Chinese, and code spans do not count.
    let english = "I fixed the retry storm and the tests pass. The log said 「重试」 twice."
    #expect(!LanguageScripts.isWritten(english, in: "zh-Hans", ratherThan: "en"))
    #expect(!LanguageScripts.isWritten("Done. `改好了`", in: "zh-Hans", ratherThan: "en"))
    // Languages that share a script cannot be told apart by their letters.
    #expect(!LanguageScripts.isWritten("C'est corrigé.", in: "fr", ratherThan: "en"))
    #expect(
      LanguageScripts.isWritten(
        "Исправил повторные попытки, тесты проходят.", in: "ru", ratherThan: "en"))
  }
}
