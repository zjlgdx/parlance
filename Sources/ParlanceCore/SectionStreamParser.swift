import Foundation

public struct SectionSchema: Sendable, Equatable {
  public struct Tag: Sendable, Equatable {
    public var name: String
    public var children: [Tag]
    public var minimum: Int
    public var maximum: Int?
    public var retainedLimit: Int?
    /// A closed leaf with only whitespace makes the whole response malformed.
    public var nonEmpty: Bool

    public init(
      _ name: String, children: [Tag] = [], minimum: Int = 1, maximum: Int? = 1,
      retainedLimit: Int? = nil, nonEmpty: Bool = false
    ) {
      self.name = name
      self.children = children
      self.minimum = minimum
      self.maximum = maximum
      self.retainedLimit = retainedLimit
      self.nonEmpty = nonEmpty
    }
  }
  public var tags: [Tag]
  public init(tags: [Tag]) { self.tags = tags }

  public static let explainQuick = SectionSchema(tags: [
    Tag("translation", nonEmpty: true), Tag("plain", nonEmpty: true),
    Tag(
      "terms",
      children: [
        Tag(
          "term",
          children: [
            Tag("word", nonEmpty: true), Tag("ipa", minimum: 0), Tag("meaning", nonEmpty: true),
            Tag("here"),
          ],
          minimum: 0, maximum: nil)
      ]),
  ])
  public static let explainCode = SectionSchema(tags: [
    Tag("translation", minimum: 0), Tag("plain", nonEmpty: true), explainQuick.tags[2],
  ])
  public static let explainQuickPlain = SectionSchema(tags: [
    Tag("source", nonEmpty: true), Tag("translation", minimum: 0), Tag("plain", nonEmpty: true),
    explainQuick.tags[2],
  ])
  public static let explainTranslation = SectionSchema(tags: [Tag("translation", nonEmpty: true)])
  public static let explainCommand: SectionSchema = {
    var tags = explainQuick.tags
    tags.insert(
      Tag(
        "command",
        children: [
          Tag(
            "part",
            children: [
              Tag("code", nonEmpty: true), Tag("does", nonEmpty: true), Tag("effects", minimum: 0),
            ], maximum: nil)
        ]), at: 2)
    return SectionSchema(tags: tags)
  }()
  public static let explainDigest = SectionSchema(tags: [
    Tag("gist"), Tag("asks", children: [Tag("ask", minimum: 0, maximum: nil, nonEmpty: true)]),
    Tag(
      "terms",
      children: [
        Tag(
          "term",
          children: [
            Tag("word", nonEmpty: true), Tag("meaning", nonEmpty: true),
            Tag("here", nonEmpty: true),
          ],
          minimum: 0, maximum: nil)
      ]),
  ])
  public static let explainDocument = SectionSchema(tags: [
    Tag("gist", nonEmpty: true),
    Tag("decisions", children: [Tag("decision", minimum: 0, maximum: nil, nonEmpty: true)]),
    Tag(
      "parts",
      children: [
        Tag(
          "part", children: [Tag("heading", nonEmpty: true), Tag("plain", nonEmpty: true)],
          maximum: nil)
      ]),
    explainQuick.tags[2],
  ])
  public static let explainVocab = SectionSchema(tags: [Tag("vocab", nonEmpty: true)])
  public static let explainDomain = SectionSchema(tags: [Tag("domain", nonEmpty: true)])

  public static let fix = SectionSchema(tags: [
    Tag("best"), Tag("gloss"),
    Tag(
      "alts",
      children: [
        Tag("alt", children: [Tag("text"), Tag("note")], maximum: nil, retainedLimit: 2)
      ]),
    Tag("fixes", children: [Tag("fix", maximum: nil)], minimum: 0),
  ])
}

public struct SectionNode: Sendable, Equatable {
  public var name: String
  public var text: String
  public var children: [SectionNode]
  public var isClosed: Bool
}

public struct SectionsSnapshot: Sendable, Equatable {
  public var sections: [SectionNode]
  public var rawText: String
  public var isFinished: Bool
  public var isMalformed: Bool
}

/// Recognises only the current container's children and the current section's closing tag.
/// An undecidable tag prefix stays buffered; unknown markup is ordinary text.
public struct SectionStreamParser: Sendable, Equatable {
  private struct Frame: Sendable, Equatable {
    var tag: SectionSchema.Tag
    var text = ""
    var children: [SectionNode] = []
    var counts: [String: Int] = [:]
    /// #467, recovering reading: the name of the last child closed here and whether text was
    /// dropped since.
    var lastClosed: String?
    var droppedText = false
    var node: SectionNode {
      SectionNode(
        name: tag.name, text: text.trimmingCharacters(in: .whitespacesAndNewlines),
        children: children, isClosed: false)
    }
  }
  private let schema: SectionSchema
  private var stack: [Frame] = []
  private var roots: [SectionNode] = []
  private var counts: [String: Int] = [:]
  private var raw = ""
  private var pending = ""
  private var ended = false
  private var invalid = false
  /// #467: a field was ended by a wrongly named closer (recovering reading).
  private var recoveredField = false
  /// #463: the recovering reading. The parser starts strict and switches, by reading `raw` again,
  /// only once the strict reading is already malformed, so every result the strict reading accepts
  /// is unchanged. The switch happens mid-stream when it can, so streamed sections come from the
  /// reading that may end eligible (the terminal prints a closed section only once).
  private let recovers: Bool

  public init(schema: SectionSchema = .fix) { self.init(schema: schema, recovers: false) }

  private init(schema: SectionSchema, recovers: Bool) {
    self.schema = schema
    self.recovers = recovers
  }

  public var snapshot: SectionsSnapshot {
    var nodes = roots
    var open: SectionNode?
    for frame in stack.reversed() {
      var node = frame.node
      if let child = open {
        let rule = frame.tag.children.first { $0.name == child.name }
        if rule?.retainedLimit == nil
          || node.children.filter({ $0.name == child.name }).count < rule!.retainedLimit!
        {
          node.children.append(child)
        }
      }
      open = node
    }
    if let open { nodes.append(open) }
    return SectionsSnapshot(
      sections: nodes, rawText: raw, isFinished: ended, isMalformed: ended && invalid)
  }

  public mutating func feed(_ chunk: String) {
    guard !ended else { return }
    raw += chunk
    pending += chunk
    consume(final: false)
    if invalid && !recovers { self = Self.recovering(schema, raw) }
  }

  @discardableResult
  public mutating func finish() -> SectionsSnapshot {
    guard !ended else { return snapshot }
    consume(final: true)
    invalid = invalid || !stack.isEmpty || !validCounts(counts, rules: schema.tags)
    ended = true
    if invalid && !recovers {
      var retry = Self.recovering(schema, raw)
      if !retry.finish().isMalformed { self = retry }
    }
    return snapshot
  }

  private static func recovering(_ schema: SectionSchema, _ raw: String) -> SectionStreamParser {
    var parser = SectionStreamParser(schema: schema, recovers: true)
    parser.feed(raw)
    return parser
  }

  private func validCounts(_ counts: [String: Int], rules: [SectionSchema.Tag]) -> Bool {
    rules.allSatisfy { rule in
      let count = counts[rule.name, default: 0]
      return count >= rule.minimum && (rule.maximum == nil || count <= rule.maximum!)
    }
  }

  private enum TagMatch {
    case none, partial
    case full(Int)
  }

  /// Matches `prefix` + `>` at the start of `text`. An opening tag tolerates quotes and spaces
  /// before `>` (#439: models sometimes write `<plain">` or `<plain >`). A closing tag stays
  /// exact: a leaf that quotes `</plain">` in its prose must not end there (except for the fields
  /// of repeated items in the recovering reading, see `wrongClose`). Known limit: prose
  /// outside a section that quotes such an opener (`use <best"> below`) opens the section there.
  private static func match(_ prefix: String, in text: String, tolerant: Bool) -> TagMatch {
    var tail = text.unicodeScalars[...]
    for scalar in prefix.unicodeScalars {
      guard let next = tail.first else { return .partial }
      guard next == scalar else { return .none }
      tail = tail.dropFirst()
    }
    while tolerant, let next = tail.first, " \t\"'".unicodeScalars.contains(next) {
      tail = tail.dropFirst()
    }
    guard let next = tail.first else { return .partial }
    return next == ">" ? .full(text.unicodeScalars.count - tail.count + 1) : .none
  }

  private mutating func consume(final: Bool) {
    while !pending.isEmpty {
      let rules = stack.last?.tag.children ?? schema.tags
      var partial = false
      if let frame = stack.last {
        switch Self.match("</\(frame.tag.name)", in: pending, tolerant: false) {
        case .full(let length):
          pending.unicodeScalars.removeFirst(length)
          closeSection()
          continue
        case .partial: partial = true
        case .none: break
        }
      }
      if recovers {
        switch impliedClose() {
        case .full:
          closeSection()  // the tag stays pending and is read again in the parent
          continue
        case .partial: partial = true
        case .none: break
        }
        switch wrongClose(final: final) {
        case .full(let length):
          pending.unicodeScalars.removeFirst(length)
          recoveredField = recoveredField || stack.last?.tag.children.isEmpty == true
          closeSection()
          continue
        case .partial: partial = true
        case .none: break
        }
      }
      var opened: (SectionSchema.Tag, Int)?
      for rule in rules where opened == nil {
        switch Self.match("<\(rule.name)", in: pending, tolerant: true) {
        case .full(let length): opened = (rule, length)
        case .partial: partial = true
        case .none: break
        }
      }
      if let (rule, length) = opened {
        pending.unicodeScalars.removeFirst(length)
        if stack.isEmpty {
          counts[rule.name, default: 0] += 1
        } else {
          stack[stack.count - 1].counts[rule.name, default: 0] += 1
        }
        stack.append(Frame(tag: rule))
        continue
      }
      if !final && partial { return }
      let scalar = pending.unicodeScalars.removeFirst()
      if let frame = stack.last, frame.tag.children.isEmpty {
        stack[stack.count - 1].text.unicodeScalars.append(scalar)
      } else if recovers, !stack.isEmpty, !scalar.properties.isWhitespace {
        // Text dropped inside a container. Once a field was ended by a wrong closer it may be the
        // rest of that field, here or after its item closed (`<text>a</b><note>n</note></alt>
        // b</text>`), so the reply is not accepted.
        stack[stack.count - 1].droppedText = true
        invalid = invalid || recoveredField
      } else if recovers && stack.isEmpty && !scalar.properties.isWhitespace {
        // Outside every section: in the recovering reading this may be the rest of a list that an
        // implied close ended too early, so the reply is not accepted. (Every repeatable item's
        // parent is a top-level section in the current schemas.)
        invalid = true
      }
    }
  }

  /// #463, recovering reading only: models sometimes write repeated cards as if they nested
  /// (`<term>…</here><term>…`) and leave out `</term>` or move every `</term>` to the end. Inside a
  /// repeatable container (`term`, `part`, `alt`), the same tag's opener or the parent's closing tag
  /// ends the open item, which then passes the usual required and non-empty checks. Leaves, whose
  /// text may quote tags, and containers that appear once keep these rules (fields of repeated
  /// items have their own, see `wrongClose`).
  private func impliedClose() -> TagMatch {
    guard let frame = stack.last, Self.isRepeatedItem(frame.tag) else { return .none }
    let sibling = Self.match("<\(frame.tag.name)", in: pending, tolerant: true)
    guard case .none = sibling, stack.count > 1 else { return sibling }
    return Self.match("</\(stack[stack.count - 2].tag.name)", in: pending, tolerant: false)
  }

  /// #467, recovering reading only: models close a field with the wrong name (`<ipa>…</parameter>`,
  /// `<meaning>…</here>`) or end a list with a second `</term>` instead of `</terms>`. A field of a
  /// repeated item ends at any closing tag that the item's next field or its own closing tag
  /// follows; a list ends at a repeated item's closing tag that ends the reply. The tag is dropped.
  /// A wrong closer followed by text, or at the very end of a field, keeps the reply malformed.
  private func wrongClose(final: Bool) -> TagMatch {
    guard let frame = stack.last else { return .none }
    let closer = Self.anyClosingTag(in: pending)
    guard case .full(let name, let length) = closer else {
      if case .partial = closer { return .partial }
      return .none
    }
    let rest = pending.unicodeScalars.dropFirst(length).drop { $0.properties.isWhitespace }
    if frame.tag.children.isEmpty {
      // A closer whose opener the field already holds pairs with that quoted markup
      // (`<does>d<efects>e</efects>`), not with the field.
      guard stack.count > 1, case let item = stack[stack.count - 2].tag, Self.isRepeatedItem(item),
        frame.text.range(
          of: "<\\s*\(NSRegularExpression.escapedPattern(for: name))(?=[\\s\"'/>]|$)",
          options: .regularExpression) == nil
      else { return .none }
      let next = String(rest)
      var partial = rest.isEmpty
      for match in item.children.map({ Self.match("<\($0.name)", in: next, tolerant: true) })
        + [Self.match("</\(item.name)", in: next, tolerant: false)]
      {
        switch match {
        case .full: return .full(length)
        case .partial: partial = true
        case .none: break
        }
      }
      return partial && !final ? .partial : .none
    }
    guard !Self.isRepeatedItem(frame.tag), frame.lastClosed == name, !frame.droppedText,
      frame.tag.children.contains(where: { $0.name == name && Self.isRepeatedItem($0) }),
      rest.isEmpty
    else { return .none }
    return final ? .full(length) : .partial
  }

  private enum Closer {
    case none, partial
    case full(String, Int)
  }

  /// A closing tag with any name (no space, `<`, `>` or `/`) at the start of `text`.
  private static func anyClosingTag(in text: String) -> Closer {
    var tail = text.unicodeScalars[...]
    for scalar in "</".unicodeScalars {
      guard let next = tail.first else { return .partial }
      guard next == scalar else { return .none }
      tail = tail.dropFirst()
    }
    var name = ""
    while let next = tail.first, !next.properties.isWhitespace,
      !"<>/".unicodeScalars.contains(next)
    {
      name.unicodeScalars.append(next)
      tail = tail.dropFirst()
    }
    guard let next = tail.first else { return .partial }
    guard next == ">", !name.isEmpty else { return .none }
    return .full(name, text.unicodeScalars.count - tail.count + 1)
  }

  private static func isRepeatedItem(_ tag: SectionSchema.Tag) -> Bool {
    !tag.children.isEmpty && (tag.maximum.map { $0 > 1 } ?? true)
  }

  /// Recovering reading only: a field of a repeated item whose text holds that item's tags may have
  /// swallowed the next item because its own closing tag is missing (`<here>h<term><word>b…`), so
  /// the reply is not accepted.
  private func swallowedStructure(_ leaf: Frame) -> Bool {
    guard recovers, leaf.tag.children.isEmpty, let item = stack.last,
      Self.isRepeatedItem(item.tag)
    else { return false }
    var names = [item.tag.name] + item.tag.children.map(\.name)
    if stack.count > 1 { names.append(stack[stack.count - 2].tag.name) }
    return names.contains { leaf.text.contains("<\($0)") || leaf.text.contains("</\($0)") }
  }

  private mutating func closeSection() {
    let frame = stack.removeLast()
    invalid = invalid || !validCounts(frame.counts, rules: frame.tag.children)
    invalid = invalid || swallowedStructure(frame)
    var node = frame.node
    invalid = invalid || (frame.tag.nonEmpty && node.text.isEmpty)
    node.isClosed = true
    if stack.isEmpty {
      roots.append(node)
    } else {
      stack[stack.count - 1].lastClosed = frame.tag.name
      stack[stack.count - 1].droppedText = false
      let count = stack[stack.count - 1].counts[frame.tag.name, default: 0]
      if frame.tag.retainedLimit == nil || count <= frame.tag.retainedLimit! {
        stack[stack.count - 1].children.append(node)
      }
    }
  }
}
