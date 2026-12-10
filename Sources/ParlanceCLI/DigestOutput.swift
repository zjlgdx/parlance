import ParlanceCore

/// The visible prefix is shared by terminal previews and exported digest results. Once an ask
/// decodes to empty, later asks and the following terms group stay hidden in every output.
struct DigestDisplay {
  let gist: String
  let asks: [String]
  let terms: [ExplainSections.Term]

  init(_ decoded: ExplainDigestSections) {
    gist = decoded.gist
    asks = Array(decoded.asks.prefix { !$0.isEmpty })
    terms =
      asks.count == decoded.asks.count
      ? Array(decoded.terms.prefix { !$0.word.isEmpty && !$0.meaning.isEmpty && !$0.here.isEmpty })
      : []
  }
}

extension ExplainOutput {
  static func separator(_ header: String, columns: Int) -> String {
    header + " " + String(repeating: "─", count: max(2, columns - TerminalWrap.width(header) - 1))
  }

  private func styled(_ text: String, _ style: Int) -> String {
    color ? "\u{1B}[\(style)m\(text)\u{1B}[0m" : text
  }

  /// Writes what has closed since the last call: the gist, then each ask and each term as its tag
  /// ends, so the reader sees the first line while the rest is still arriving.
  mutating func renderDigest(_ snapshot: SectionsSnapshot, header: String) {
    guard environment.stdoutIsTTY && !json && events == nil else { return }
    let sections = DigestDisplay(ExplainDigestSections(snapshot: snapshot, input: input))
    let columns = environment.watchColumns
    func section(_ name: String) -> SectionNode? {
      snapshot.sections.first { $0.name == name }
    }
    func closed(_ name: String) -> Int { section(name)?.children.prefix { $0.isClosed }.count ?? 0 }
    // Groups are written in the order of the design whatever order the tags arrive in, so the
    // same reply reads the same however the provider cuts its chunks.
    guard section("gist")?.isClosed == true else { return }
    if digestWritten[0] == 0 {
      digestWritten[0] = 1
      if !sections.gist.isEmpty && !digestTermsOnly {
        let gist = TerminalWrap.wrap(
          TerminalText.display(sections.gist), columns: columns, indent: 0)
        writeDigest(styled(gist, 1), group: 0, header: header, columns: columns)
      }
    }
    // Stop at the visible prefix, including fields that become empty during decoding.
    let asks = sections.asks.prefix(closed("asks"))
    for ask in asks.dropFirst(digestWritten[1]) {
      digestWritten[1] += 1
      if digestTermsOnly { continue }
      let line = TerminalWrap.wrap(TerminalText.display("→ " + ask), columns: columns)
      writeDigest(styled("→", 33) + line.dropFirst(), group: 1, header: header, columns: columns)
    }
    guard section("asks")?.isClosed == true, asks.count == min(3, closed("asks")) else { return }
    let terms = sections.terms.prefix(closed("terms"))
    for term in terms.dropFirst(digestWritten[2]) {
      digestWritten[2] += 1
      let word = TerminalText.display(term.word)
      let text =
        "· " + word + TerminalText.display(termDescription(meaning: term.meaning, here: term.here))
      let wordRange = text.range(of: word, options: .literal)
      let color = color
      let line = TerminalWrap.wrap(text, columns: columns) { line in
        guard color, let wordRange else { return String(line) }
        let lower = max(wordRange.lowerBound, line.startIndex)
        let upper = min(wordRange.upperBound, line.endIndex)
        guard lower < upper else { return String(line) }
        return line[..<lower] + "\u{1B}[36m\(line[lower..<upper])\u{1B}[0m" + line[upper...]
      }
      writeDigest(line, group: 2, header: header, columns: columns)
    }
  }

  private mutating func writeDigest(_ text: String, group: Int, header: String, columns: Int) {
    var prefix = ""
    if digestGroup == nil {
      prefix = "\n" + styled(Self.separator(header, columns: columns), 2) + "\n"
    } else if digestGroup != group {
      prefix = "\n"
    }
    digestGroup = group
    environment.stdout(prefix + text + "\n")
  }

  /// A complete digest with nothing in it still leaves one line, so the reader knows it was read.
  mutating func finishDigest(_ snapshot: SectionsSnapshot, header: String) {
    guard environment.stdoutIsTTY && !json && events == nil else { return }
    renderDigest(snapshot, header: header)
    if digestGroup == nil {
      environment.stdout(styled(header + " · nothing to explain ──", 2) + "\n")
    }
  }
}
