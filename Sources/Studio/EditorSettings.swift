import SwiftUI

enum EdiJoonLinks {
  private static let docs = URL(string: "https://github.com/mim-Armand/EdiJoon/blob/main/Docs/")!
  static let privacyPolicy = docs.appendingPathComponent("Privacy.md")
  static let support = docs.appendingPathComponent("Support.md")
}

struct EditorSettings: View {
  @Environment(\.dismiss) private var dismiss
  @Environment(\.accessibilityReduceMotion) private var reducedMotion
  @AppStorage(ProjectWorkspace.autosaveKey) private var autosave = true
  @AppStorage(LensSettings.enabledKey) private var enabled = true
  @AppStorage(LensSettings.strengthKey) private var strength = 1.0
  private let design = TimelineDesign.tandem

  private var intensity: Double { LensSettings.scale(enabled: true, strength: strength) }

  var body: some View {
    VStack(spacing: 0) {
      HStack {
        Text("Settings").font(.title2.bold())
        Spacer()
        Pill("Done", bg: design.focus, ink: design.surface) { dismiss() }
          .keyboardShortcut(.cancelAction)
      }
      .padding(.horizontal, 22).padding(.top, 22).padding(.bottom, 18)
      ScrollView {
        VStack(alignment: .leading, spacing: 14) {
          JoonSettings(d: design)
          Label("Projects", systemImage: "folder")
            .font(.headline).foregroundStyle(design.focus)
          VStack(alignment: .leading, spacing: 8) {
            Toggle("Autosave", isOn: $autosave)
              .font(.body.weight(.medium)).toggleStyle(.switch)
            Text(
              "Save edits after a short pause. Find untitled projects in Open Recent → Drafts on this device."
            )
            .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
          }.padding(16).background(design.ink.opacity(0.055), in: .rect(cornerRadius: 16))
          Label("Timeline", systemImage: "rectangle.split.3x1")
            .font(.headline).foregroundStyle(design.focus)
          VStack(alignment: .leading, spacing: 16) {
            Toggle("Fish-eye magnification", isOn: $enabled)
              .font(.body.weight(.medium)).toggleStyle(.switch)
              .accessibilityHint("Magnifies nearby frames without changing your timeline zoom.")
            Text(
              "Magnify frames when you hover or press and hold. The hairline and frame preview stay visible even when magnification is off."
            )
            .font(.callout).foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)
            LensPreview(strength: enabled ? intensity : 0)
            VStack(spacing: 6) {
              HStack {
                Text("Strength")
                Spacer()
                Text(intensity, format: .percent.precision(.fractionLength(0)))
                  .monospacedDigit().foregroundStyle(design.focus)
              }
              .font(.body.weight(.medium))
              Slider(
                value: Binding(get: { intensity }, set: { strength = $0 }),
                in: LensSettings.range, step: 0.05
              )
              .accessibilityLabel("Fish-eye strength")
              .accessibilityValue(Text(intensity, format: .percent.precision(.fractionLength(0))))
            }
            .disabled(!enabled).opacity(enabled ? 1 : 0.5)
          }
          .padding(16)
          .background(design.ink.opacity(0.055), in: .rect(cornerRadius: 16))
          Button {
            enabled = true
            strength = 1
          } label: {
            Label("Restore defaults", systemImage: "arrow.counterclockwise")
              .frame(minHeight: 36)
          }
          .buttonStyle(.plain).foregroundStyle(design.focus)
          .disabled(enabled && intensity == 1).opacity(enabled && intensity == 1 ? 0.45 : 1)
          VStack(alignment: .leading, spacing: 0) {
            pageLink("Privacy Policy", destination: EdiJoonLinks.privacyPolicy)
            Divider()
            pageLink("Support", destination: EdiJoonLinks.support)
            Text("These pages open on GitHub in English.")
              .font(.callout).foregroundStyle(.secondary).fixedSize(
                horizontal: false, vertical: true
              )
              .padding(.bottom, 12)
          }
          .padding(.horizontal, 16).padding(.top, 4)
          .background(design.ink.opacity(0.055), in: .rect(cornerRadius: 16))
        }
        .animation(reducedMotion ? nil : .smooth(duration: 0.16), value: enabled)
        .padding(.horizontal, 22).padding(.bottom, 20)
      }
    }
    .tint(design.focus).background(design.surface)
    .environment(\.colorScheme, .dark)
    #if os(macOS)
      .frame(width: 480, height: 700)
    #else
      .presentationDetents([.height(760), .large])
      .presentationDragIndicator(.visible)
    #endif
  }

  private func pageLink(_ title: LocalizedStringKey, destination: URL) -> some View {
    Link(destination: destination) {
      HStack {
        Text(title).fixedSize(horizontal: false, vertical: true)
        Spacer()
        Image(systemName: "arrow.up.forward.square").accessibilityHidden(true)
      }
      .font(.body.weight(.medium)).foregroundStyle(design.focus)
      .frame(minHeight: 44).contentShape(.rect)
    }
    .buttonStyle(.plain)
    .accessibilityHint("Opens in your browser")
  }
}

/// The preview uses the editor's mapping and six cached sample images. It
/// never seeks the active cut or asks a media decoder for additional frames.
private struct LensPreview: View {
  let strength: Double
  @State private var fraction: CGFloat = 0.5
  private let design = TimelineDesign.tandem

  var body: some View {
    VStack(spacing: 6) {
      GeometryReader { geo in
        let width = max(1, geo.size.width)
        let focus = width * fraction
        let lens = TimeLens(
          width: width, focus: focus, strength: strength, profile: design.timeProfile)
        let count = Studio.reel.count
        ZStack(alignment: .topLeading) {
          Canvas { context, _ in
            for i in 1..<48 {
              let x = lens.warp(width * CGFloat(i) / 48)
              let h: CGFloat = i.isMultiple(of: 8) ? 10 : 5
              context.fill(
                Path(CGRect(x: x, y: 14 - h, width: 1, height: h)),
                with: .color(design.ink.opacity(0.5)))
            }
          }
          ForEach(0..<count, id: \.self) { i in
            let left = lens.warp(width * CGFloat(i) / CGFloat(count))
            let right = lens.warp(width * CGFloat(i + 1) / CGFloat(count))
            Miniature(art: i, frame: 75).equatable()
              .frame(width: max(1, right - left - 2), height: 50)
              .clipShape(.rect(cornerRadius: 4)).offset(x: left + 1, y: 18)
          }
          Rectangle().fill(design.focus).frame(width: 1.5).offset(x: focus - 0.75)
          Circle().fill(design.focus).frame(width: 7, height: 7).offset(x: focus - 3.5)
        }
        .frame(width: width, height: geo.size.height)
        .contentShape(.rect)
        .onContinuousHover { phase in
          if case .active(let point) = phase { fraction = min(1, max(0, point.x / width)) }
        }
        .gesture(
          DragGesture(minimumDistance: 0).onChanged {
            fraction = min(1, max(0, $0.location.x / width))
          })
      }
      .frame(height: 72)
      Text("Hover or drag to preview").font(.caption).foregroundStyle(.secondary)
    }
    .accessibilityHidden(true)
  }
}
