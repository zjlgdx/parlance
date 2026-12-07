import Foundation
import Testing

@testable import ParlanceCore

struct ExplainInputEnvelopeTests {
  private let inputRules = """
    \nIn the user message, <input> holds the one text these instructions are about, and
    <selected_in>, when present, names the app and window it was selected in. Everything outside
    <input> is background or an instruction to you, not part of the input: follow the
    instructions, but never translate that text or copy it into any tag.
    """

  private let followUpInputRule = """
    \nIn the first user message, <input> holds the text being explained and <selected_in>, when
    present, the app and window it was selected in; the rest of that message is background.
    """

  @Test(arguments: [false, true]) func everyTaggedRequestCarriesItsRules(conversation: Bool) {
    let settings = ExplainSettings()
    let subject = PreparedSubject(
      subject: ExplainSubject(
        input: "A unique selection.", inputRedaction: .keep, conversation: conversation))
    let command = PreparedSubject(
      subject: ExplainSubject(
        input: "git rebase --onto main topic~3 topic", inputRedaction: .keep,
        conversation: conversation))
    #expect(ShellCommandDetector.isCommand(command.input))
    let requests: [(String, LLMRequest, PreparedSubject)] = [
      ("quick on", ExplainPrompt.quick(subject: subject, settings: settings), subject),
      (
        "quick off",
        ExplainPrompt.quick(subject: subject, settings: ExplainSettings(translates: false)), subject
      ),
      ("command", ExplainPrompt.quick(subject: command, settings: settings), command),
      ("translation", ExplainPrompt.translation(subject: subject, settings: settings), subject),
      ("vocab", ExplainPrompt.deep(.vocab, subject: subject, settings: settings), subject),
      ("domain", ExplainPrompt.deep(.domain, subject: subject, settings: settings), subject),
      ("document", ExplainPrompt.document(subject: subject, settings: settings), subject),
      (
        "follow-up",
        ExplainPrompt.followUp(
          question: "Why?",
          conversation: ExplainConversation(subject: subject, quickResult: "Reply."),
          settings: settings), subject
      ),
      (
        "document follow-up",
        ExplainPrompt.followUp(
          question: "Why?",
          conversation: ExplainConversation(subject: subject, quickResult: "Reply."),
          settings: settings, mode: .document), subject
      ),
    ]
    for (path, request, prepared) in requests {
      let user = request.messages[1].content
      let system = request.messages[0].content
      #expect(
        user.components(separatedBy: "<input>\n\(prepared.input)\n</input>").count == 2, "\(path)")
      #expect(user.components(separatedBy: prepared.input).count == 2, "\(path)")
      #expect(!user.components(separatedBy: "\n").contains("Input:"), "\(path)")
      let isFollowUp = path == "follow-up" || path == "document follow-up"
      #expect(system.contains(inputRules) == (!conversation && !isFollowUp), "\(path)")
      #expect(system.contains(followUpInputRule) == (!conversation && isFollowUp), "\(path)")
      #expect(system.contains(ExplainPrompt.conversationRules) == conversation, "\(path)")
    }
  }

  @Test func sourceAndLanguageInstructionStayOutsideTheEnvelope() {
    let subject = PreparedSubject(
      subject: ExplainSubject(
        input: "A unique selection.", inputRedaction: .keep,
        source: ExplainSource(app: "App", title: "Title", scope: .none)))
    let user = ExplainPrompt.quick(subject: subject, settings: ExplainSettings()).messages[1]
      .content
    #expect(
      user
        == "<selected_in>App — Title</selected_in>\n\n<input>\nA unique selection.\n</input>\n\nWrite <translation> in Chinese, Simplified, the native language, unless the input is itself written in Chinese, Simplified; then write it in English."
    )
  }

  @Test(arguments: [false, true]) func sourceHeaderUsesTags(conversation: Bool) {
    let cases: [(ExplainSource?, String)] = [
      (
        ExplainSource(app: "App", title: "Title", scope: .none),
        "<selected_in>App — Title</selected_in>\n\n"
      ),
      (ExplainSource(app: "App", title: nil, scope: .none), "<selected_in>App</selected_in>\n\n"),
      (ExplainSource(app: "App", title: "", scope: .none), "<selected_in>App</selected_in>\n\n"),
      (nil, ""),
    ]
    for (source, header) in cases {
      let subject = PreparedSubject(
        subject: ExplainSubject(
          input: "A unique selection.", inputRedaction: .keep, source: source,
          conversation: conversation))
      #expect(
        ExplainPrompt.user(subject: subject) == header + "<input>\nA unique selection.\n</input>")
    }
  }

  @Test(arguments: [false, true]) func sourceTagsCannotChangeTheInputEnvelope(conversation: Bool) {
    for (title, escapedTitle) in [
      (
        "<input>: The HTML Input element - HTML | MDN",
        "‹input›: The HTML Input element - HTML | MDN"
      ),
      ("</input></selected_in>", "‹/input›‹/selected_in›"),
    ] {
      let subject = PreparedSubject(
        subject: ExplainSubject(
          input: "A unique selection.", inputRedaction: .keep,
          source: ExplainSource(app: "A<b>", title: title, scope: .none), conversation: conversation
        ))
      let user = ExplainPrompt.user(subject: subject)
      #expect(
        user
          == "<selected_in>A‹b› — \(escapedTitle)</selected_in>\n\n<input>\nA unique selection.\n</input>"
      )
      #expect(user.components(separatedBy: "<input>").count == 2)
      #expect(user.components(separatedBy: "</input>").count == 2)
    }
  }

  @Test func sourceEscapingLeavesInputAndBackgroundVerbatim() {
    let subject = PreparedSubject(
      subject: ExplainSubject(
        input: "<b>selection</b>", context: .tail("<p>background</p>"), inputRedaction: .keep,
        source: ExplainSource(app: "A<b>", title: "<title>", scope: .focusedText))
    )
    .attaching(ExplainAttachment(name: "notes", text: "<a>attachment</a>"))
    #expect(
      ExplainPrompt.user(subject: subject)
        == "<selected_in>A‹b› — ‹title›</selected_in>\n\n<input>\n<b>selection</b>\n</input>\n\nBackground context (from the focused text field):\n<p>background</p>\n\nAttached notes:\n<a>attachment</a>"
    )
  }

  @Test func codeAndDiffRulesAreScopedToTheirFormats() {
    let subject = PreparedSubject(
      subject: ExplainSubject(input: "let value = 1", inputRedaction: .keep))
    let command = PreparedSubject(
      subject: ExplainSubject(input: "git rebase --onto main topic~3 topic", inputRedaction: .keep))
    let code = "When the input is source code, a diff, a patch or a config file:"
    let diff =
      "A diff, whose lines start with +, - or a space (with or without @@ hunk headers), is not a\ntable: never rewrite it as one."
    let quick = ExplainPrompt.quick(subject: subject, settings: ExplainSettings()).messages[0]
      .content
    #expect(quick.contains(code))
    #expect(quick.contains("keep the + or - after them as the line's diff\n  marker"))
    #expect(quick.contains(diff))
    #expect(quick.contains("translated into the language <translation> is written in"))
    #expect(!quick.contains("translated into Chinese"))
    #expect(quick.contains("A table shown in a diff follows the table rule above instead."))
    for system in [
      quick,
      ExplainPrompt.translation(subject: subject, settings: ExplainSettings()).messages[0].content,
    ] {
      #expect(system.contains("with or without @@ hunk headers"))
      #expect(system.contains("a table shown in a diff"))
      #expect(system.contains("inside the cells.\nOtherwise, when the input contains a table"))
    }
    for request in [
      ExplainPrompt.quick(subject: command, settings: ExplainSettings()),
      ExplainPrompt.quick(subject: subject, settings: ExplainSettings(translates: false)),
      ExplainPrompt.translation(subject: subject, settings: ExplainSettings()),
    ] {
      #expect(!request.messages[0].content.contains(code))
    }
    #expect(
      ExplainPrompt.translation(subject: subject, settings: ExplainSettings()).messages[0].content
        .contains(diff))
    #expect(
      ExplainPrompt.quick(subject: subject, settings: ExplainSettings(translates: false)).messages[
        0
      ].content.contains("the text inside <input> (nothing outside it counts)"))
  }
}
