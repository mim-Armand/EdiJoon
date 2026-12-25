#if os(macOS)
  import SwiftUI
  enum Capture {
    @MainActor static func run(folder: String, only: [Int]) {
      _ = NSApplication.shared
      NSApp.setActivationPolicy(.prohibited)
      for (sub, w, h) in [("", 1280, 800), ("ipad", 1194, 834), ("iphone", 402, 874)] {
        let directory = URL(fileURLWithPath: folder).appendingPathComponent(sub)
        try! FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let size = NSSize(width: w, height: h)
        for design in Concept.allCases where only.isEmpty || only.contains(design.id) {
          autoreleasepool {
            let window = NSWindow(
              contentRect: .init(origin: .zero, size: size), styleMask: .borderless,
              backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            window.appearance = NSAppearance(named: design.light ? .aqua : .darkAqua)
            let content = Editor(design: design, capture: true, desktop: sub.isEmpty)
              .padding(.vertical, sub == "iphone" ? 24 : 0)
              .frame(width: size.width, height: size.height)
              .background(design.light ? Color(hex: 0xf6f6f4) : .night)
            let host = NSHostingView(rootView: content)
            window.contentView = host
            host.frame = .init(origin: .zero, size: size)
            window.makeFirstResponder(nil)
            RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.18))
            host.layoutSubtreeIfNeeded()
            window.display()
            let pixels = 2
            let rep = NSBitmapImageRep(
              bitmapDataPlanes: nil, pixelsWide: w * pixels, pixelsHigh: h * pixels,
              bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
              colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
            rep.size = size
            host.cacheDisplay(in: host.bounds, to: rep)
            let url = directory.appendingPathComponent(design.number + ".png")
            try! rep.representation(using: .png, properties: [:])!.write(to: url)
            print("Rendered", sub, design.name)
            window.close()
          }
        }
      }
    }
  }
#endif
