import Foundation

enum CreatorFiles {
  static var root: URL {
    URL.applicationSupportDirectory.appendingPathComponent(
      Bundle.main.bundleIdentifier ?? "EdiJoon", isDirectory: true
    )
    .appendingPathComponent("Creator", isDirectory: true)
  }
  static func newFile(ext: String, stem: String = "Recording") throws -> URL {
    guard !ext.isEmpty, ext.count <= 12, ext.allSatisfy({ $0.isLetter || $0.isNumber }) else {
      throw CocoaError(.fileWriteInvalidFileName)
    }
    let folder = root.appendingPathComponent("Media", isDirectory: true).appendingPathComponent(
      UUID().uuidString, isDirectory: true)
    let name = String(stem.prefix(80)).components(
      separatedBy: CharacterSet(charactersIn: "/:\0").union(.controlCharacters)
    ).joined(separator: "-")
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    return folder.appendingPathComponent(["", ".", ".."].contains(name) ? "Recording" : name)
      .appendingPathExtension(ext)
  }
}
