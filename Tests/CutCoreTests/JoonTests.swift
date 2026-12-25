import Foundation
import ImageIO
import Testing

@testable import StudioApp

@Test func allFourJoonPortraitsAreDistinctAndStableWithinALaunch() async throws {
  #expect(Set(JoonMascot.portraits) == [.chai, .tehran76, .poet, .colorist])
  let images = JoonImages()
  var originals = Set<Data>()
  for mascot in JoonMascot.portraits {
    #expect(mascot.portrait == mascot)
    let picture = try #require(await images.portrait(mascot))
    #expect(picture.width == 256 && picture.height == 256)
    #expect(![.none, .noneSkipFirst, .noneSkipLast].contains(picture.alphaInfo))
    let pixels = try #require(picture.dataProvider?.data) as Data
    originals.insert(pixels)
    let cached = await images.portrait(mascot)
    #expect(picture === cached)
  }
  #expect(originals.count == 4)
  let automatic = try #require(await images.portrait(.all))
  let selected = await images.portrait(JoonMascot.launchPortrait)
  #expect(automatic === selected)
}

@Test func iconPickerMatchesThePrimaryIconAndFourAlternates() async throws {
  let images = JoonImages()
  var rendered = Set<Data>()
  #expect(JoonMascot.all.iconName == nil)
  #expect(
    Set(JoonMascot.allCases.compactMap(\.iconName)) == [
      "JoonChai", "JoonTehran76", "JoonPoet", "JoonColorist",
    ])
  for choice in JoonMascot.allCases {
    let image = try #require(await images.icon(choice))
    #expect(image.width == 192 && image.height == 192)
    #expect(image.alphaInfo == .noneSkipLast)
    let pixels = try #require(image.dataProvider?.data) as Data
    rendered.insert(pixels)
    let cached = await images.icon(choice)
    #expect(image === cached)
  }
  #expect(rendered.count == 5)
  var originals = [JoonMascot: CGImage]()
  for mascot in JoonMascot.portraits {
    let portrait = try #require(await images.portrait(mascot))
    originals[mascot] = portrait
  }
  var requested = [JoonMascot]()
  let icon = JoonMascot.all.icon(pixels: 128, mac: true) { mascot in
    requested.append(mascot)
    return originals[mascot]
  }
  #expect(icon?.width == 128)
  #expect(requested == JoonMascot.portraits)
  let missing = JoonMascot.all.icon(pixels: 128, mac: true) { mascot in
    mascot == .poet ? nil : originals[mascot]
  }
  #expect(missing == nil)
}

@Test func iconCatalogContainsOpaqueHomeScreenIconsAndCompleteMacSizes() throws {
  let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
    .deletingLastPathComponent().deletingLastPathComponent()
  let catalog = root.appendingPathComponent("Resources/Icons.xcassets")
  for choice in JoonMascot.allCases {
    let folder = catalog.appendingPathComponent((choice.iconName ?? "AppIcon") + ".appiconset")
    let json = try Data(contentsOf: folder.appendingPathComponent("Contents.json"))
    let object = try #require(JSONSerialization.jsonObject(with: json) as? [String: Any])
    let images = try #require(object["images"] as? [[String: String]])
    let ios = images.filter { $0["platform"] == "ios" && $0["idiom"] == "universal" }
    #expect(ios.count == 1)
    let sizes = images.filter { $0["idiom"] == "mac" }.map {
      ($0["size"] ?? "") + "@" + ($0["scale"] ?? "")
    }
    if choice == .all {
      let expected = [16, 32, 128, 256, 512].flatMap { size in
        [1, 2].map { "\(size)x\(size)@\($0)x" }
      }
      #expect(sizes.sorted() == expected.sorted())
    } else {
      #expect(sizes.isEmpty)
    }
    for item in images {
      let name = try #require(item["filename"])
      let url = folder.appendingPathComponent(name)
      let source = try #require(CGImageSourceCreateWithURL(url as CFURL, nil))
      let image = try #require(CGImageSourceCreateImageAtIndex(source, 0, nil))
      #expect(image.width == image.height)
      if item["idiom"] == "mac" {
        let scale = item["scale"] == "2x" ? 2 : 1
        let points = image.width / scale
        #expect(item["size"] == "\(points)x\(points)")
        #expect(![.none, .noneSkipFirst, .noneSkipLast].contains(image.alphaInfo))
      } else {
        #expect(image.width == 1024)
        #expect([.none, .noneSkipFirst, .noneSkipLast].contains(image.alphaInfo))
      }
    }
  }
}

@Test @MainActor func simultaneousIconRequestsKeepOneSystemChoiceAcrossWindows() async throws {
  let name = "EdiJoon.IconTests.\(UUID().uuidString)"
  let defaults = try #require(UserDefaults(suiteName: name))
  defer { defaults.removePersistentDomain(forName: name) }
  let controller = JoonIconChange()
  controller.reconcile(iconName: nil, defaults: defaults)
  try await controller.select(.chai, defaults: defaults) {
    #expect(controller.pending)
    await Task.yield()
    controller.reconcile(iconName: "JoonPoet", defaults: defaults)
    try await controller.select(.colorist, defaults: defaults) {
      Issue.record("A second window tried to change the icon during confirmation.")
    }
    #expect(defaults.string(forKey: JoonMascot.key) == "all")
  }
  #expect(!controller.pending)
  #expect(defaults.string(forKey: JoonMascot.key) == "chai")

  do {
    try await controller.select(.tehran76, defaults: defaults) { throw CancellationError() }
    Issue.record("A failed system change was accepted.")
  } catch is CancellationError {}
  #expect(!controller.pending)
  #expect(defaults.string(forKey: JoonMascot.key) == "chai")
  controller.reconcile(iconName: "JoonColorist", defaults: defaults)
  #expect(defaults.string(forKey: JoonMascot.key) == "colorist")
  controller.reconcile(iconName: nil, defaults: defaults)
  #expect(defaults.string(forKey: JoonMascot.key) == "all")
}

#if os(macOS)
  @Test func cancelledDockRenderSkipsItsDecode() async {
    let job = Task {
      withUnsafeCurrentTask { $0?.cancel() }
      return await JoonImages().dock(.chai)
    }
    let result = await job.value
    #expect(result == nil)
  }
#endif
