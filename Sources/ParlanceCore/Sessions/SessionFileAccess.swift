import Foundation

public struct SessionFileAccess: Sendable {
  public var homeDirectory: String
  public var variables: [String: String]
  /// Returns full paths, as used by modificationDate and readLines.
  public var listDirectory: @Sendable (String) throws -> [String]
  public var modificationDate: @Sendable (String) throws -> Date
  public var readLines: @Sendable (String, (Data) -> Bool) throws -> Void

  public init(
    homeDirectory: String, variables: [String: String],
    listDirectory: @escaping @Sendable (String) throws -> [String],
    modificationDate: @escaping @Sendable (String) throws -> Date,
    readLines: @escaping @Sendable (String, (Data) -> Bool) throws -> Void
  ) {
    self.homeDirectory = homeDirectory
    self.variables = variables
    self.listDirectory = listDirectory
    self.modificationDate = modificationDate
    self.readLines = readLines
  }

  public static func live(variables: [String: String]) -> Self {
    Self(
      homeDirectory: FileManager.default.homeDirectoryForCurrentUser.path, variables: variables,
      listDirectory: { path in
        try FileManager.default.contentsOfDirectory(atPath: path).map {
          URL(fileURLWithPath: path).appendingPathComponent($0).path
        }
      },
      modificationDate: { path in
        let attributes = try FileManager.default.attributesOfItem(atPath: path)
        guard attributes[.type] as? FileAttributeType == .typeRegular,
          let date = attributes[.modificationDate] as? Date
        else { throw CocoaError(.fileReadUnknown) }
        return date
      }, readLines: { try SessionLines.read($0, visit: $1) })
  }
}
