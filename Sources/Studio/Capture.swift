#if os(macOS)
  import SwiftUI

  enum Capture {
    @MainActor static func run(folder: String) {
      _ = NSApplication.shared
      NSApp.setActivationPolicy(.prohibited)
      let directory = URL(fileURLWithPath: folder)
      do {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        for (name, w, h) in [("mac", 1280, 800), ("ipad", 1194, 834), ("iphone", 402, 874)] {
          for skim in [false, true] {
            try autoreleasepool {
              let size = NSSize(width: w, height: h)
              let window = NSWindow(
                contentRect: .init(origin: .zero, size: size), styleMask: .borderless,
                backing: .buffered, defer: false)
              window.isReleasedWhenClosed = false
              defer { window.close() }
              window.appearance = NSAppearance(named: .darkAqua)
              let content = TimelineRoom(desktop: name == "mac", capture: true, reviewing: skim)
                .padding(.vertical, name == "iphone" ? 24 : 0)
                .frame(width: size.width, height: size.height)
                .background(TimelineDesign.tandem.surface)
              let host = NSHostingView(rootView: content)
              window.contentView = host
              host.frame = .init(origin: .zero, size: size)
              window.makeFirstResponder(nil)
              RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.18))
              host.layoutSubtreeIfNeeded()
              window.display()
              guard
                let rep = NSBitmapImageRep(
                  bitmapDataPlanes: nil, pixelsWide: w * 2, pixelsHigh: h * 2,
                  bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                  colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)
              else { throw CocoaError(.fileWriteUnknown) }
              rep.size = size
              host.cacheDisplay(in: host.bounds, to: rep)
              let url = directory.appendingPathComponent(name + (skim ? "-review" : "") + ".png")
              guard let data = rep.representation(using: .png, properties: [:]) else {
                throw CocoaError(.fileWriteUnknown)
              }
              try data.write(to: url, options: .atomic)
              print("Rendered", url.lastPathComponent)
            }
          }
        }
      } catch {
        fputs("Could not render Tandem. \(error.localizedDescription)\n", stderr)
        exit(EXIT_FAILURE)
      }
    }
  }
#endif
