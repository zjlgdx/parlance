import Testing

@testable import ParlanceCore

struct ExplainParserTests {
  @Test func everyTagAcrossEverySplit() {
    for (schema, text, names) in [
      (SectionSchema.explainQuick, explainReply, ["translation", "plain", "terms"]),
      (.explainVocab, "<vocab>usage <T> --flag /path</vocab>", ["vocab"]),
      (.explainDomain, "<domain>background <div></domain>", ["domain"]),
    ] {
      for split in 0...text.count {
        var parser = SectionStreamParser(schema: schema)
        parser.feed(String(text.prefix(split)))
        parser.feed(String(text.dropFirst(split)))
        let result = parser.finish()
        #expect(!result.isMalformed)
        #expect(result.sections.map(\.name) == names)
        #expect(result.rawText == text)
      }
    }
  }

  @Test func quickRequiredTagsAndTermChildren() {
    let prefix = "<translation>t</translation><plain>p</plain>"
    for terms in [
      "<terms></terms>",
      "<terms><term><word>w</word><meaning>m</meaning><here>h</here></term></terms>",
      "<terms><term><word>w</word><ipa>i</ipa><meaning>m</meaning><here>h</here></term><term><word>x</word><meaning>m</meaning><here>h</here></term></terms>",
    ] {
      var parser = SectionStreamParser(schema: .explainQuick)
      parser.feed(prefix + terms)
      #expect(!parser.finish().isMalformed)
    }
    for text in [
      prefix, "<plain>p</plain><terms></terms>", "<translation>t</translation><terms></terms>",
      prefix + "<terms>", prefix + "<terms></terms><terms></terms>",
      prefix + "<translation>again</translation><terms></terms>",
      prefix + "<plain>again</plain><terms></terms>",
      prefix + "<terms><term><meaning>m</meaning><here>h</here></term></terms>",
      prefix + "<terms><term><word>w</word><here>h</here></term></terms>",
      prefix + "<terms><term><word>w</word><meaning>m</meaning></term></terms>",
      prefix
        + "<terms><term><word>w</word><word>x</word><meaning>m</meaning><here>h</here></term></terms>",
      prefix
        + "<terms><term><word>w</word><ipa>i</ipa><ipa>j</ipa><meaning>m</meaning><here>h</here></term></terms>",
    ] {
      var parser = SectionStreamParser(schema: .explainQuick)
      parser.feed(text)
      #expect(parser.finish().isMalformed, "\(text)")
    }
  }

  @Test func emptyRequiredLeavesAreMalformed() {
    let term = "<terms><term><word>w</word><meaning>m</meaning><here>h</here></term></terms>"
    for (schema, text, malformed) in [
      (SectionSchema.explainQuick, "<translation></translation><plain>p</plain>" + term, true),
      (.explainQuick, "<translation>t</translation><plain> \n </plain>" + term, true),
      (
        .explainQuick,
        "<translation>t</translation><plain>p</plain>"
          + "<terms><term><word> </word><meaning>m</meaning><here>h</here></term></terms>", true
      ),
      (
        .explainQuick,
        "<translation>t</translation><plain>p</plain>"
          + "<terms><term><word>w</word><meaning></meaning><here>h</here></term></terms>", true
      ),
      (
        .explainQuick,
        "<translation>t</translation><plain>p</plain>"
          + "<terms><term><word>w</word><ipa></ipa><meaning>m</meaning><here></here></term></terms>",
        false
      ),
      (.explainVocab, "<vocab></vocab>", true),
      (.explainDomain, "<domain>  </domain>", true),
    ] {
      var parser = SectionStreamParser(schema: schema)
      parser.feed(text)
      #expect(parser.finish().isMalformed == malformed, "\(text)")
    }
  }

  @Test func childTagsOutsideParentStayText() {
    var parser = SectionStreamParser(schema: .explainQuick)
    let text = "<word>w</word><term>x</term><ipa>i</ipa><meaning>m</meaning><here>h</here><T>"
    parser.feed(
      "preamble <translation>\(text)</translation><plain>p</plain><terms></terms> epilogue")
    let result = parser.finish()
    #expect(!result.isMalformed)
    #expect(result.sections.first?.text == text)
  }

  @Test func deepOnlyRequiresItsOwnTag() {
    for (schema, tag) in [(SectionSchema.explainVocab, "vocab"), (.explainDomain, "domain")] {
      for (text, malformed) in [
        ("<\(tag)>only</\(tag)>", false),
        ("<\(tag)>unclosed", true),
        ("<\(tag)>first</\(tag)><\(tag)>second</\(tag)>", true),
        ("<translation>t</translation><plain>p</plain><terms></terms>", true),
      ] {
        var parser = SectionStreamParser(schema: schema)
        parser.feed(text)
        #expect(parser.finish().isMalformed == malformed)
      }
    }
  }

  /// #439: a stray quote or space inside an opening tag does not hide the section.
  @Test func strayQuotesAndSpacesInOpeningTagsAreTolerated() {
    var reference = SectionStreamParser(schema: .explainQuick)
    reference.feed("<translation>t</translation><plain>p</plain><terms></terms>")
    let expected = reference.finish().sections
    for text in [
      "<translation>t</translation><plain\">p</plain><terms></terms>",
      "<translation>t</translation><plain >p</plain><terms></terms>",
      "<translation>t</translation><plain' \">p</plain><terms\t></terms>",
    ] {
      for split in 0...text.count {
        var parser = SectionStreamParser(schema: .explainQuick)
        parser.feed(String(text.prefix(split)))
        parser.feed(String(text.dropFirst(split)))
        let result = parser.finish()
        #expect(!result.isMalformed, "\(text) split \(split)")
        #expect(result.sections == expected, "\(text) split \(split)")
      }
    }
    for text in [
      // Another name, an attribute, or a truncated reply is still not a section.
      "<translation>t</translation><plainly>p</plainly><terms></terms>",
      "<translation>t</translation><plain x>p</plain><terms></terms>",
      "<translation>t</translation><terms></terms><plain\">p",
      "<translation>t</translation><terms></terms><plain\"",
      "<translation>t</translation><terms></terms><plain\">p</plain\">",
    ] {
      var parser = SectionStreamParser(schema: .explainQuick)
      parser.feed(text)
      #expect(parser.finish().isMalformed, "\(text)")
    }
  }

  /// Nested openers in the fix schema are tolerated the same way.
  @Test func strayQuotesInNestedFixTags() {
    let clean = "<best>b</best><gloss>g</gloss><alts><alt><text>t</text><note>n</note></alt></alts>"
    var reference = SectionStreamParser(schema: .fix)
    reference.feed(clean)
    let expected = reference.finish().sections
    var parser = SectionStreamParser(schema: .fix)
    parser.feed(
      "<best>b</best><gloss>g</gloss><alts><alt \"><text'>t</text><note >n</note></alt></alts>")
    let result = parser.finish()
    #expect(!result.isMalformed)
    #expect(result.sections == expected)
    var truncated = SectionStreamParser(schema: .fix)
    truncated.feed("<best>b</best><gloss>g</gloss><alts><alt \"><text'>t")
    #expect(truncated.finish().isMalformed)
  }

  /// #463: gpt-6-luna writes term cards as if they nested, leaving `</term>` out or moving every
  /// `</term>` to the end. A complete card ends at the next `<term>` or at `</terms>`.
  @Test func termCardsLeftOpenAreRecovered() {
    func card(_ word: String) -> String {
      "<word>\(word)</word><meaning>m \(word)</meaning><here>h \(word)</here>"
    }
    let prefix = "<translation>t</translation><plain>p</plain>"
    func sections(_ terms: String) -> [SectionNode] {
      var parser = SectionStreamParser(schema: .explainQuick)
      parser.feed(prefix + terms)
      return parser.finish().sections
    }
    let one = sections("<terms><term>\(card("a"))</term></terms>")
    let two = sections("<terms><term>\(card("a"))</term><term>\(card("b"))</term></terms>")
    let three = sections(
      "<terms><term>\(card("a"))</term><term>\(card("b"))</term><term>\(card("c"))</term></terms>")
    for (terms, expected) in [
      ("<terms><term>\(card("a"))<term>\(card("b"))</term></terms>", two),
      ("<terms><term>\(card("a"))<term>\(card("b"))</terms>", two),
      ("<terms><term>\(card("a"))<term>\(card("b"))</term></term></terms>", two),
      (
        "<terms><term>\(card("a"))<term>\(card("b"))<term>\(card("c"))</term></term></term></terms>",
        three
      ),
      ("<terms><term>\(card("a"))<term>\(card("b"))<term>\(card("c"))</terms>", three),
      ("<terms><term>\(card("a"))</terms>", one),
      // Stray text inside a container was always dropped; a misspelt </term> is such text.
      ("<terms><term>\(card("a"))</termm></terms>", one),
    ] {
      let text = prefix + terms
      for split in 0...text.count {
        var parser = SectionStreamParser(schema: .explainQuick)
        parser.feed(String(text.prefix(split)))
        parser.feed(String(text.dropFirst(split)))
        let result = parser.finish()
        #expect(!result.isMalformed, "\(terms) split \(split)")
        #expect(result.sections == expected, "\(terms) split \(split)")
      }
    }
    for terms in [
      // Incomplete cards fail instead of merging their fields.
      "<terms><term><word>a</word><term>\(card("b"))</term></terms>",
      "<terms><term><word>a</word><term><meaning>m</meaning><here>h</here></terms>",
      "<terms><term><word>a</word><meaning>m</meaning></terms>",
      // </terms> written for </term> would end the list early and drop the next card.
      "<terms><term>\(card("a"))</terms><term>\(card("b"))</terms></terms>",
      "<terms><term>\(card("a"))</terms><term>\(card("b"))</term></terms>",
      // A card after the list closed would be dropped as trailing text.
      "<terms><term>\(card("a"))<term>\(card("b"))</term></terms><term>\(card("c"))</term></terms>",
      // A field missing its closer swallows the next card, which then reads as one card.
      "<terms><term><word>a</word><meaning>m</meaning><here>h<term>\(card("b"))</terms>",
      // A truncated reply, a missing </terms> and a garbled tag.
      "<terms><term>\(card("a"))<term>\(card("b"))",
      "<terms><term><word>a</word><meaning>m</meaning>< x>h</here></term></terms>",
    ] {
      var parser = SectionStreamParser(schema: .explainQuick)
      parser.feed(prefix + terms)
      #expect(parser.finish().isMalformed, "\(terms)")
    }
  }

  /// #467: Haiku closes `<ipa>` with `</parameter>` (once `</antml>`), deepseek and Gemini close
  /// `<meaning>` with `</here>`, and Gemini ends a one-card list with a second `</term>` instead of
  /// `</terms>`. A field ends at any closing tag that the card's next field or `</term>` follows;
  /// a list ends at a repeated `</term>` that ends the reply.
  @Test func wronglyNamedClosersAreRecovered() {
    let head = "<translation>t</translation><plain>p</plain><terms>"
    func card(_ word: String) -> String {
      "<term><word>\(word)</word><ipa>/i/</ipa><meaning>m</meaning><here>h</here></term>"
    }
    func parse(_ text: String, schema: SectionSchema = .explainQuick) -> SectionsSnapshot {
      var parser = SectionStreamParser(schema: schema)
      parser.feed(text)
      return parser.finish()
    }
    let one = parse(head + card("w") + "</terms>").sections
    let three = parse(head + card("a") + card("b") + card("w") + "</terms>").sections
    // The first card leaves out </term> (#463); the strict reading fails at the second card's
    // </term>, its fields counted twice, so every split in the third card reaches the wrong closer
    // in an already recovering parser.
    let open =
      head + "<term><word>a</word><ipa>/i/</ipa><meaning>m</meaning><here>h</here>" + card("b")
    for (text, expected) in [
      (
        "<term><word>w</word><ipa>/i/</parameter><meaning>m</meaning><here>h</here></term></terms>",
        one
      ),
      (
        "<term><word>w</word>\n<ipa>/i/</antml>\n<meaning>m</meaning>\n<here>h</here>\n</term>\n</terms>",
        one
      ),
      (
        "<term><word>w</word><ipa>/i/</param.name><meaning>m</meaning><here>h</here></term></terms>",
        one
      ),
      ("<term><word>w</word><ipa>/i/</参数><meaning>m</meaning><here>h</here></term></terms>", one),
      ("<term><word>w</word><ipa>/i/</ipa><meaning>m</here> <here>h</here></term></terms>", one),
      ("<term><word>w</word><ipa>/i/</ipa><meaning>m</meaning><here>h</wrong></term></terms>", one),
      (card("w") + "</term>", one),
      (card("w") + "</term>\n", one),
    ] {
      for (whole, result) in [(head + text, expected), (open + text, three)] {
        for split in 0...whole.count {
          var parser = SectionStreamParser(schema: .explainQuick)
          parser.feed(String(whole.prefix(split)))
          parser.feed(String(whole.dropFirst(split)))
          let snapshot = parser.finish()
          #expect(!snapshot.isMalformed, "\(whole) split \(split)")
          #expect(snapshot.sections == result, "\(whole) split \(split)")
        }
      }
    }
    for text in [
      // The card is still incomplete once the field is closed.
      "<term><word>w</word><ipa>/i/</parameter></term></terms>",
      // Text after the wrong closer: the field's end is not known.
      "<term><word>w</word><ipa>/i/</ipa><meaning>m</here>more</here></term></terms>",
      // A field repeated, a reply that ends inside a field, a garbled opener.
      "<term><word>w</word><ipa>/i/</parameter><meaning>m</meaning><meaning>n</meaning><here>h</here></term></terms>",
      "<term><word>w</word><ipa>/i/</parameter>",
      "<term><word>w</word><ipa>/i/</ipa><meaning>m</meaning>< x>h</here></term></terms>",
      // A repeated </term> that does not end the reply.
      card("w") + "</term>x",
      // A garbled card, alone or after a good one, before a lone </term> at the end.
      "<trm><word>w</word><meaning>m</meaning><here>h</here></term>",
      card("a") + "<trm><word>w</word><meaning>m</meaning><here>h</here></term>",
    ] {
      #expect(parse(head + text).isMalformed, "\(text)")
    }
    for text in [
      // A field missing its closer, holding quoted markup or a misspelt opener: the closer pairs
      // with that markup, not with the field.
      "<term><word>w< ipa>/i/</ipa><meaning>m</meaning><here>h</here></term></terms>",
      "<term><word>w</word><meaning>m</meaning><here>wrap it in <b>x</b></term></terms>",
      // An item closer with no item closed just before it.
      "</term>",
    ] {
      #expect(parse(head + text).isMalformed, "\(text)")
    }
    // The same rules for Write alternatives and command parts.
    let alts = "<best>b</best><gloss>g</gloss><alts><alt><text>a</TEXT><note>n</note></alt></alts>"
    #expect(
      parse(alts, schema: .fix).sections
        == parse(alts.replacingOccurrences(of: "</TEXT>", with: "</text>"), schema: .fix).sections)
    #expect(!parse(alts, schema: .fix).isMalformed)
    let command = "<translation>t</translation><plain>p</plain><command><part><code>c</parameter>"
    #expect(
      !parse(command + "<does>d</does></part></command><terms></terms>", schema: .explainCommand)
        .isMalformed)
    #expect(
      parse(
        command + "<does>d<efects>e</efects></part></command><terms></terms>",
        schema: .explainCommand
      )
      .isMalformed)
    #expect(
      parse(command + "<does>d</does></part></part><terms></terms>", schema: .explainCommand)
        .isMalformed)
    // The rest of a recovered field after its item closed, in a part whose last field is optional.
    #expect(
      parse(
        "<translation>t</translation><plain>p</plain><command><part><code>c</code><does>d</b></part>"
          + "<effects>e</effects></part></command><terms></terms>", schema: .explainCommand
      ).isMalformed)
    // The rest of a recovered field, dropped in its item or after the item closed.
    for rest in [
      "<note>n</note> and this too</text></alt>", "<note>n</note></alt> the rest</text>",
    ] {
      let text = "<best>b</best><gloss>g</gloss><alts><alt><text>keep</wrong>" + rest + "</alts>"
      #expect(parse(text, schema: .fix).isMalformed, "\(rest)")
    }
    // A quoted opener is matched by its whole name: `<x->` pairs with `</x->`, `<x-note>` does not
    // pair with `</x>`.
    let alt = "<best>b</best><gloss>g</gloss><alts><alt><text>"
    #expect(parse(alt + "keep <x->v</x-><note>n</note></alt></alts>", schema: .fix).isMalformed)
    let named = parse(alt + "use <x-note>v</x><note>n</note></alt></alts>", schema: .fix)
    #expect(!named.isMalformed)
    #expect(named.sections.last?.children.first?.children.first?.text == "use <x-note>v")
    // Quoted markup before a field opener (`<b>…</b><note>`) is not a wrong closer, whether or
    // not the rest of the field follows.
    let write =
      "<best>b</best><gloss>g</gloss><alts><alt><text>keep <b>this</b><note>example</note>"
    #expect(parse(write + " and this too</text></alt></alts>", schema: .fix).isMalformed)
    #expect(parse(write + "</alt></alts>", schema: .fix).isMalformed)
  }

  /// Recovery reads a result again only when the strict reading fails, so what the strict reading
  /// accepts keeps its content; leaves and containers that appear once keep the strict rules.
  @Test func cardRecoveryOnlyRepairsWhatTheStrictReadingRejects() {
    func parse(_ schema: SectionSchema, _ text: String) -> SectionsSnapshot {
      var parser = SectionStreamParser(schema: schema)
      parser.feed(text)
      return parser.finish()
    }
    let prefix = "<translation>t</translation><plain>p</plain>"
    let card = "<word>w</word><meaning>m</meaning><here>h</here>"
    // Accepted before this change, with the same sections.
    for (stray, clean) in [
      ("<terms><term>\(card)<term></term></terms>", "<terms><term>\(card)</term></terms>"),
      ("<terms><terms><term>\(card)</term></terms></terms>", "<terms><term>\(card)</term></terms>"),
    ] {
      let result = parse(.explainQuick, prefix + stray)
      #expect(!result.isMalformed, "\(stray)")
      #expect(result.sections == parse(.explainQuick, prefix + clean).sections, "\(stray)")
    }
    let parts = "<part><code>a</code><does>d</does></part><part><code>b</code><does>e</does></part>"
    let commandParts = parse(.explainCommand, prefix + "<command>\(parts)</command><terms></terms>")
    let swapped = parse(
      .explainCommand,
      prefix
        + "<command><part><code>a</code><does>d</does></command></part><part><code>b</code><does>e</does></part></command><terms></terms>"
    )
    #expect(!swapped.isMalformed)
    #expect(swapped.sections == commandParts.sections)
    // Command parts left open are recovered like term cards.
    let open = parse(
      .explainCommand,
      prefix
        + "<command><part><code>a</code><does>d</does><part><code>b</code><does>e</does></command><terms></terms>"
    )
    #expect(!open.isMalformed)
    #expect(open.sections == commandParts.sections)
    // In a recovered reply, a card field that holds card tags may have swallowed the next card, so
    // the reply is not accepted; the same field in a reply the strict reading accepts is kept.
    let here = "see </term> here"
    let quoted = parse(
      .explainQuick,
      prefix
        + "<terms><term><word>w</word><meaning>m</meaning><here>\(here)</here><term>\(card)</terms>"
    )
    #expect(quoted.isMalformed)
    let strict = parse(
      .explainQuick,
      prefix + "<terms><term><word>w</word><meaning>m</meaning><here>\(here)</here></term></terms>")
    #expect(!strict.isMalformed)
    #expect(strict.sections.last?.children.first?.children.last?.text == here)
    // Other fields keep the strict rules: a fix quoting its own opener or its list's closer.
    let fixes = parse(
      .fix,
      "<best>b</best><gloss>g</gloss><alts><alt><text>t</text><note>n</note></alts>"
        + "<fixes><fix>use <fix> here</fix><fix>quote </fixes> too</fix></fixes>")
    #expect(!fixes.isMalformed)
    #expect(fixes.sections.last?.children.map(\.text) == ["use <fix> here", "quote </fixes> too"])
    // A container that appears once is not closed by its parent's closing tag.
    let single = SectionSchema(tags: [
      .init("outer", children: [.init("single", children: [.init("field")])])
    ])
    #expect(parse(single, "<outer><single><field>x</field></outer>").isMalformed)
    // Where both readings are valid (items with no required child), the strict one is kept.
    let loose = SectionSchema(tags: [
      .init(
        "list",
        children: [
          .init("item", children: [.init("note", minimum: 0)], minimum: 0, maximum: nil)
        ])
    ])
    let kept = parse(loose, "<list><item><note>a</note><item></item></list>")
    #expect(!kept.isMalformed)
    #expect(kept.sections.first?.children.count == 1)
  }

  /// Closing tags stay exact: prose that quotes a near-closing tag keeps its whole text.
  @Test func quotedClosingTagInProseStaysText() {
    let prose = "Replace </plain\"> and </plain > with the real tag."
    var parser = SectionStreamParser(schema: .explainQuick)
    parser.feed("<translation>t</translation><plain>\(prose)</plain><terms></terms>")
    let result = parser.finish()
    #expect(!result.isMalformed)
    #expect(result.sections.first { $0.name == "plain" }?.text == prose)
  }
}
