import Testing

@testable import ParlanceCore

struct ExplainCodePromptTests {
  private func subject(_ input: String, conversation: Bool = false) -> PreparedSubject {
    PreparedSubject(subject: .init(input: input, inputRedaction: .keep, conversation: conversation))
  }

  @Test(arguments: [false, true]) func quickRequestBytes(conversation: Bool) throws {
    let translating = """
      one fenced code block that repeats the input with code, identifiers, indentation, diff
      markers (+, -, @@) and | separators verbatim, and with every human-readable part that is
      not already in Chinese, Simplified translated into Chinese, Simplified, the native language. Human-readable
      parts are comments and doc comments; error, exception and log messages, including the
      message on the first line of a stack trace; format strings such as "load failed: %w"
      (translate the words, keep placeholders such as %w, %s and {name}); other strings shown to
      people; prose lines; and the text inside table cells. Inside them, keep identifiers, file
      names, paths, URLs, option names, acronyms such as URL or HTTP, and placeholders as
      written. Text already in Chinese, Simplified, such as comments written in Chinese, Simplified, stays exactly
      as written: never translate it into another language. A block identical to the input is
      right only when every human-readable part is already in Chinese, Simplified; otherwise each part
      that is not must come back translated
      """
    let empty = "leave empty: <translation></translation>"
    for (input, enabled, field) in [
      ("// Please try again\nlet count = 1", true, translating),
      ("let count = 1\nprint(count)", true, empty),
      ("// Please try again\nlet count = 1", false, empty),
    ] {
      let settings = ExplainSettings(translates: enabled)
      let prepared = subject(input, conversation: conversation)
      let request = ExplainPrompt.quick(subject: prepared, settings: settings)
      let command = ExplainPrompt.quick(
        subject: subject("git status --short", conversation: conversation), settings: settings)
      let prefix = try #require(
        command.messages[0].content.components(separatedBy: "\n\nAnswer ONLY").first)
      let expected =
        prefix + """

          \nAnswer ONLY with these tags, each top-level tag exactly once, with no prose outside:
          <translation>\(field)</translation>
          <plain>explain for a reviewer in Chinese, Simplified, the native language: for a short snippet,
          one simple sentence; for longer input, the main point first in one sentence, then at most
          three short sentences. For a diff, say what changed and what it affects (behavior, callers,
          risks), without retelling each line. For source code, say what it does. For a stack trace,
          say where it failed and on which call; give a cause only when the trace states it</plain>
          <terms><term><word>the term in English, the target language</word>
          <ipa>IPA, optional</ipa><meaning>meaning in the native language</meaning>
          <here>meaning here in the native language</here></term></terms>
          For the term cards, choose names specific to this codebase (classes, constants, config
          keys, business terms) over language keywords and standard-library names.
          Give at most 3 terms, most important first; when nothing needs explaining, leave
          <terms></terms> empty. Each term has word, meaning and here.
          Keep code and identifiers verbatim. A table shown in a diff keeps every line as written,
          including its +, - or space and | separators; translate only the text inside the cells.
          """ + (conversation ? ExplainPrompt.conversationRules : ExplainPrompt.inputRules)
      #expect(request.messages[0].content == expected)
      #expect(request.messages[1].content == "<input>\n\(input)\n</input>")
    }
  }

  @Test(arguments: [false, true]) func oneOffAddsOnlyConditionalCodeRule(conversation: Bool) {
    let settings = ExplainSettings()
    let code = subject("// Please try again\nlet count = 1", conversation: conversation)
    let ordinary = code.forTranslationDirections()
    #expect(ordinary.format == .text && ordinary.input == code.input)
    let request = ExplainPrompt.translation(subject: code, settings: settings)
    let baseline = ExplainPrompt.translation(subject: ordinary, settings: settings)
    let rule =
      "\nWhen the input is code, give the code verbatim in a fenced block and translate only comments and strings."
    let boundary = conversation ? ExplainPrompt.conversationRules : ExplainPrompt.inputRules
    let expected = baseline.messages[0].content.replacingOccurrences(
      of: boundary, with: rule + boundary)
    #expect(request.messages[0].content == expected)
    #expect(request.messages[1].content == baseline.messages[1].content)
  }

  @Test func settingsAreAppliedAfterPreparation() {
    let prepared = subject("// 文件不存在，需要退出\nlet count = 1", conversation: true)
    let request = ExplainPrompt.quick(
      subject: prepared, settings: .init(targetLanguage: "zh-Hans", nativeLanguage: "en"))
    #expect(request.messages[0].content.contains("one fenced code block"))
    #expect(request.messages[1].content == "<input>\n\(prepared.input)\n</input>")
  }
}
