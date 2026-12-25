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
      guard !Task.isCancelled else { return nil }
      return choice.icon(pixels: 1024, mac: true) {
        Task.isCancelled ? nil : load($0, pixels: JoonMascot.iconSourcePixels)
      }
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

/// The system icon belongs to the app. Multiple Settings sheets must never
/// submit overlapping requests, including while iOS shows its confirmation.
@MainActor final class JoonIconChange: ObservableObject {
  static let shared = JoonIconChange()
  @Published private(set) var pending = false

  func select(
    _ choice: JoonMascot, defaults: UserDefaults = .standard,
    apply: @MainActor () async throws -> Void
  ) async throws {
    guard !pending else { return }
    pending = true
    defer { pending = false }
    try await apply()
    defaults.set(choice.rawValue, forKey: JoonMascot.key)
  }

  // If the app quit during the system prompt, recover the installed choice.
  func reconcile(iconName: String?, defaults: UserDefaults = .standard) {
    guard !pending, let current = JoonMascot.allCases.first(where: { $0.iconName == iconName }),
      defaults.string(forKey: JoonMascot.key) != current.rawValue
    else { return }
    defaults.set(current.rawValue, forKey: JoonMascot.key)
  }
}

struct JoonSettings: View {
  @AppStorage(JoonMascot.key) private var selected = JoonMascot.all
  @ObservedObject private var change = JoonIconChange.shared
  @State private var error: String?
  let d: TimelineDesign

  private var heading: String {
    #if os(macOS)
      "Joon & Dock icon"
    #else
      UIApplication.shared.supportsAlternateIcons ? "Joon & app icon" : "Joon"
    #endif
  }

  var body: some View {
    VStack(alignment: .leading, spacing: 14) {
      HStack {
        Label(heading, systemImage: "person.crop.square").font(.headline).foregroundStyle(d.focus)
        Spacer()
        if change.pending { ProgressView().controlSize(.small) }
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
        .disabled(change.pending)
        .frame(maxWidth: .infinity)
        Text("With All four, Joon picks a portrait at random each time you open EdiJoon.")
          .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        if let error {
          Text(error).font(.callout).foregroundStyle(.orange)
            .fixedSize(horizontal: false, vertical: true)
        }
      }
      .padding(12).background(d.ink.opacity(0.055), in: .rect(cornerRadius: 16))
    }
  }

  private func choose(_ mascot: JoonMascot) {
    guard !change.pending else { return }
    error = nil
    #if os(iOS)
      Task { @MainActor in
        do {
          try await change.select(mascot) {
            let app = UIApplication.shared
            if app.supportsAlternateIcons, app.alternateIconName != mascot.iconName {
              try await app.setAlternateIconName(mascot.iconName)
            }
          }
        } catch {
          self.error = "Couldn’t change the app icon. \(error.localizedDescription)"
        }
      }
    #else
      guard selected != mascot else { return }
      selected = mascot
      JoonDock.apply(mascot)
    #endif
  }
}
