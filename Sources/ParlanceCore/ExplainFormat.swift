import Foundation

public struct CodeInput: Sendable, Equatable {
  public enum Kind: String, Sendable, Equatable { case diff, trace, source }
  public let text: String
  public let kind: Kind
  public let hasProse: Bool
}

/// Conservative selection classification: ordinary prose must retain its automatic translation.
public enum ExplainFormat: Sendable, Equatable {
  case command
  case code(CodeInput)
  case text

  public static func detect(_ input: String, settings: ExplainSettings) -> Self {
    if ShellCommandDetector.isCommand(input) { return .command }
    if let stripped = strippingLineNumbers(input), let kind = codeKind(stripped) {
      return .code(
        CodeInput(
          text: stripped, kind: kind, hasProse: hasProse(stripped, kind: kind, settings: settings)))
    }
    guard let kind = codeKind(input) else { return .text }
    return .code(
      CodeInput(text: input, kind: kind, hasProse: hasProse(input, kind: kind, settings: settings)))
  }

  var isCode: Bool {
    if case .code = self { return true }
    return false
  }

  /// Re-evaluate language-dependent prose when a prepared subject is reused with new settings.
  func using(_ settings: ExplainSettings) -> Self {
    guard case .code(let code) = self else { return self }
    return .code(
      CodeInput(
        text: code.text, kind: code.kind,
        hasProse: Self.hasProse(code.text, kind: code.kind, settings: settings)))
  }

  func replacingText(_ text: String) -> Self {
    guard case .code(let code) = self else { return self }
    return .code(CodeInput(text: text, kind: code.kind, hasProse: code.hasProse))
  }

  private static func matches(_ pattern: String, _ text: String) -> Bool {
    TextRegex.firstRange(of: pattern, in: text) != nil
  }

  private static func lines(_ text: String) -> [String] {
    text.components(separatedBy: .newlines).filter {
      !$0.trimmingCharacters(in: .whitespaces).isEmpty
    }
  }

  /// Split at every "\n" scalar, keeping empty rows, as Darwin's `components(separatedBy: "\n")`
  /// does: a "\r\n" pair is split too and its row keeps the "\r". swift-corelibs-foundation
  /// does not split inside "\r\n", so a pasted CRLF text would stay one row on Linux.
  private static func rows(_ text: String) -> [String] {
    text.unicodeScalars.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
  }

  private static func trim(_ text: String) -> String {
    text.trimmingCharacters(in: .whitespacesAndNewlines)
  }

  /// Try both viewer columns before one. Operands that merely increase are not gutters.
  /// Consume one separator after the final column, retaining indentation and diff markers.
  private static func strippingLineNumbers(_ input: String) -> String? {
    for columns in [2, 1] {
      let pattern = try! NSRegularExpression(
        pattern: columns == 2
          ? #"^[ \t]*([0-9]{1,6})[ \t]+([0-9]{1,6})[ \t]"#
          : #"^[ \t]*([0-9]{1,6})[ \t]"#)
      var previous: [Int]?
      var result: [String] = []
      var valid = true
      for line in rows(input) {
        guard !trim(line).isEmpty else {
          result.append(line)
          continue
        }
        guard let match = pattern.firstMatch(in: line, range: NSRange(line.startIndex..., in: line))
        else {
          valid = false
          break
        }
        let numbers = (1...columns).map {
          Int(line[TextRegex.range(match.range(at: $0), in: line)])!
        }
        if let previous {
          let steps = zip(previous, numbers).map { $1 - $0 }
          guard
            columns == 1
              ? steps == [1] : steps.allSatisfy({ $0 == 0 || $0 == 1 }) && steps.contains(1)
          else {
            valid = false
            break
          }
        }
        previous = numbers
        result.append(String(line[TextRegex.range(match.range, in: line).upperBound...]))
      }
      if valid, previous != nil {
        let content = result.filter { !trim($0).isEmpty }
        // A numeric operand can advance just like a viewer gutter. Its operator cannot
        // start a statement; signed diff markers additionally need an unambiguous body.
        if content.allSatisfy({ matches(#"^(?:=>|[:,.)\]=*/%<>&|?])"#, trim($0)) }) {
          continue
        }
        if content.contains(where: {
          let text = trim($0)
          guard matches(#"^[+-]"#, text) else { return false }
          return !matches(#"^[+-](?:[^ \t]|[ \t]{2,}\S|[ \t]+\|)"#, text)
        }) {
          continue
        }
        return result.joined(separator: "\n")
      }
    }
    return nil
  }

  /// A whole-selection fence only; prose containing a fenced example remains ordinary prose.
  static func unfenced(_ input: String) -> String {
    let text = trim(input)
    let rows = Self.rows(text)
    guard rows.count >= 3 else { return text }
    let first = trim(rows[0])
    let fence = String(first.prefix { $0 == "`" || $0 == "~" })
    guard fence.count >= 3, Set(fence).count == 1, trim(rows.last!) == fence,
      !rows.dropFirst().dropLast().contains(where: { trim($0) == fence })
    else { return text }
    return rows.dropFirst().dropLast().joined(separator: "\n")
  }

  private static func codeKind(_ input: String) -> CodeInput.Kind? {
    // A fence and its info string are presentation, not evidence of code.
    let bare = unfenced(input)
    if bare != trim(input) { return codeKind(bare) }
    let rawRows = lines(input)
    guard rawRows.count >= 2 else { return nil }
    if rawRows.contains(where: { matches(#"^@@ -\d+(?:,\d+)? \+\d+(?:,\d+)? @@|^diff --git "#, $0) }
    )
      || zip(rawRows, rawRows.dropFirst()).contains(where: {
        $0.hasPrefix("--- ") && $1.hasPrefix("+++ ")
      })
    {
      return .diff
    }
    let rows = rawRows.filter { !diffMetadata($0) }
    if rows.allSatisfy({ $0.first.map { "+- ".contains($0) } == true }),
      rows.contains(where: { $0.hasPrefix("+") || $0.hasPrefix("-") })
    {
      let bodies = rows.map { String($0.dropFirst()) }
      let scanned = scan(bodies.joined(separator: "\n"))
      let evidence = lines(scanned.code).filter { !structuralLine($0) }
      if bodies.allSatisfy({ isTableRow($0) })
        || (!evidence.isEmpty && evidence.allSatisfy { codeLine($0) || isTableRow($0) })
      {
        return .diff
      }
    }
    let frames = rows.filter(isFrame).count
    if frames >= 2 || (frames >= 1 && rows.contains("Traceback (most recent call last):")) {
      return .trace
    }
    if let value = try? JSONSerialization.jsonObject(with: Data(input.utf8)),
      value is [String: Any] || value is [Any]
    {
      return .source
    }
    let scanned = scan(rows.joined(separator: "\n"))
    let docker = hasDockerBase(scanned.code)
    let content = lines(scanned.code).filter { !structuralLine($0) }
    let code = content.filter { codeLine($0, docker: docker) }.count
    let prose = content.filter { !codeLine($0, docker: docker) && proseResidue($0) }.count
    let neutral = content.count - code - prose
    // A declaration with neutral fields or enum cases still has code evidence. Short
    // selections allow no prose; longer selections retain the conservative prose cap.
    guard code > 0, code * 3 >= code + neutral,
      rows.count <= 3 ? prose == 0 : Double(prose) / Double(content.count) <= 0.1
    else { return nil }
    return .source
  }

  private static func isTableRow(_ line: String) -> Bool {
    let text = trim(line)
    return text.hasPrefix("|") && text.hasSuffix("|")
  }

  private static func isFrame(_ line: String) -> Bool {
    let file = #"(?:[\w~./\\$-]+/)?[\w.$-]+\.[A-Za-z][A-Za-z0-9]*"#
    let location = "(?:" + file + #":\d+(?::\d+)?|"# + identifier + #":\d+:\d+)"#
    return matches(#"^\s*at\s+(?:[^\s()]+\s*\("# + location + #"\)|"# + location + #")\s*$"#, line)
      || matches(#"^\s*File\s+\""# + file + #"\",\s+line\s+\d+(?:,\s+in\s+\S+)?\s*$"#, line)
      || matches(#"^\s*(?:[\w~./\\$-]+/)?[\w.$-]+\.go:\d+(?:\s+\+0x[0-9a-fA-F]+)?\s*$"#, line)
      || matches(#"^\s*from\s+"# + location + #":in(?:\s+[`'][^`']+['`])?\s*$"#, line)
      || matches(#"^\s*\d+\s+\S+\s+0x[0-9a-fA-F]+(?:\s+.*)?$"#, line)
  }

  /// Exclude syntax words before measuring human-language runs, regardless of codeLine.
  /// The shared, case-insensitive vocabulary covers the supported source languages and types.
  private static let languageKeywords = Set(
    """
    actor any as asm assert associatedtype async await auto base bool boolean break byte case catch
    char checked class const constexpr continue convenience crate crossinline data decimal declare
    default defer def deinit delegate delete didset distinct do double drop dyn dynamic elif else
    elseif end enum error event except explicit export extends extension extern false fileprivate
    final finally fixed float float32 float64 fn for foreach from func function get global goto
    guard if implements implicit import in include index indirect infix init inline inout insert
    instanceof int int8 int16 int32 int64 interface internal into is keyof lazy let lock long macro
    map match module move mut mutable namespace native never new nil noinline nonlocal none
    nonmutating not null number object on operator optional order out override package params
    partial pass private proc protected protocol pub public raise readonly record ref register
    reified repeat required rethrows return sbyte sealed select self set short sizeof some static
    str string struct subscript super suspend switch synchronized table template then this
    threadlocal throw throws trait transient true try type typealias typedef typeof uint uint8
    uint16 uint32 uint64 union unknown unsafe unsigned update use using usize val value var virtual
    void volatile wchar where while willset with yield add alter and asc by column create database
    desc exists foreign group having inner join key left limit offset or outer primary references
    right unique values varchar view when run copy workdir cmd entrypoint env expose arg label
    maintainer onbuild shell stopsignal user volume healthcheck
    """.split(whereSeparator: \.isWhitespace).map { $0.lowercased() })

  private static let plainWord = try! NSRegularExpression(
    pattern: #"(?<![\p{L}\p{N}_$.])[\p{L}]+(?:['’][\p{L}]+)*(?![\p{L}\p{N}_$]|\.[\p{L}\p{N}_$]|\()"#
  )

  private static func wordRun(_ text: String) -> Int {
    var longest = 0
    var count = 0
    var end: String.Index?
    for match in plainWord.matches(in: text, range: NSRange(text.startIndex..., in: text)) {
      let range = TextRegex.range(match.range, in: text)
      if languageKeywords.contains(text[range].lowercased()) {
        count = 0
        end = nil
        continue
      }
      let gap = end.map { String(text[$0..<range.lowerBound]) }
      count = gap == " " || gap == "\t" ? count + 1 : 1
      longest = max(longest, count)
      end = range.upperBound
    }
    return longest
  }

  private static func proseResidue(_ text: String) -> Bool {
    wordRun(text) >= 2 || proseLine(text)
  }

  private static func diffMetadata(_ line: String) -> Bool {
    matches(
      #"^(?:@@|diff --git |index |--- |\+\+\+ |(?:new file|deleted file|old|new) mode |(?:dis)?similarity index |(?:rename|copy) (?:from|to) |Binary files .* differ$|\\ No newline at end of file$)"#,
      line)
  }

  private static func hasDockerBase(_ text: String) -> Bool {
    lines(text).contains { matches(#"^FROM [\w./:-]+(?: AS \w+)?$"#, trim($0)) }
  }

  private static let proseWords = Set(
    "the an to of is are was were be been being it its this that these those and but nor because so than then there their they them we our you your he she his her my me should would could can will may might must not does did has have had with without about into from by for on at as why how what where who whom whose when which"
      .split(separator: " ").map(String.init))

  private static func proseLine(_ line: String) -> Bool {
    if LanguageScripts.containsLetter(line, in: LanguageScripts.cjk) { return true }
    // Member accesses and uppercase SQL tokens are syntax, not standalone function words.
    let words = line.split(whereSeparator: \.isWhitespace).map {
      $0.trimmingCharacters(in: CharacterSet(charactersIn: ",.;:!?"))
    }.filter { !$0.isEmpty && $0.allSatisfy(\.isLetter) && $0 != $0.uppercased() }
    return words.count >= 4 && words.filter { proseWords.contains($0.lowercased()) }.count >= 2
  }

  private static func structuralLine(_ line: String) -> Bool {
    matches(#"^[{}\[\]();,\s]+$"#, trim(line))
  }

  private static let identifier = #"[\p{L}_$][\p{L}\p{N}_$]*"#
  private static let operand =
    #"(?:[\p{L}_$][\p{L}\p{N}_$]*(?:\.[\p{L}_$][\p{L}\p{N}_$]*)*|\d+(?:\.\d+)?)"#

  private static func codeLine(_ line: String, inDiff: Bool = false, docker: Bool = false) -> Bool {
    let text = trim(line)
    guard !structuralLine(text), wordRun(text) < 3, !proseLine(text) else { return false }
    // Log metadata may contain assignments, calls or closing braces without being source code.
    if matches(#"^\[?(?:TRACE|DEBUG|INFO|WARN(?:ING)?|ERROR|FATAL)\]?(?:\s|:)"#, text)
      || matches(#"^\d{4}-\d{2}-\d{2}[T ][0-9:.]+(?:Z|[+-][0-9:]+)?\s"#, text)
    {
      return false
    }
    // An annotated call or heading can contain punctuation without being executable syntax.
    if annotatedCall(text) { return false }
    if matches(#"[{}]$"#, text) { return true }
    if matches(#"(?:=>|->)$"#, text), matches(#"[(=.{:]"#, String(text.dropLast(2))) {
      return true
    }
    if text.hasSuffix(";"),
      matches(
        #"=|"# + identifier + #"\(|"# + identifier + #"\."# + identifier
          + #"|\[|\+\+|--|::|->|\b\d+\s*[+*/%<>&|-]|[+*/%<>&|-]\s*\d+\b|\b0\b"#, text)
        || matches(#"^(?:(?:return|throw)\s+"# + operand + #"|break|continue);$"#, text)
    {
      return true
    }
    // Calls require adjacency; a parenthesised aside and a trailing comma prove nothing.
    if matches(
      #"^(?:(?:return|throw|await|defer|try[!?]?)\s+)?\.?"# + identifier
        + #"(?:[?!]?\."# + identifier + #")*[?!]?\("#, text)
    {
      return true
    }
    let assignment =
      #"^(?:(?:let|var|const)\s+)?"# + operand
      + #"(?:\s*,\s*"# + identifier + #")*\s*(?::=|=(?!=)|==|!=|<=|>=)\s*"#
    let declaration = #"^"# + identifier + #"(?:<[^>]+>|\[\])?\s+"# + identifier + #"\s*=\s*"#
    for pattern in [assignment, declaration] {
      if let range = TextRegex.firstRange(of: pattern, in: text),
        expression(String(text[range.upperBound...]))
      {
        return true
      }
    }
    if matches(#"^"# + operand + #"\s+[+*/%-]\s+"# + operand + #"(?:\([^)]*\))?,?$"#, text) {
      return true
    }
    if matches(
      #"^(?:let|var|const)\s+"# + identifier + #"\s*:\s*"# + identifier + #"[\w<>?\[\]:., ]*$"#,
      text)
      || matches(
        #"^(?:(?:public|private|pub|static|async)\s+)*(?:def|func|fn)\s+"# + identifier + #"\("#,
        text)
      || matches(#"^(?:if|while)\s*\("#, text)
      || matches(#"^(?:else|try|finally|default):$"#, text)
      || matches(
        #"^except\s+"# + identifier + #"(?:,\s*"# + identifier + #")*(?:\s+as\s+"# + identifier
          + #")?:$"#, text)
      || matches(#"^class\s+"# + identifier + #"(?:\([^)]*\))?:$"#, text)
      || matches(
        #"^case\s+(?:\."# + identifier + #"|\d+|"# + identifier + #"\([^)]*\))\s*:$"#, text)
      || matches(#"^with\s+"# + operand + #"\(.*\)\s+as\s+"# + identifier + #":$"#, text)
      || matches(#"^for\s+(?:\(|"# + identifier + #"\s+in\s+"# + operand + #"\s*:$)"#, text)
      || matches(#"^return\s+"# + operand + #"\s*,\s*"# + operand + #"$"#, text)
      || matches(
        #"^(?:import|package)\s+(?:"# + identifier + #"(?:\."# + identifier
          + #")+|0)\s*$|^#include\s*[<\"]"#, text)
    {
      return true
    }
    if let prefix = TextRegex.firstRange(of: #"^(?:if|elif|while)\s+"#, in: text),
      text.hasSuffix(":"), wordRun(String(text[prefix.upperBound...].dropLast())) < 2
    {
      return true
    }
    if let prefix = TextRegex.firstRange(of: #"^(?:return|throw)\s+"#, in: text) {
      let value = trim(String(text[prefix.upperBound...]))
      if !matches(#"^"# + identifier + #"$"#, value), expression(value) { return true }
    }
    if matches(#"^\d+\s*(?:=>|:)\s*"# + operand + #"\s*,?$"#, text) { return true }
    if matches(
      #"^(?:SELECT\s+.+\s+FROM|UPDATE\s+\S+\s+SET|INSERT\s+INTO|DELETE\s+FROM|CREATE\s+(?:TABLE|INDEX)|ALTER\s+TABLE|DROP\s+TABLE|WHERE\s+\S+\s*=|ORDER\s+BY)\s*\S"#,
      text)
      || matches(#"^FOR\s+UPDATE;$"#, text)
    {
      return true
    }
    if let prefix = TextRegex.firstRange(
      of:
        #"^(?:FROM|WORKDIR|COPY|RUN|CMD|ENTRYPOINT|ENV|EXPOSE|ARG|ADD|LABEL|MAINTAINER|ONBUILD|SHELL|STOPSIGNAL|USER|VOLUME|HEALTHCHECK)\s+"#,
      in: text)
    {
      return docker || matches(#"[/\\:=\[]|(?:^|\s)--?\w|&&"#, String(text[prefix.upperBound...]))
    }
    // YAML remains ordinary text on its own; inside a confirmed diff these are config fields,
    // not human-readable messages. Multiword values still reach the prose fallback.
    if inDiff, matches(#"^(?:-\s+)?[\w-]+:\s*(?:[\w./-]+)?$"#, text) { return true }
    // A malformed or partial gutter must not prevent recognition, but it must remain in the input.
    if let range = TextRegex.firstRange(of: #"^\d{1,6}[ \t]+"#, in: text) {
      return codeLine(String(text[range.upperBound...]), inDiff: inDiff, docker: docker)
    }
    return false
  }

  /// Balance the leading call so nested arguments cannot hide an API-note suffix.
  private static func annotatedCall(_ text: String) -> Bool {
    guard matches(#"^"# + identifier + #"\("#, text), let start = text.firstIndex(of: "(")
    else { return false }
    var depth = 0
    for index in text.indices where index >= start {
      if text[index] == "(" { depth += 1 }
      if text[index] == ")" {
        depth -= 1
        if depth == 0 {
          let suffix = trim(String(text[text.index(after: index)...]))
          guard suffix.first == ":" || suffix.first == "-" else { return false }
          let value = trim(String(suffix.dropFirst()))
          // Uppercase names and primitive types are return annotations, not descriptions.
          if suffix.first == ":", matches(#"^[A-Z]\w*;?$"#, value) { return false }
          if suffix.first == ":",
            matches(#"^(?:string|int|bool|error|void|float|double|number|boolean|any);?$"#, value)
          {
            return false
          }
          return matches(#"^[\p{L}]+(?:['’][\p{L}]+)*(?:[ \t]|[.;]?$)"#, value)
        }
      }
    }
    return false
  }

  /// An assignment needs a value expression, not a log field followed by a message.
  private static func expression(_ text: String) -> Bool {
    matches(#"^"# + operand + #"[,;]?$"#, text)
      || matches(#"^(?:(?:new|try[!?]?|await)\s+)?"# + operand + #"[?!]?\("#, text)
      || matches(#"^[({\[]"#, text)
      || matches(#"^"# + operand + #"\s*(?:[+*/%&|]|==|!=|<=|>=|<|>)\s*\S"#, text)
      || matches(#"^"# + operand + #"\s+if\s+"# + operand + #"\s+else\s+"# + operand + #"$"#, text)
  }

  /// Mask comments and literals before counting prose lines, preserving line boundaries.
  /// This is lexical evidence, not a language parser; it never interprets or executes code.
  private static func scan(_ input: String) -> (code: String, prose: [String]) {
    let tokens = try! NSRegularExpression(
      pattern:
        #"(?s:/\*.*?(?:\*/|\z)|<!--.*?(?:-->|\z)|""".*?(?:"""|\z)|'''.*?(?:'''|\z))|//[^\r\n]*|(?m:^[ \t]*#(?!include\b)[^\r\n]*)|(?m:(?<!\S)--(?=[ \t]|$)[^\r\n]*)|"(?:\\.|[^"\\])*"|'(?:\\.|[^'\\\r\n])*'(?![\p{L}_])|`(?:\\.|[^`\\])*`"#
    )
    let found = tokens.matches(in: input, range: NSRange(input.startIndex..., in: input))
    var code = ""
    var prose: [String] = []
    var cursor = input.startIndex
    for match in found {
      let range = TextRegex.range(match.range, in: input)
      code += input[cursor..<range.lowerBound]
      let token = String(input[range])
      let stripped = trim(token)
      let isComment = ["//", "/*", "<!--", "#", "--", "\"\"\"", "'''"].contains {
        stripped.hasPrefix($0)
      }
      let body = isComment ? token : String(token.dropFirst().dropLast())
      if isComment || body.contains(where: \.isWhitespace)
        || LanguageScripts.containsLetter(body, in: LanguageScripts.cjk)
      {
        prose.append(body)
      }
      var masked = String(token.map { $0.isNewline ? $0 : " " })
      if !isComment { masked.replaceSubrange(masked.startIndex...masked.startIndex, with: "0") }
      code += masked
      cursor = range.upperBound
    }
    code += input[cursor...]
    return (code, prose)
  }

  private static func hasProse(_ input: String, kind: CodeInput.Kind, settings: ExplainSettings)
    -> Bool
  {
    let rows = lines(unfenced(input))
    let body =
      kind == .diff
      ? rows.filter { !diffMetadata($0) }.map {
        $0.first.map { "+- ".contains($0) } == true ? String($0.dropFirst()) : $0
      } : rows
    let scanned = scan(body.joined(separator: "\n"))
    var segments = scanned.prose
    if kind == .diff {
      for line in body {
        if isTableRow(line) { segments += line.split(separator: "|").map(String.init) }
      }
    }
    if kind == .source || kind == .diff {
      let docker = hasDockerBase(scanned.code)
      var wrapped: [String] = []
      for line in lines(scanned.code) where !isTableRow(line) {
        let run = wordRun(line)
        if run >= 3
          || (!codeLine(line, inDiff: kind == .diff, docker: docker)
            && (run >= 2 || LanguageScripts.containsLetter(line, in: LanguageScripts.cjk)))
        {
          segments.append(line)
        }
        // A sign-off may wrap into one word per line; syntax fragments must not join it.
        let word = trim(line).trimmingCharacters(in: CharacterSet(charactersIn: "> ,.!"))
        let words = word.split { $0 == "," || $0.isWhitespace }
        if matches(#"^(?:[\p{L}]+,[ \t]+)*[\p{L}]+$"#, word),
          words.allSatisfy({ !languageKeywords.contains($0.lowercased()) })
        {
          wrapped.append(word)
        }
      }
      if wrapped.count > 1 { segments.append(wrapped.joined(separator: "\n")) }
    } else if kind == .trace {
      segments += body.filter {
        !isFrame($0) && $0 != "Traceback (most recent call last):"
          && !matches(#"^[\w.$]+\([^)]*\)$"#, trim($0))
      }
    }
    let readable = segments.filter { segment in
      let text = segment.replacingOccurrences(of: #"%[\w]+"#, with: "", options: .regularExpression)
      let dense = try! NSRegularExpression(pattern: LanguageScripts.letters(LanguageScripts.cjk))
      if dense.numberOfMatches(in: text, range: NSRange(text.startIndex..., in: text)) >= 2 {
        return true
      }
      return text.split { !$0.isLetter && !$0.isNumber && $0 != "_" }.filter {
        !$0.isEmpty && $0.allSatisfy(\.isLetter)
      }.count >= 2
    }
    guard !readable.isEmpty else { return false }
    return !isNative(readable, settings: settings)
  }

  /// Paths, URLs and identifiers are written in Latin letters whatever language the comment
  /// around them is in, so they do not count towards its language. ASCII classes only: `\w` and
  /// `\S` would also take the Han and kana written right after them.
  private static let identifiers = try! NSRegularExpression(
    pattern: [
      #"`[^`\n]*`"#,
      #"[A-Za-z][A-Za-z0-9+.-]*://[\x21-\x7E]*"#,
      #"[A-Za-z]:\\[\x21-\x7E]*"#,
      // A path has a `~` or `.` prefix, two segments, or a file extension; `before/after` is prose.
      #"(?:~|\.{1,2})(?:/[A-Za-z0-9_.@%+~-]+)+/?"#,
      #"(?<![/A-Za-z0-9])(?:/[A-Za-z0-9_.@%+~-]+){2,}/?"#,
      #"[A-Za-z0-9_@%+~-]+(?:/[A-Za-z0-9_@%+~-]+)*/[A-Za-z0-9_@%+~-]+\.[A-Za-z0-9]+"#,
      #"[A-Za-z_$][A-Za-z0-9_$]*(?:(?:\.|::|->)[A-Za-z_$][A-Za-z0-9_$]*)+(?:\(\))?"#,
      #"[A-Za-z0-9$]*_[A-Za-z0-9_$]*"#,
      #"[A-Za-z$]*[a-z][A-Z][A-Za-z0-9$]*"#,
      #"[A-Za-z_$][A-Za-z0-9_$]*\(\)"#,
    ].joined(separator: "|"))

  /// Whether every readable segment is already in the reader's native language, so there is
  /// nothing to translate. Scripts settle it only for a native language written in Han, kana or
  /// hangul that shares no script with the target; its prose may still carry Latin acronyms, so
  /// most of each segment's letters must be native, none may belong to a third script (kana in a
  /// comment for a reader of Chinese), and Japanese or Korean must show kana or hangul, as Han
  /// alone may be Chinese. Every other segment must have no letter of a
  /// script only the target uses, and since its letters fit many languages (English and French;
  /// Chinese and Japanese kanji), the language recognizer must also name the native language for
  /// the segments together. Anything else, including a language the recognizer does not know,
  /// keeps the translation.
  private static func isNative(_ segments: [String], settings: ExplainSettings) -> Bool {
    let native = settings.nativeLanguage
    let target = settings.targetLanguage
    guard let own = LanguageScripts.codes(for: native),
      let others = LanguageScripts.codes(for: target)
    else { return false }
    let prose = segments.map { segment in
      identifiers.stringByReplacingMatches(
        in: segment, range: NSRange(segment.startIndex..., in: segment), withTemplate: " ")
    }.filter { $0.contains(where: \.isLetter) }
    guard !prose.isEmpty else { return true }
    if own.isDisjoint(with: others), !own.isDisjoint(with: LanguageScripts.cjk) {
      return prose.allSatisfy {
        LanguageScripts.isWrittenOnly($0, in: native, ratherThan: target)
      }
    }
    let foreign = others.subtracting(own)
    guard
      prose.allSatisfy({
        LanguageScripts.containsLetter($0, in: own)
          && !LanguageScripts.containsLetter($0, in: foreign)
      })
    else { return false }
    return RewriteCase.isRecognized(prose.joined(separator: "\n"), as: native)
  }
}
