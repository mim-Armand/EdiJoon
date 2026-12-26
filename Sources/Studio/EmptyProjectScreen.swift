import SwiftUI

struct EmptyProjectScreen: View {
  let action: (ProjectAction) -> Void
  @ObservedObject var studio: Studio
  let tools: () -> Void
  let importFiles: () -> Void
  #if os(iOS)
    let importPhotos: () -> Void
  #endif
  private let d = TimelineDesign.tandem

  var body: some View {
    GeometryReader { geo in
      let compact = geo.size.width < 660
      VStack(spacing: 0) {
        HStack(spacing: 8) {
          #if os(macOS)
            Color.clear.frame(width: 56, height: 1)
          #endif
          Button {
            action(.welcome)
          } label: {
            if compact {
              Label("Welcome", systemImage: "chevron.left").labelStyle(.iconOnly)
                .frame(width: 44, height: 44).contentShape(.rect)
            } else {
              Label("Welcome", systemImage: "chevron.left").frame(minHeight: 44)
            }
          }.buttonStyle(.plain).foregroundStyle(d.focus)
          Spacer()
          if studio.canUndo {
            IconKey("arrow.uturn.backward", "Undo", hit: 44) { studio.undo() }.keyboardShortcut("z")
          }
          if studio.canRedo {
            IconKey("arrow.uturn.forward", "Redo", hit: 44) { studio.redo() }.keyboardShortcut(
              "z", modifiers: [.command, .shift])
          }
          IconKey("gearshape", "Settings", size: 17, hit: 44) { action(.settings) }
        }
        .overlay {
          Text(studio.editing.keepsProject ? "Empty timeline" : "Untitled").font(.headline)
            .lineLimit(1).minimumScaleFactor(0.6)
            .frame(maxWidth: max(0, geo.size.width - (compact ? 144 : 490))).allowsHitTesting(false)
        }
        .padding(.horizontal, compact ? 16 : 28).padding(.vertical, 8)
        GeometryReader { viewer in
          ScrollView {
            VStack(spacing: 14) {
              Image(systemName: "rectangle.stack.badge.plus")
                .font(.system(size: 44, weight: .light)).foregroundStyle(d.focus)
                .padding(.bottom, 6).accessibilityHidden(true)
              Text("Add media").font(.title2.bold())
              #if os(macOS)
                Text("Drop files here or choose them from your Mac.").foregroundStyle(.secondary)
                WelcomeButton(
                  "Import Media", icon: "plus", key: "I", primary: true, compact: compact,
                  action: importFiles
                ).keyboardShortcut("i")
                  .frame(maxWidth: compact ? 184 : nil).padding(.top, 10)
              #else
                HStack(spacing: 12) {
                  WelcomeButton(
                    "Photos", icon: "photo.on.rectangle", key: "I", primary: true,
                    compact: true, action: importPhotos
                  ).keyboardShortcut("i", modifiers: [.command, .shift])
                    .accessibilityHint("Choose images or videos from your Photos library")
                  WelcomeButton(
                    "Files", icon: "folder", key: "I", compact: true, action: importFiles
                  ).keyboardShortcut("i")
                    .accessibilityHint("Choose images, video or audio files")
                }.frame(maxWidth: 330).padding(.top, 10)
              #endif
              if let fragment = studio.clipboard {
                Button("Paste \(fragment.frames) frames", systemImage: "doc.on.clipboard") {
                  if !studio.pasteSelection(mode: .append, layer: fragment.layer) {
                    studio.announce("Unlock the destination track before pasting.")
                  }
                }.keyboardShortcut("v")
              }
              if let scene = studio.sceneClipboard {
                Button("Paste scene", systemImage: "rectangle.stack.badge.plus") {
                  if !studio.placeParts(scene, mode: .append, layer: nil, at: 0) {
                    studio.announce("Check the track locks and content types before pasting.")
                  }
                }
              }
              Button("Editing tools", systemImage: "square.grid.2x2", action: tools)
                .keyboardShortcut("t", modifiers: [.command, .shift]).frame(minHeight: 40)
              if studio.editing.hasChanges || studio.imported {
                Button("Save Project") { action(.save) }.keyboardShortcut("s")
                Button("Save Project As…") { action(.saveAs) }.keyboardShortcut(
                  "s", modifiers: [.command, .shift])
                if studio.imported { Button("Save a Copy with Media…") { action(.portable) } }
              }
            }
            .multilineTextAlignment(.center).frame(maxWidth: .infinity)
            .padding(16).frame(minHeight: viewer.size.height)
          }
          .scrollBounceBehavior(.basedOnSize)
        }
        .background(.black.opacity(0.32), in: .rect(cornerRadius: 16))
        .padding(.horizontal, compact ? 12 : 26)
        if geo.size.height > 510 { tracks }
      }
    }
    .background(d.surface.ignoresSafeArea()).foregroundStyle(d.ink).preferredColorScheme(.dark)
  }

  private var tracks: some View {
    VStack(spacing: 6) {
      HStack {
        Text("00:00").font(.caption.monospacedDigit())
        Canvas { context, size in
          var ticks = Path()
          for i in 0...Int(size.width / 12) {
            let x = CGFloat(i * 12)
            ticks.move(to: .init(x: x, y: size.height))
            ticks.addLine(to: .init(x: x, y: size.height - (i % 5 == 0 ? 9 : 4)))
          }
          context.stroke(ticks, with: .color(.white.opacity(0.22)))
        }.frame(height: 14)
      }
      ForEach(["video", "waveform"], id: \.self) { symbol in
        HStack {
          Image(systemName: symbol).frame(width: 38).foregroundStyle(.secondary)
          RoundedRectangle(cornerRadius: 8).fill(.white.opacity(0.045))
            .frame(height: symbol == "video" ? 58 : 38)
        }
      }
    }
    .overlay(alignment: .leading) {
      Rectangle().fill(d.head).frame(width: 1.5).padding(.leading, 54)
    }
    .padding(.horizontal, 16).padding(.vertical, 26)
    .accessibilityElement(children: .ignore).accessibilityLabel("Empty timeline")
  }
}
