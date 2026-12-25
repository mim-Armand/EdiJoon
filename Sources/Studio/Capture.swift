#if os(macOS)
  import SwiftUI
  enum Capture {
    @MainActor static func run(folder: String, only: [Int], timelines: Bool, paired: Bool = false) {
      _ = NSApplication.shared
      NSApp.setActivationPolicy(.prohibited)
      for (sub, w, h) in [("", 1280, 800), ("ipad", 1194, 834), ("iphone", 402, 874)] {
        let directory = URL(fileURLWithPath: folder).appendingPathComponent(sub)
        try! FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let size = NSSize(width: w, height: h)
        let group = paired ? TimelineDesign.paired : TimelineDesign.original
        let items = Array(1...(timelines ? group.count : Concept.allCases.count))
        for item in items where only.isEmpty || only.contains(item) {
          for skim in (timelines ? [false, true] : [false]) {
            autoreleasepool {
              let design = Concept.allCases[item - 1]
              let timeline = group[(item - 1) % group.count]
              let light = timelines ? timeline.light : design.light
              let window = NSWindow(
                contentRect: .init(origin: .zero, size: size), styleMask: .borderless,
                backing: .buffered, defer: false)
              window.isReleasedWhenClosed = false
              window.appearance = NSAppearance(named: light ? .aqua : .darkAqua)
              let base =
                timelines
                ? AnyView(
                  TimelineRoom(
                    design: timeline, desktop: sub.isEmpty, capture: true, reviewing: skim))
                : AnyView(Editor(design: design, capture: true, desktop: sub.isEmpty))
              let content =
                base
                .padding(.vertical, sub == "iphone" ? 24 : 0)
                .frame(width: size.width, height: size.height)
                .background(timelines ? timeline.surface : light ? Color(hex: 0xf6f6f4) : .night)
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
              let url = directory.appendingPathComponent(
                (timelines ? timeline.number : design.number) + (skim ? "-review" : "") + ".png")
              try! rep.representation(using: .png, properties: [:])!.write(to: url)
              print("Rendered", sub, url.lastPathComponent)
              window.close()
            }
          }
        }
      }
    }
  }
#endif
