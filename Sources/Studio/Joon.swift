import SwiftUI

/// Decode the transparent originals off the UI thread. Keep at most four
/// small portraits and five matching icon previews, shared by all windows.
actor JoonImages {
  static let shared = JoonImages()
  private var portraits: [JoonMascot: CGImage] = [:]
  private var icons: [JoonMascot: CGImage] = [:]

  private func load(_ mascot: JoonMascot, pixels: Int) -> CGImage? {
    #if SWIFT_PACKAGE
      let bundle = Bundle.module
    #else
      let bundle = Bundle.main
    #endif
    guard let url = bundle.url(forResource: mascot.file, withExtension: "png") else { return nil }
    return mascot.image(at: url, pixels: pixels)
  }

  func portrait(_ choice: JoonMascot) -> CGImage? {
    let mascot = choice.portrait
    if let image = portraits[mascot] { return image }
    let image = load(mascot, pixels: 256)
    portraits[mascot] = image
    return image
  }

  func icon(_ choice: JoonMascot) -> CGImage? {
    if let image = icons[choice] { return image }
    let image = choice.icon(pixels: 192, mac: false) { portrait($0) }
    icons[choice] = image
    return image
  }

  #if os(macOS)
    func dock(_ choice: JoonMascot) -> CGImage? {
      choice.icon(pixels: 1024, mac: true) { load($0, pixels: 1254) }
    }
  #endif
}

#if os(macOS)
  @MainActor enum JoonDock {
    private static var pending: Task<Void, Never>?

    static func apply(_ choice: JoonMascot) {
      pending?.cancel()
      #if !SWIFT_PACKAGE
        if choice == .all {
          NSApplication.shared.applicationIconImage = nil
          return
        }
      #endif
      pending = Task {
        let icon = await JoonImages.shared.dock(choice)
        guard !Task.isCancelled, let icon else { return }
        NSApplication.shared.applicationIconImage = NSImage(
          cgImage: icon, size: CGSize(width: 512, height: 512))
      }
    }
  }
#endif

struct JoonImage: View {
  @AppStorage(JoonMascot.key) private var selected = JoonMascot.all
  @Environment(\.accessibilityReduceMotion) private var reduced
  @State private var artwork: CGImage?
  @State private var unavailable = false
  var choice: JoonMascot?
  var icon = false

  var body: some View {
    let mascot = choice ?? selected
    Color.clear.aspectRatio(1, contentMode: .fit)
      .overlay {
        if let artwork {
          Image(decorative: artwork, scale: 1).renderingMode(.original)
            .resizable().interpolation(.high).scaledToFit()
        } else if unavailable {
          Image(systemName: "sparkles")
        }
      }
      .accessibilityHidden(true)
      .task(id: mascot) {
        let image =
          icon
          ? await JoonImages.shared.icon(mascot)
          : await JoonImages.shared.portrait(mascot)
        guard !Task.isCancelled else { return }
        withAnimation(reduced || artwork == nil ? nil : .easeOut(duration: 0.16)) {
          artwork = image
          unavailable = image == nil
        }
      }
  }
}

struct JoonButton: View {
  let compact: Bool
  let color: Color
  let action: () -> Void

  var body: some View {
    Button(action: action) {
      HStack(spacing: 5) {
        JoonImage().frame(width: 32, height: 32)
        if !compact {
          Text("Joon").font(.system(size: 13, weight: .semibold)).foregroundStyle(color)
        }
      }
      .padding(.leading, compact ? 1.5 : 4).padding(.trailing, compact ? 1.5 : 12)
      .frame(height: 36)
      .background(color.opacity(0.13), in: .capsule)
      .contentShape(.rect)
    }
    .buttonStyle(.plain).fixedSize()
    .accessibilityLabel("Review with Joon").help("Review with Joon")
    .keyboardShortcut("j")
  }
}

struct JoonSettings: View {
  @AppStorage(JoonMascot.key) private var selected = JoonMascot.all
  @State private var switching = false
  @State private var error: String?
  private let d = TimelineDesign.tandem

  private var heading: String {
    #if os(macOS)
      "Joon & Dock icon"
    #else
      UIApplication.shared.supportsAlternateIcons ? "Joon & app icon" : "Joon"
    #endif
  }

  var body: some View {
    HStack {
      Label(heading, systemImage: "person.crop.square").font(.headline).foregroundStyle(d.focus)
      Spacer()
      if switching { ProgressView().controlSize(.small) }
      Text(selected.title).font(.callout.weight(.medium)).foregroundStyle(.secondary)
    }
    VStack(alignment: .leading, spacing: 10) {
      HStack(spacing: 6) {
        ForEach(JoonMascot.allCases, id: \.self) { mascot in
          let active = mascot == selected
          Button {
            choose(mascot)
          } label: {
            JoonImage(choice: mascot, icon: true)
              .clipShape(.rect(cornerRadius: 12, style: .continuous))
              .padding(4)
              .overlay {
                RoundedRectangle(cornerRadius: 16, style: .continuous)
                  .strokeBorder(active ? d.focus : .clear, lineWidth: 2)
              }
              .overlay(alignment: .bottomTrailing) {
                if active {
                  Image(systemName: "checkmark.circle.fill")
                    .font(.system(size: 17, weight: .bold))
                    .symbolRenderingMode(.palette).foregroundStyle(d.surface, d.focus)
                    .background(d.focus, in: .circle)
                }
              }
              .frame(maxWidth: 76, minHeight: 44)
              .contentShape(.rect)
          }
          .buttonStyle(.plain)
          .accessibilityLabel(mascot.title)
          .accessibilityAddTraits(active ? .isSelected : [])
          .help(mascot.title)
        }
      }
      .disabled(switching)
      .frame(maxWidth: .infinity)
      Text("Choose All four to give Joon a random portrait at each launch.")
        .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
      if let error {
        Text(error).font(.callout).foregroundStyle(.orange)
          .fixedSize(horizontal: false, vertical: true)
      }
    }
    .padding(12).background(d.ink.opacity(0.055), in: .rect(cornerRadius: 16))
  }

  private func choose(_ mascot: JoonMascot) {
    guard !switching else { return }
    error = nil
    #if os(iOS)
      let app = UIApplication.shared
      if app.supportsAlternateIcons, app.alternateIconName != mascot.iconName {
        switching = true
        Task { @MainActor in
          defer { switching = false }
          do {
            try await app.setAlternateIconName(mascot.iconName)
            selected = mascot
          } catch {
            self.error = "Couldn’t change the app icon. \(error.localizedDescription)"
          }
        }
        return
      }
    #else
      JoonDock.apply(mascot)
    #endif
    selected = mascot
  }
}
