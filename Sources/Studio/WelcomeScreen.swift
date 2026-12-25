import SwiftUI

struct WelcomeScreen: View {
  @ObservedObject var recents: RecentProjects
  let draftFolder: URL
  let action: (ProjectAction) -> Void
  let openDraft: (URL) -> Void
  @Binding var operation: ProjectOperation?

  private let d = TimelineDesign.tandem
  @State private var showDrafts = false
  @State private var drafts: [LocalDraft]?
  @State private var draftError: String?
  @Environment(\.dynamicTypeSize) private var textSize

  var body: some View {
    GeometryReader { geo in
      let width = geo.size.width
      let compact = width < 660
      let inset = compact ? CGFloat(20) : max(width * 0.07, (width - 1180) / 2)
      let height = compact ? 258 : min(372, max(270, geo.size.height * 0.37))
      let columns =
        textSize.isAccessibilitySize
        ? 1 : min(4, max(1, Int((width - 2 * inset + 16) / (compact ? 156 : 204))))
      let grid = Array(repeating: GridItem(.flexible(), spacing: compact ? 14 : 22), count: columns)

      ScrollView {
        VStack(alignment: .leading, spacing: 0) {
          hero(compact: compact, inset: inset, height: height)
            .padding(.top, geo.safeAreaInsets.top)
            .background { WelcomeArt(compact: compact) }
          HStack(spacing: compact ? 20 : 28) {
            tab("Recent projects", drafts: false, compact: compact)
            tab("Drafts", drafts: true, compact: compact)
            Spacer(minLength: 0)
            Menu {
              Button("Open Sample Project", systemImage: "play.rectangle") { action(.sample) }
              Button("Manage Recent Projects…", systemImage: "list.bullet") { action(.recents) }
            } label: {
              Image(systemName: "ellipsis").font(.system(size: 17, weight: .bold))
                .frame(width: 44, height: 44).contentShape(.circle)
            }
            .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
            .foregroundStyle(.secondary).accessibilityLabel("Project options")
          }
          .overlay(alignment: .bottom) { Rectangle().fill(.white.opacity(0.08)).frame(height: 1) }
          .padding(.horizontal, inset)
          Group {
            if showDrafts {
              if let draftError {
                placeholder("Couldn’t load drafts", detail: draftError)
              } else if let drafts {
                if drafts.isEmpty {
                  placeholder(
                    "No drafts yet", detail: "Autosaved projects on this device will appear here.")
                } else {
                  LazyVGrid(columns: grid, spacing: 24) {
                    ForEach(drafts) { draft in
                      tile(
                        .draft(draft), title: draft.url.deletingPathExtension().lastPathComponent,
                        detail: draft.modified.formatted(date: .abbreviated, time: .shortened)
                      ) {
                        openDraft(draft.url)
                      }
                    }
                  }
                }
              } else {
                ProgressView().padding(48).frame(maxWidth: .infinity)
              }
            } else if recents.entries.isEmpty {
              placeholder(
                "No recent projects", detail: "Projects you create or open will appear here.")
            } else {
              LazyVGrid(columns: grid, spacing: 24) {
                ForEach(recents.entries) { entry in
                  let prefix = entry.isDraft ? "Draft · " : entry.isPortable ? "With media · " : ""
                  tile(.recent(entry), title: entry.title, detail: prefix + entry.detail) {
                    action(.recent(entry))
                  }
                }
              }
            }
          }
          .padding(.top, compact ? 18 : 24).padding(.horizontal, inset).padding(.bottom, 36)
        }
        .frame(maxWidth: .infinity)
      }
      .ignoresSafeArea(edges: .top)
      .scrollBounceBehavior(.basedOnSize)
      .task(id: showDrafts ? recents.draftRevision : nil) {
        guard showDrafts else { return }
        draftError = nil
        do {
          let items = try await LocalDraft.list(in: draftFolder)
          try Task.checkCancellation()
          drafts = items
        } catch {
          if !Task.isCancelled { draftError = error.localizedDescription }
        }
      }
    }
    .background(d.surface.ignoresSafeArea()).foregroundStyle(d.ink)
    .tint(d.focus).preferredColorScheme(.dark)
  }

  private func hero(compact: Bool, inset: CGFloat, height: CGFloat) -> some View {
    VStack(alignment: .leading, spacing: compact ? 16 : 30) {
      if !compact { Spacer(minLength: 0) }
      HStack(spacing: compact ? 10 : 15) {
        EdiJoonMark().frame(width: compact ? 36 : 50, height: compact ? 40 : 55)
          .accessibilityHidden(true)
        Text("EdiJoon").font(.system(size: compact ? 36 : 54, weight: .bold))
          .tracking(compact ? -1.5 : -2.2)
      }.accessibilityAddTraits(.isHeader)
      if compact { Spacer(minLength: 20) }
      ViewThatFits(in: .horizontal) {
        HStack(spacing: compact ? 10 : 14) { actions(compact: compact) }
        VStack(spacing: 10) { actions(compact: true) }
      }
      if !compact { Spacer(minLength: 0) }
    }
    .padding(.horizontal, inset)
    .padding(.top, compact ? 24 : 40)
    .padding(.bottom, compact ? 24 : 34)
    .frame(maxWidth: .infinity, minHeight: height, alignment: .leading)
    .overlay(alignment: .topTrailing) {
      IconKey("gearshape", "Settings", size: 18, hit: 44) { action(.settings) }
        .background(.black.opacity(0.3), in: .circle)
        .padding(.top, compact ? 18 : 30).padding(.trailing, compact ? inset : 34)
    }
  }

  @ViewBuilder private func actions(compact: Bool) -> some View {
    WelcomeButton("New Project", icon: "plus", key: "N", primary: true, compact: compact) {
      action(.new)
    }
    WelcomeButton("Open Project", icon: "folder", key: "O", compact: compact) {
      action(.open)
    }
  }

  private func tab(_ title: String, drafts: Bool, compact: Bool) -> some View {
    let selected = drafts == showDrafts
    return Button {
      showDrafts = drafts
    } label: {
      Text(title).font(.system(size: compact ? 17 : 20, weight: .semibold))
        .foregroundStyle(selected ? d.ink : d.ink.opacity(0.53))
        .frame(height: 54)
        .overlay(alignment: .bottom) {
          if selected { Capsule().fill(d.focus).frame(height: 3) }
        }
    }.buttonStyle(.plain).accessibilityAddTraits(selected ? .isSelected : [])
  }

  private func tile(
    _ item: ProjectItem, title: String, detail: String,
    open: @escaping () -> Void
  ) -> some View {
    ZStack(alignment: .bottomTrailing) {
      Button(action: open) {
        VStack(alignment: .leading, spacing: 0) {
          ProjectCover(item: item, recents: recents)
          VStack(alignment: .leading, spacing: 3) {
            Text(title).font(.body.weight(.semibold))
            Text(detail).font(.callout).foregroundStyle(.secondary)
          }
          .lineLimit(1).truncationMode(.middle)
          .padding(.trailing, 40).padding(.top, 8).frame(minHeight: 44, alignment: .leading)
        }
        .contentShape(.rect)
      }
      .buttonStyle(WelcomePress()).help("Open \(title)")
      .contextMenu {
        Button("Open Project", systemImage: "folder", action: open)
        commands(for: item)
      }
      Menu {
        commands(for: item)
      } label: {
        Image(systemName: "ellipsis").font(.system(size: 15, weight: .bold))
          .foregroundStyle(d.ink.opacity(0.78)).frame(width: 34, height: 30)
          .background(.white.opacity(0.055), in: .rect(cornerRadius: 9))
          .frame(width: 44, height: 44, alignment: .trailing).contentShape(.rect)
      }
      .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden).fixedSize()
      .accessibilityLabel("Project options for \(title)").help("Project options for \(title)")
    }
  }

  @ViewBuilder private func commands(for item: ProjectItem) -> some View {
    Button("Rename…", systemImage: "pencil") { operation = ProjectOperation(item, .rename) }
    Button("Duplicate…", systemImage: "plus.square.on.square") {
      operation = ProjectOperation(item, .duplicate)
    }
    Button("Choose Thumbnail…", systemImage: "photo") {
      operation = ProjectOperation(item, .thumbnail)
    }
    Divider()
    if case .recent(let entry) = item {
      Button("Remove from Recent", systemImage: "xmark") { recents.forget(entry) }
    }
    Button("Delete Project…", systemImage: "trash", role: .destructive) {
      operation = ProjectOperation(item, .delete)
    }
  }

  private func placeholder(_ title: String, detail: String) -> some View {
    VStack(spacing: 8) {
      if !showDrafts {
        ZStack {
          ForEach([5, 3, 0], id: \.self) { art in
            let side: CGFloat = art == 0 ? 0 : (art == 5 ? -1 : 1)
            MotionFrame(art: art, frame: 66)
              .frame(width: 106, height: 63)
              .clipShape(.rect(cornerRadius: 8))
              .overlay { RoundedRectangle(cornerRadius: 8).strokeBorder(.white.opacity(0.22)) }
              .shadow(color: .black.opacity(0.35), radius: 8, y: 4)
              .rotationEffect(.degrees(12 * side)).offset(x: 52 * side, y: abs(side) * 9)
          }
        }.padding(.bottom, 25).accessibilityHidden(true)
      } else {
        Image(systemName: "clock.arrow.circlepath").font(.largeTitle)
          .foregroundStyle(d.focus).padding(.bottom, 6)
      }
      Text(title).font(.title3.bold())
      Text(detail).foregroundStyle(.secondary).multilineTextAlignment(.center)
      if !showDrafts {
        Button {
          action(.sample)
        } label: {
          Label("Open Sample Project", systemImage: "play.circle")
            .font(.body.weight(.semibold)).foregroundStyle(d.focus).frame(minHeight: 44)
        }.buttonStyle(WelcomePress())
      }
    }
    .frame(maxWidth: .infinity).padding(.top, 40)
  }
}

private struct EdiJoonMark: View {
  var body: some View {
    Canvas { context, size in
      context.scaleBy(x: size.width / 50, y: size.height / 55)
      for (index, width) in [34, 49, 34].enumerated() {
        let y = CGFloat(index * 17 + 3)
        let x = CGFloat(width)
        var slice = Path()
        slice.move(to: .init(x: 4, y: y))
        slice.addLine(to: .init(x: x - 12, y: y))
        slice.addLine(to: .init(x: x, y: y + 6))
        slice.addLine(to: .init(x: x - 12, y: y + 12))
        slice.addLine(to: .init(x: 4, y: y + 12))
        slice.addQuadCurve(to: .init(x: 1, y: y + 9), control: .init(x: 1, y: y + 12))
        slice.addLine(to: .init(x: 1, y: y + 3))
        slice.addQuadCurve(to: .init(x: 4, y: y), control: .init(x: 1, y: y))
        context.fill(slice, with: .color(Color(hex: [0x94f8dc, 0x60e5cd, 0x2cb8b9][index])))
      }
    }
  }
}

private struct WelcomePress: ButtonStyle {
  @Environment(\.accessibilityReduceMotion) private var reduced
  @State private var hovered = false
  func makeBody(configuration: Configuration) -> some View {
    configuration.label
      .scaleEffect(configuration.isPressed && !reduced ? 0.975 : 1)
      .opacity(configuration.isPressed ? 0.78 : 1)
      .animation(reduced ? nil : .easeOut(duration: 0.13), value: configuration.isPressed)
      .brightness(hovered ? 0.06 : 0)
      .onHover { hovered = $0 }
      #if os(iOS)
        .hoverEffect(.highlight)
      #endif
  }
}

struct WelcomeButton: View {
  let title: String
  let icon: String
  let key: String
  let primary: Bool
  let compact: Bool
  let action: () -> Void

  init(
    _ title: String, icon: String, key: String, primary: Bool = false, compact: Bool,
    action: @escaping () -> Void
  ) {
    self.title = title
    self.icon = icon
    self.key = key
    self.primary = primary
    self.compact = compact
    self.action = action
  }

  var body: some View {
    let d = TimelineDesign.tandem
    let shape = RoundedRectangle(cornerRadius: 13, style: .continuous)
    Button(action: action) {
      HStack(spacing: 9) {
        Image(systemName: icon)
        Text(title).fixedSize(horizontal: true, vertical: false)
        #if os(macOS)
          if !compact {
            Text("⌘" + key).font(.system(size: 13, weight: .medium))
              .opacity(0.62).padding(.leading, 12).accessibilityHidden(true)
          }
        #endif
      }
      .font(.system(size: compact ? 15 : 16, weight: .semibold))
      .padding(.horizontal, compact ? 10 : 20)
      .frame(maxWidth: compact ? .infinity : nil, minHeight: 50)
      .foregroundStyle(primary ? Color(hex: 0x092928) : d.ink)
      .background(primary ? d.focus : Color(hex: 0x273139).opacity(0.94), in: shape)
      .overlay { shape.strokeBorder(.white.opacity(primary ? 0.1 : 0.16)) }
      .contentShape(shape)
    }.buttonStyle(WelcomePress())
  }
}
