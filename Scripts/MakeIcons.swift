import Foundation
import ImageIO
import UniformTypeIdentifiers

/// Compile with Sources/Studio/JoonArtwork.swift and run from the repository root.
@main enum MakeIcons {
  static func main() throws {
    let root = URL(fileURLWithPath: FileManager.default.currentDirectoryPath, isDirectory: true)
    let catalog = root.appendingPathComponent("Resources/Icons.xcassets")
    let source = root.appendingPathComponent("Sources/Studio/Art")
    let info = ["author": "xcode", "version": 1] as [String: Any]
    func contents(_ directory: URL, images: [[String: String]]? = nil) throws {
      try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
      var data: [String: Any] = ["info": info]
      data["images"] = images
      try JSONSerialization.data(withJSONObject: data, options: [.sortedKeys, .prettyPrinted])
        .write(to: directory.appendingPathComponent("Contents.json"), options: .atomic)
    }
    try contents(catalog)
    var originals = [JoonMascot: CGImage]()
    for mascot in JoonMascot.portraits {
      let url = source.appendingPathComponent(mascot.file + ".png")
      guard let image = mascot.image(at: url, pixels: JoonMascot.iconSourcePixels) else {
        throw CocoaError(.fileReadCorruptFile)
      }
      originals[mascot] = image
    }
    for mascot in JoonMascot.allCases {
      let name = mascot.iconName ?? "AppIcon"
      let folder = catalog.appendingPathComponent(name + ".appiconset")
      try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
      var images = [[String: String]]()
      func save(_ size: Int, scale: Int = 1, mac: Bool) throws {
        let file = mac ? "Mac-\(size)@\(scale)x.png" : "\(name).png"
        let url = folder.appendingPathComponent(file)
        guard let rendered = mascot.icon(pixels: size * scale, mac: mac, image: { originals[$0] }),
          let destination = CGImageDestinationCreateWithURL(
            url as CFURL, UTType.png.identifier as CFString, 1, nil)
        else { throw CocoaError(.fileWriteUnknown) }
        CGImageDestinationAddImage(destination, rendered, nil)
        guard CGImageDestinationFinalize(destination) else { throw CocoaError(.fileWriteUnknown) }
        var json = [
          "size": "\(size)x\(size)", "filename": file, "idiom": mac ? "mac" : "universal",
        ]
        if mac { json["scale"] = "\(scale)x" } else { json["platform"] = "ios" }
        images.append(json)
      }
      try save(1024, mac: false)
      if mascot == .all {
        for size in [16, 32, 128, 256, 512] {
          for scale in 1...2 { try save(size, scale: scale, mac: true) }
        }
      }
      try contents(folder, images: images)
    }
  }
}
