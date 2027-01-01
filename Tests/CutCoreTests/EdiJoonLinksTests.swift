import Foundation
import Testing

@testable import StudioApp

@Test func settingsLinksPointToPublicDocumentsWithSupportContact() throws {
  let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
    .deletingLastPathComponent().deletingLastPathComponent()
  for (url, file, related) in [
    (EdiJoonLinks.privacyPolicy, "Privacy.md", "Support.md"),
    (EdiJoonLinks.support, "Support.md", "Privacy.md"),
  ] {
    #expect(url.absoluteString == "https://github.com/mim-Armand/EdiJoon/blob/main/Docs/\(file)")
    let page = try String(contentsOf: root.appendingPathComponent("Docs/\(file)"), encoding: .utf8)
    #expect(page.contains("mailto:seltzer.wisdom7h@icloud.com"))
    #expect(page.contains("](\(related))"))
  }
}

@Test func settingsLinkTranslationsIncludeTheBrowserHint() throws {
  let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
    .deletingLastPathComponent().deletingLastPathComponent()
  for locale in ["es", "fa"] {
    let url = root.appendingPathComponent(
      "Sources/Studio/Localization/\(locale).lproj/Localizable.strings")
    let strings =
      try PropertyListSerialization.propertyList(
        from: Data(contentsOf: url), format: nil) as? [String: String]
    for key in [
      "Privacy Policy", "Support", "These pages open on GitHub in English.",
      "Opens in your browser",
    ] {
      #expect(strings?[key]?.isEmpty == false, "Missing \(locale) translation for \(key)")
    }
  }
}
