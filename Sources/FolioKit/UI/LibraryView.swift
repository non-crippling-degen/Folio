// SPDX-License-Identifier: GPL-3.0-or-later
import SwiftUI

struct Cover: View {
  @ObservedObject var m: Library
  let g: Game
  @ViewState private var image: NSImage?
  @ViewState private var hover = false
  @ViewState private var drop = false
  @Environment(\.accessibilityReduceMotion) private var reduceMotion

  var body: some View {
    ZStack {
      if let image {
        Image(nsImage: image).resizable().scaledToFit()
      } else {
        Placeholder(g: g)
      }
    }.aspectRatio(1, contentMode: .fit).background(.black.opacity(0.2)).clipShape(
      RoundedRectangle(cornerRadius: 5)
    )
    .overlay(
      RoundedRectangle(cornerRadius: 7).inset(by: -3).stroke(
        drop || (m.selected == g && m.detail == nil) ? lime : hover ? .white.opacity(0.5) : .clear,
        lineWidth: 2)
    )
    .scaleEffect(hover && !reduceMotion ? 1.016 : 1).animation(
      .easeOut(duration: 0.15), value: hover
    ).onHover { hover = $0 }
    .dropDestination(for: URL.self) { urls, _ in
      guard let url = urls.first else { return false }
      m.setCover(url, for: g)
      return true
    } isTargeted: {
      drop = $0
    }
    .task(id: "\(g.id) \(m.revision)") {
      image = await Covers.image(for: g)
      if image == nil, m.shouldFetchArt(for: g) {
        if await Covers.fetchBoxArt(for: g) {
          image = await Covers.image(for: g)
        } else if !Task.isCancelled {
          m.artNotFound(for: g)
        }
      }
    }
    .contextMenu {
      Button("Play") { app.play(g) }
      Button("Game Details") { m.detail = g }
      Divider()
      Button("Rename…") { m.rename(g) }
      Button("Choose Cover…") { m.chooseCover(for: g) }
      Button("Remove Custom Cover") { m.removeCover(for: g) }
      Divider()
      Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([g.url]) }
    }
  }

  /// Drawn when a game has no cover: a tinted card with its title.
  struct Placeholder: View {
    let g: Game
    var body: some View {
      // A stable hue per game.
      let hue = Double(g.id.utf8.reduce(0) { ($0 &* 31 &+ Int($1)) & 0xffff } % 256) / 255
      GeometryReader { geo in
        let w = geo.size.width
        ZStack(alignment: .bottomLeading) {
          LinearGradient(
            colors: [
              Color(hue: hue, saturation: 0.54, brightness: 0.72),
              Color(hue: hue, saturation: 0.7, brightness: 0.18),
            ], startPoint: .topLeading, endPoint: .bottomTrailing)
          ForEach(0..<13) { i in
            Circle().stroke(.white.opacity(0.22), lineWidth: 1).frame(
              width: w * (0.5 + Double(i) * 0.06)
            ).offset(x: w * 0.3, y: w * 0.2)
          }
          VStack(alignment: .leading) {
            Text(g.system.name.uppercased()).font(
              .system(size: w * 0.052, weight: .medium, design: .monospaced)
            ).tracking(1)
            Spacer()
            Text(g.title.components(separatedBy: " (").first ?? g.title).font(
              .system(size: w * 0.132, weight: .black)
            ).tracking(-0.7).lineLimit(5).minimumScaleFactor(0.52).multilineTextAlignment(.leading)
          }.padding(w * 0.085).frame(width: w, height: w, alignment: .leading)
        }.frame(width: w, height: w, alignment: .bottomLeading).clipped()
      }
    }
  }
}

struct LayoutPicker: View {
  @ObservedObject var m: Library
  var body: some View {
    Picker("Screen layout", selection: $m.layout) {
      ForEach(Layout.allCases, id: \.self) { Text($0.rawValue) }
    }.labelsHidden().fixedSize()
  }
}

struct LibraryView: View {
  @ObservedObject var m: Library
  @ObservedObject var input: Input
  @AppStorage("list") var list = false
  @AppStorage("tile") var tile = 158.0
  @FocusState var searching: Bool

  var body: some View {
    VStack(spacing: 0) {
      header
      if !m.onboarded {
        Onboarding(m: m, input: input)
      } else if let g = m.detail {
        detail(g)
      } else {
        browser
      }
    }.foregroundStyle(.white).background(ink).preferredColorScheme(.dark).tint(lime)
      .alert(
        "Folio",
        isPresented: Binding(get: { m.failure != nil }, set: { if !$0 { m.failure = nil } })
      ) {
        Button("OK") { m.failure = nil }
      } message: {
        Text(m.failure ?? "")
      }
  }

  private var header: some View {
    HStack(spacing: 12) {
      if m.detail != nil && m.onboarded {
        Button {
          m.detail = nil
        } label: {
          Label("Library", systemImage: "chevron.left")
        }
      } else {
        Mark()
        Text("Folio").font(.system(size: 20, weight: .bold))
      }
      Spacer()
      if m.onboarded {
        if m.detail == nil {
          HStack {
            Image(systemName: "magnifyingglass").accessibilityHidden(true)
            TextField("Search Games", text: $m.query).textFieldStyle(.plain).focused($searching)
          }.padding(8).frame(width: 220).overlay(
            RoundedRectangle(cornerRadius: 8).stroke(.white.opacity(0.2)))
          Button {
            m.add()
          } label: {
            Image(systemName: "folder.badge.plus")
          }.help("Add a game folder").accessibilityLabel("Add game folder")
        }
        Button {
          app.settings()
        } label: {
          Image(systemName: "gearshape").font(.title3)
        }.help("Settings").accessibilityLabel("Settings")
      }
    }.buttonStyle(.plain).padding(.horizontal, 24).padding(.leading, 66).frame(height: 52)
      .background(WindowDrag()).overlay(alignment: .bottom) { Divider() }
  }

  private func detail(_ g: Game) -> some View {
    HStack(spacing: 36) {
      VStack(alignment: .leading, spacing: 16) {
        Cover(m: m, g: g).accessibilityLabel("Cover of \(g.title)")
        Label("Drop an image to replace the cover", systemImage: "photo").font(
          .system(size: 12, design: .monospaced)
        ).foregroundStyle(.secondary)
      }.frame(maxWidth: 470)
      VStack(alignment: .leading, spacing: 22) {
        Text(g.system.name.uppercased()).tracking(3).font(.system(size: 13, design: .monospaced))
        HStack {
          Text(g.title).font(.system(size: 38, weight: .bold)).lineLimit(4).minimumScaleFactor(0.55)
          Button {
            m.rename(g)
          } label: {
            Image(systemName: "pencil").font(.title2)
          }.buttonStyle(.plain).help("Rename").accessibilityLabel("Rename game")
        }
        Prominent(title: "Play", symbol: "play.fill") { app.play(g) }
        Divider()
        Grid(alignment: .leading, horizontalSpacing: 16, verticalSpacing: 16) {
          GridRow {
            Text("FILE")
            Text(g.url.lastPathComponent).textSelection(.enabled)
          }
          GridRow {
            Text("FOLDER")
            Button(g.url.deletingLastPathComponent().path) {
              NSWorkspace.shared.activateFileViewerSelecting([g.url])
            }.buttonStyle(.link).lineLimit(1).truncationMode(.middle).help("Show in Finder")
          }
          GridRow {
            Text("SAVE")
            if g.system.core.hostManagedSave {
              let save = Session.saveLocation(for: g)
              Text(
                save.deletingLastPathComponent() == g.url.deletingLastPathComponent()
                  ? "\(save.lastPathComponent), next to the game" : save.path
              ).textSelection(.enabled).lineLimit(2)
            } else {
              Text("Inside \(g.system.core.name)'s storage in Application Support")
            }
          }
          GridRow {
            Text("CORE")
            Text(
              g.system.core.name + (g.system.core.isInstalled ? "" : " · not installed yet"))
          }
          GridRow {
            Text("LAYOUT")
            LayoutPicker(m: m)
          }
        }.font(.system(size: 12, design: .monospaced))
      }.frame(maxWidth: .infinity, alignment: .leading)
    }.padding(38).frame(maxWidth: .infinity, maxHeight: .infinity)
  }

  @ViewBuilder private var browser: some View {
    HStack {
      VStack(alignment: .leading, spacing: 3) {
        Text("Library").font(.system(size: 32, weight: .bold))
        Text(m.results.count == 1 ? "1 game" : "\(m.results.count) games").font(
          .system(size: 13, design: .monospaced)
        ).foregroundStyle(.secondary)
      }
      Spacer()
      if m.scanning { ProgressView().controlSize(.small).accessibilityLabel("Scanning folders") }
      Picker("Sort by", selection: $m.reverse) {
        Text("Name").tag(false)
        Text("Name Z–A").tag(true)
      }.fixedSize()
      Picker("View", selection: $list) {
        Image(systemName: "square.grid.2x2.fill").accessibilityLabel("Grid").tag(false)
        Image(systemName: "list.bullet").accessibilityLabel("List").tag(true)
      }.pickerStyle(.segmented).labelsHidden().frame(width: 86)
    }.padding(.horizontal, 26).padding(.vertical, 18)
    ForEach(m.unavailableFolders) { folder in
      HStack(spacing: 10) {
        Image(systemName: "externaldrive.badge.exclamationmark").foregroundStyle(.orange)
          .accessibilityHidden(true)
        Text(
          "“\(URL(fileURLWithPath: folder.record.path).lastPathComponent)” is not available. Its games are hidden until it is back."
        ).font(.system(size: 12))
        Spacer()
        Button("Folders…") { app.settings() }.buttonStyle(.link)
      }.padding(.horizontal, 26).padding(.vertical, 6).background(.orange.opacity(0.12))
    }
    if m.results.isEmpty {
      VStack(spacing: 18) {
        Image(systemName: "rectangle.stack").font(.system(size: 42)).foregroundStyle(lime)
          .accessibilityHidden(true)
        if !m.query.isEmpty {
          Text("No matches").font(.title2.bold())
        } else if m.folders.isEmpty {
          Text("Your collection starts here").font(.title2.bold())
          Text("Add a folder that holds your Nintendo DS or 3DS games.").foregroundStyle(
            .secondary)
          Button("Add Game Folder…") { m.add() }
        } else if m.scanning {
          Text("Looking for games…").font(.title2.bold())
        } else {
          Text("No games found").font(.title2.bold())
          Text(
            "Folio looks for .nds, .3ds, .cci, .cxi and .3dsx files. If your games are in subfolders, turn on Subfolders for the folder in Settings."
          ).foregroundStyle(.secondary).multilineTextAlignment(.center).frame(maxWidth: 420)
          Button("Open Settings…") { app.settings() }
        }
      }.frame(maxWidth: .infinity, maxHeight: .infinity)
    } else {
      ScrollViewReader { reader in
        ScrollView {
          LazyVGrid(
            columns: list
              ? [GridItem(.flexible())] : [GridItem(.adaptive(minimum: tile), spacing: 18)],
            alignment: .leading, spacing: list ? 10 : 22
          ) {
            ForEach(m.results) { g in
              let stack =
                list
                ? AnyLayout(HStackLayout(spacing: 14))
                : AnyLayout(VStackLayout(alignment: .leading, spacing: 9))
              stack {
                Cover(m: m, g: g).frame(width: list ? 56 : nil, height: list ? 56 : nil)
                Text(g.title).font(.system(size: 15, weight: .semibold)).lineLimit(1).help(g.title)
                if list {
                  Spacer()
                  Text(g.system.short).font(.system(.caption, design: .monospaced))
                    .foregroundStyle(.secondary)
                }
              }
              .contentShape(Rectangle()).onTapGesture(count: 2) { app.play(g) }
              .simultaneousGesture(
                TapGesture().onEnded { _ in
                  m.selected = g
                  searching = false
                }
              )
              .id(g.id)
              .accessibilityElement(children: .ignore)
              .accessibilityLabel("\(g.title), \(g.system.name)")
              .accessibilityAddTraits(m.selected == g ? [.isButton, .isSelected] : .isButton)
              .accessibilityAction { app.play(g) }
              .accessibilityAction(named: "Details") { m.detail = g }
            }
          }.padding(.horizontal, 26).padding(.vertical, 6)
        }.onChange(of: m.selected) { _, g in
          if let g {
            reader.scrollTo(g.id)
            prefs.set(g.id, forKey: "selectedGame")
          }
        }
      }
    }
    Divider()
    HStack(spacing: 14) {
      Label(input.controllerName, systemImage: "gamecontroller").font(
        .system(size: 12, design: .monospaced))
      Spacer()
      if let g = m.selected, m.results.contains(g) {
        Button {
          m.detail = g
        } label: {
          Image(systemName: "info.circle").font(.title3)
        }.buttonStyle(.plain).help("Game details").accessibilityLabel("Game details")
        Prominent(title: "Play", symbol: "play.fill") { app.play(g) }
      }
    }.padding(.horizontal, 26).frame(height: 56)
  }
}
