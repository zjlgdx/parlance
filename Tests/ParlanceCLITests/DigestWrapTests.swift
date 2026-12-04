import Testing

@testable import ParlanceCLI

struct DigestWrapTests {
  @Test(arguments: [
    ("红绿蓝，白", 6, 0, "红绿\n蓝，白"),
    ("甲乙「内」", 6, 0, "甲乙\n「内」"),
    ("see `foo.b`", 7, 0, "see\n`foo.b`"),
    ("abc 你好", 6, 2, "abc 你\n  好"),
    ("甲乙丙 ，丁", 6, 0, "甲乙\n丙 ，\n丁"),
    ("甲「 乙丙", 5, 0, "甲\n「 乙\n丙"),
    ("abcdefgh", 4, 0, "abcd\nefgh"),
    ("e\u{301} Ａ字", 6, 0, "e\u{301} Ａ字"),
  ])
  func wraps(_ text: String, _ width: Int, _ indent: Int, _ expected: String) {
    #expect(TerminalWrap.wrap(text, columns: width, indent: indent) == expected)
  }
}

extension DigestWrapTests {
  @Test func ioctlThenEnvironmentThenDefault() throws {
    var env = try SessionWatchFixture().environment()
    #expect(env.watchColumns == 80)
    env.variables["COLUMNS"] = "56"
    env.terminalColumns = { 0 }
    #expect(env.watchColumns == 56)
    env.terminalColumns = { 40 }
    #expect(env.watchColumns == 40)
    env.terminalColumns = { 140 }
    #expect(env.watchColumns == 100)
    env.terminalColumns = { nil }
    env.variables["COLUMNS"] = "-2"
    #expect(env.watchColumns == 80)
  }
}
