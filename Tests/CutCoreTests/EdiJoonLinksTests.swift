import Foundation
import Testing

@testable import StudioApp

@Test func settingsLinksPointToPublicDocumentsWithSupportContact() throws {
  let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
    .deletingLastPathComponent().deletingLastPathComponent()
  for (url, file) in [
    (EdiJoonLinks.privacyPolicy, "Privacy.md"), (EdiJoonLinks.support, "Support.md"),
  ] {
    #expect(url.absoluteString == "https://github.com/mim-Armand/EdiJoon/blob/main/Docs/\(file)")
    let page = try String(contentsOf: root.appendingPathComponent("Docs/\(file)"), encoding: .utf8)
    #expect(page.contains("mailto:seltzer.wisdom7h@icloud.com"))
  }
}
