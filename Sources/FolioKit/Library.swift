// SPDX-License-Identifier: GPL-3.0-or-later
import CryptoKit
import GameController
import SwiftUI

let lime = Color(red: 0.81, green: 0.98, blue: 0.34)
let ink = Color(red: 0.081, green: 0.09, blue: 0.11)
let prefs = UserDefaults.standard
let files = FileManager.default
let support = files.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
  .appendingPathComponent("Folio", isDirectory: true)
let inputs = [
  "A", "B", "Select", "Start", "Right", "Left", "Up", "Down", "R", "L", "X", "Y", "ZL", "ZR",
]
struct Game: Identifiable, Hashable {
  let url: URL
  var id: String { url.path }
  var az: Bool { url.pathExtension.lowercased() != "nds" }
  var base: String { url.deletingPathExtension().lastPathComponent }
  var title: String { prefs.string(forKey: "title" + id) ?? base }
  var save: URL { url.deletingPathExtension().appendingPathExtension("sav") }
  var hash: String { SHA256.hash(data: Data(id.utf8)).map { String(format: "%02x", $0) }.joined() }
  func image(_ manual: Bool) -> URL {
    support.appendingPathComponent(hash + (manual ? ".custom" : ".box"))
  }
  func cover() -> NSImage? { NSImage(contentsOf: image(true)) ?? NSImage(contentsOf: image(false)) }
  func fetch() async {
    guard cover() == nil, base.contains(" ("), !Task.isCancelled else { return }
    let set = az ? "Nintendo - Nintendo 3DS" : "Nintendo - Nintendo DS"
    let name = base.components(separatedBy: CharacterSet(charactersIn: "&*/:`<>?\\|")).joined(
      separator: "_")
    let variants =
      name.contains("(USA)")
      ? [name, name.replacingOccurrences(of: "(USA)", with: "(USA, Australia)")] : [name]
    for candidate in variants {
      for baseURL in [
        URL(string: "https://raw.githubusercontent.com/libretro-thumbnails/")!
          .appendingPathComponent(set.replacingOccurrences(of: " ", with: "_"))
          .appendingPathComponent("master"),
        URL(string: "https://thumbnails.libretro.com")!.appendingPathComponent(set),
      ] {
        let url = baseURL.appendingPathComponent("Named_Boxarts").appendingPathComponent(
          candidate + ".png")
        guard let (d, response) = try? await URLSession.shared.data(from: url),
          (response as? HTTPURLResponse)?.statusCode == 200, NSImage(data: d) != nil
        else { continue }
        try? d.write(to: image(false), options: .atomic)
        return
      }
    }
  }
}
enum Layout: String, CaseIterable {
  case stacked = "Stacked"
  case side = "Side by Side"
  case split = "Separate Windows"
}
final class Library: ObservableObject {
  @Published var games = [Game]()
  @Published var selected: Game?
  @Published var detail: Game?
  @Published var query = ""
  @Published var revision = 0
  @Published var failure: String?
  @Published var pad = "No controller"
  @Published var active = Set<Int>()
  @Published var listening: Int?
  @Published var mapping = (prefs.array(forKey: "map") as? [Int]) ?? Array(inputs.indices) {
    didSet { prefs.set(mapping, forKey: "map") }
  }
  @Published var layout = Layout(rawValue: prefs.string(forKey: "layout") ?? "") ?? .stacked {
    didSet { prefs.set(layout.rawValue, forKey: "layout") }
  }
  var folders: [String] { prefs.stringArray(forKey: "folders") ?? [] }
  var results: [Game] {
    let sorted = games.filter { query.isEmpty || $0.title.localizedCaseInsensitiveContains(query) }
      .sorted { $0.title.localizedStandardCompare($1.title) == .orderedAscending }
    return prefs.bool(forKey: "reverse") ? Array(sorted.reversed()) : sorted
  }
  func add() {
    let p = NSOpenPanel()
    p.canChooseDirectories = true
    p.canChooseFiles = false
    p.allowsMultipleSelection = true
    p.prompt = "Add Folder"
    if p.runModal() == .OK {
      prefs.set(Array(Set(folders + p.urls.map { $0.path })), forKey: "folders")
      reload()
    }
  }
  func reload() {
    var all = [Game]()
    for path in folders {
      do {
        for url in try files.contentsOfDirectory(
          at: URL(fileURLWithPath: path), includingPropertiesForKeys: nil,
          options: .skipsHiddenFiles)
        where ["nds", "3ds", "cci", "cxi", "3dsx", "zcci", "zcxi"].contains(
          url.pathExtension.lowercased())
        { all.append(Game(url: url)) }
      } catch { failure = error.localizedDescription }
    }
    games = all
    selected = results.first(where: { $0.id == prefs.string(forKey: "selected") }) ?? results.first
  }
  func edit(_ g: Game) {
    let a = NSAlert()
    a.messageText = "Rename game"
    a.informativeText = "Only the title in Folio will change."
    let f = NSTextField(frame: NSRect(x: 0, y: 0, width: 350, height: 26))
    f.stringValue = g.title
    a.accessoryView = f
    a.window.initialFirstResponder = f
    a.addButton(withTitle: "Save")
    a.addButton(withTitle: "Cancel")
    if a.runModal() == .alertFirstButtonReturn {
      let s = f.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
      prefs.set(s.isEmpty ? nil : s, forKey: "title" + g.id)
      revision += 1
    }
  }
  func art(_ url: URL, _ g: Game) {
    do {
      let data = try Data(contentsOf: url)
      guard NSImage(data: data) != nil else {
        failure = "Select a readable image."
        return
      }
      try data.write(to: g.image(true), options: .atomic)
      revision += 1
    } catch { failure = error.localizedDescription }
  }
}
struct Mark: View {
  var body: some View {
    HStack(spacing: 3) {
      ForEach(0..<2) { _ in Rectangle().fill(lime).frame(width: 7, height: 16) }
    }.transformEffect(CGAffineTransform(a: 1, b: 0, c: -0.42, d: 1, tx: 3, ty: 0)).padding(
      .horizontal, 5)
  }
}
struct Cover: View {
  @ObservedObject var m: Library
  let g: Game
  @ViewState private var image: NSImage?
  @ViewState private var hover = false
  @ViewState private var drop = false
  var body: some View {
    ZStack {
      if let image {
        Image(nsImage: image).resizable().scaledToFit()
      } else {
        let hue = Double(Int(g.hash.prefix(2), radix: 16) ?? 100) / 255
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
              Text(g.az ? "NINTENDO 3DS" : "NINTENDO DS").font(
                .system(size: w * 0.052, weight: .medium, design: .monospaced)
              ).tracking(1)
              Spacer()
              Text(g.title.components(separatedBy: " (").first ?? g.title).font(
                .system(size: w * 0.132, weight: .black)
              ).tracking(-0.7).lineLimit(5).minimumScaleFactor(0.52).multilineTextAlignment(
                .leading)
            }.padding(w * 0.085).frame(width: w, height: w, alignment: .leading)
          }.frame(width: w, height: w, alignment: .bottomLeading).clipped()
        }
      }
    }.aspectRatio(1, contentMode: .fit).background(.black.opacity(0.2)).clipShape(
      RoundedRectangle(cornerRadius: 5)
    )
    .overlay(
      RoundedRectangle(cornerRadius: 7).inset(by: -3).stroke(
        drop || (m.selected == g && m.detail == nil) ? lime : hover ? .white.opacity(0.5) : .clear,
        lineWidth: 2)
    )
    .scaleEffect(hover ? 1.016 : 1).animation(.easeOut(duration: 0.15), value: hover).onHover {
      hover = $0
    }
    .dropDestination(for: URL.self) { urls, _ in
      guard let u = urls.first else { return false }
      m.art(u, g)
      return true
    } isTargeted: {
      drop = $0
    }
    .task(id: g.id + String(m.revision)) {
      image = g.cover()
      if image == nil {
        await g.fetch()
        image = g.cover()
      }
    }
    .contextMenu {
      Button("Game Details") { m.detail = g }
      Button("Rename…") { m.edit(g) }
      Button("Choose Cover…") {
        let p = NSOpenPanel()
        p.allowedContentTypes = [.image]
        if p.runModal() == .OK, let u = p.url { m.art(u, g) }
      }
      Button("Reveal in Finder") { NSWorkspace.shared.activateFileViewerSelecting([g.url]) }
    }
  }
}
struct Play: View {
  var action: () -> Void
  var body: some View {
    Button(action: action) {
      Label("Play", systemImage: "play.fill").font(.system(size: 15, weight: .bold)).padding(
        .horizontal, 23
      ).frame(height: 36).foregroundStyle(.black).background(
        lime, in: RoundedRectangle(cornerRadius: 8))
    }.buttonStyle(.plain)
  }
}
struct LibraryView: View {
  @ObservedObject var m: Library
  @AppStorage("list") var list = false
  @AppStorage("reverse") var reverse = false
  @AppStorage("tile") var tile = 158.0
  @FocusState var searching: Bool
  var body: some View {
    VStack(spacing: 0) {
      HStack(spacing: 12) {
        if m.detail != nil {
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
        if m.detail == nil {
          HStack {
            Image(systemName: "magnifyingglass")
            TextField("Search Games", text: $m.query).textFieldStyle(.plain).focused($searching)
          }.padding(8).frame(width: 220).overlay(
            RoundedRectangle(cornerRadius: 8).stroke(.white.opacity(0.2)))
          Button {
            m.add()
          } label: {
            Image(systemName: "folder.badge.plus")
          }.help("Add folder")
        }
        Button {
          app.settings()
        } label: {
          Image(systemName: "gearshape").font(.title3)
        }
      }.buttonStyle(.plain).padding(.horizontal, 24).padding(.leading, 66).frame(height: 52)
        .background(WindowDrag()).overlay(alignment: .bottom) { Divider() }
      if let g = m.detail {
        HStack(spacing: 36) {
          VStack(alignment: .leading, spacing: 16) {
            Cover(m: m, g: g)
            Label("Drop an image to replace cover", systemImage: "photo").font(
              .system(size: 12, design: .monospaced)
            ).foregroundStyle(.secondary)
          }.frame(maxWidth: 470)
          VStack(alignment: .leading, spacing: 22) {
            Text(g.az ? "NINTENDO 3DS" : "NINTENDO DS").tracking(3).font(
              .system(size: 13, design: .monospaced))
            HStack {
              Text(g.title).font(.system(size: 38, weight: .bold)).lineLimit(4).minimumScaleFactor(
                0.55)
              Button {
                m.edit(g)
              } label: {
                Image(systemName: "pencil").font(.title2)
              }.buttonStyle(.plain)
            }
            Play { app.play(g) }
            Divider()
            Grid(alignment: .leading, horizontalSpacing: 16, verticalSpacing: 16) {
              GridRow {
                Text("ROM")
                Text(g.url.lastPathComponent).textSelection(.enabled)
              }
              GridRow {
                Text("SAVE")
                Text(g.az ? "Azahar SD storage" : g.save.lastPathComponent)
              }
              GridRow {
                Text("LAYOUT")
                LayoutPicker(m: m)
              }
            }.font(.system(size: 12, design: .monospaced))
          }.frame(maxWidth: .infinity, alignment: .leading)
        }.padding(38).frame(maxWidth: .infinity, maxHeight: .infinity)
      } else {
        HStack {
          VStack(alignment: .leading, spacing: 3) {
            Text("Library").font(.system(size: 32, weight: .bold))
            Text(m.results.count == 1 ? "1 game" : "\(m.results.count) games").font(
              .system(size: 13, design: .monospaced)
            ).foregroundStyle(.secondary)
          }
          Spacer()
          Picker("Sort by", selection: $reverse) {
            Text("Name").tag(false)
            Text("Name Z–A").tag(true)
          }.fixedSize()
          Picker("", selection: $list) {
            Image(systemName: "square.grid.2x2.fill").tag(false)
            Image(systemName: "list.bullet").tag(true)
          }.pickerStyle(.segmented).frame(width: 86)
        }.padding(.horizontal, 26).padding(.vertical, 18)
        if m.results.isEmpty {
          VStack(spacing: 18) {
            Image(systemName: "rectangle.stack").font(.system(size: 42)).foregroundStyle(lime)
            Text(m.query.isEmpty ? "Your collection starts here" : "No matches").font(
              .title2.bold())
            Button("Add Game Folder…") { m.add() }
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
                    Text(g.title).font(.system(size: 15, weight: .semibold)).lineLimit(1).help(
                      g.title)
                    if list {
                      Spacer()
                      Text(g.az ? "3DS" : "DS").font(.system(.caption, design: .monospaced))
                        .foregroundStyle(.secondary)
                    }
                  }
                  .contentShape(Rectangle()).onTapGesture(count: 2) { app.play(g) }
                  .simultaneousGesture(
                    TapGesture().onEnded { _ in
                      m.selected = g
                      searching = false
                    }
                  ).id(g)
                }
              }.padding(.horizontal, 26).padding(.vertical, 6)
            }.onChange(of: m.selected) { _, g in
              if let g {
                reader.scrollTo(g)
                prefs.set(g.id, forKey: "selected")
              }
            }
          }
        }
        Divider()
        HStack(spacing: 14) {
          Label(m.pad, systemImage: "gamecontroller").font(.system(size: 12, design: .monospaced))
          Spacer()
          if let g = m.selected, m.results.contains(g) {
            Button {
              m.detail = g
            } label: {
              Image(systemName: "info.circle").font(.title3)
            }.buttonStyle(.plain).help("Game details")
            Play { app.play(g) }
          }
        }.padding(.horizontal, 26).frame(height: 56)
      }
    }.foregroundStyle(.white).background(ink).preferredColorScheme(.dark).tint(lime)
      .onChange(of: m.query) { _, _ in m.selected = m.results.first }
      .onChange(of: m.layout) { _, _ in
        app.fallback = false
        app.arrange()
      }
      .alert(
        "Folio",
        isPresented: Binding(get: { m.failure != nil }, set: { if !$0 { m.failure = nil } })
      ) {
        Button("OK") { m.failure = nil }
      } message: {
        Text(m.failure ?? "")
      }
  }
}
struct WindowDrag: NSViewRepresentable {
  class Area: NSView { override func mouseDown(with e: NSEvent) { window?.performDrag(with: e) } }
  func makeNSView(context: Context) -> Area { Area() }
  func updateNSView(_ v: Area, context: Context) {}
}
struct LayoutPicker: View {
  @ObservedObject var m: Library
  var body: some View {
    Picker("Layout", selection: $m.layout) {
      ForEach(Layout.allCases, id: \.self) { Text($0.rawValue) }
    }.labelsHidden().fixedSize()
  }
}
typealias ViewState<Value> = SwiftUI.State<Value>
