// SPDX-License-Identifier: GPL-3.0-or-later
import FolioCore
import GameController
import SwiftUI

let coreSource = "https://buildbot.libretro.com/nightly/apple/osx/arm64/latest/"
enum InstallError: LocalizedError {
  case failed
  var errorDescription: String? {
    "Could not install the arm64 core. Check the download and try again."
  }
}
func process(_ path: String, _ args: [String], to file: URL? = nil) throws {
  let p = Process()
  p.executableURL = URL(fileURLWithPath: path)
  p.arguments = args
  var handle: FileHandle?
  if let file {
    files.createFile(atPath: file.path, contents: nil)
    handle = try FileHandle(forWritingTo: file)
    p.standardOutput = handle
  }
  defer { try? handle?.close() }
  try p.run()
  p.waitUntilExit()
  if p.terminationStatus != 0 { throw InstallError.failed }
}
func installCore(_ core: CoreProfile) async throws {
  let (zip, response) = try await URLSession.shared.download(
    from: URL(string: coreSource + core.file + ".zip")!)
  defer { try? files.removeItem(at: zip) }
  guard let r = response as? HTTPURLResponse, r.statusCode == 200,
    r.url?.host == "buildbot.libretro.com", r.url?.scheme == "https"
  else { throw InstallError.failed }
  let tmp = Paths.cores.appendingPathComponent(UUID().uuidString)
  defer { try? files.removeItem(at: tmp) }
  try process("/usr/bin/unzip", ["-p", zip.path, core.file], to: tmp)
  try process("/usr/bin/lipo", ["-verify_arch", "arm64", tmp.path])
  try process("/usr/bin/codesign", ["--force", "--sign", "-", tmp.path])
  try? files.removeItem(at: core.url)
  try files.moveItem(at: tmp, to: core.url)
}
struct PadDrawing: View {
  let pressed: Set<Int>
  var body: some View {
    Canvas { ctx, size in
      let s = min(size.width / 360, size.height / 192)
      ctx.translateBy(x: (size.width - 360 * s) / 2, y: 0)
      ctx.scaleBy(x: s, y: s)
      func line(_ p: Path) { ctx.stroke(p, with: .color(.white.opacity(0.76)), lineWidth: 1.45) }
      var p = Path()
      p.move(to: CGPoint(x: 89, y: 15))
      p.addLine(to: CGPoint(x: 271, y: 15))
      p.addCurve(
        to: CGPoint(x: 343, y: 158), control1: CGPoint(x: 328, y: 8),
        control2: CGPoint(x: 340, y: 107))
      p.addCurve(
        to: CGPoint(x: 309, y: 179), control1: CGPoint(x: 346, y: 185),
        control2: CGPoint(x: 329, y: 191))
      p.addLine(to: CGPoint(x: 257, y: 144))
      p.addLine(to: CGPoint(x: 103, y: 144))
      p.addLine(to: CGPoint(x: 51, y: 179))
      p.addCurve(
        to: CGPoint(x: 17, y: 158), control1: CGPoint(x: 31, y: 191),
        control2: CGPoint(x: 14, y: 185))
      p.addCurve(
        to: CGPoint(x: 89, y: 15), control1: CGPoint(x: 20, y: 107), control2: CGPoint(x: 32, y: 8))
      line(p)
      func circle(_ x: Double, _ y: Double, _ r: Double, _ i: Int = -1, _ label: String = "") {
        let ring = Path(ellipseIn: CGRect(x: x - r, y: y - r, width: r * 2, height: r * 2))
        if pressed.contains(i) { ctx.fill(ring, with: .color(lime)) } else { line(ring) }
        ctx.draw(
          Text(label).font(.system(size: 13, weight: .bold)).foregroundColor(
            pressed.contains(i) ? .black : .white), at: CGPoint(x: x, y: y))
      }
      for r in [19.0, 24] {
        circle(84, 62, r)
        circle(228, 111, r)
      }
      circle(301, 64, 12, 0, "A")
      circle(276, 89, 12, 1, "B")
      circle(276, 39, 12, 10, "X")
      circle(251, 64, 12, 11, "Y")
      circle(148, 47, 10, 2, "−")
      circle(212, 47, 10, 3, "+")
      for (i, x, y) in [(4, 150, 110), (5, 116, 110), (6, 133, 93), (7, 133, 127)] {
        let box = Path(
          roundedRect: CGRect(x: x - 8, y: y - 8, width: 16, height: 16), cornerRadius: 3)
        if pressed.contains(i) { ctx.fill(box, with: .color(lime)) } else { line(box) }
      }
      for (x, i) in [(65, 9), (248, 8)] {
        let b = Path(roundedRect: CGRect(x: x, y: 5, width: 48, height: 6), cornerRadius: 3)
        ctx.fill(b, with: .color(pressed.contains(i) ? lime : .white.opacity(0.6)))
      }
    }.frame(height: 184)
  }
}
struct SettingsView: View {
  @ObservedObject var m: Library
  @AppStorage("integer") var integer = false
  @AppStorage("smooth") var smooth = false
  @AppStorage("tile") var tile = 158.0
  @ViewState var tab = 0
  @ViewState var installing = false
  @ViewState var next = System.ds
  @ViewState var installed = Set(System.allCases.filter { $0.core.isInstalled })
  @ViewState var message = ""
  @ViewState var confirm = false
  var body: some View {
    VStack(spacing: 18) {
      Picker("", selection: $tab) {
        Text("Library").tag(0)
        Text("Display").tag(1)
        Text("Controller").tag(2)
      }.pickerStyle(.segmented).labelsHidden().frame(width: 340)
      ScrollView {
        if tab == 0 {
          VStack(alignment: .leading, spacing: 16) {
            Text("Game folders").font(.title2.bold())
            ForEach(m.folders, id: \.self) { path in
              HStack {
                Text(path).lineLimit(1).truncationMode(.middle)
                Spacer()
                Button("Remove") {
                  prefs.set(m.folders.filter { $0 != path }, forKey: "folders")
                  m.reload()
                }
              }
            }
            HStack {
              Button("Add Folder…") { m.add() }
              Button("Rescan") { m.reload() }
            }
            Divider()
            Slider(value: $tile, in: 120...280) { Text("Cover size") }
            Text(
              "Folio checks Libretro for box art using the original No-Intro filename. A cover you drop on a game always takes priority."
            ).foregroundStyle(.secondary)
            Divider()
            Text("Libretro cores").font(.title2.bold())
            ForEach(System.allCases, id: \.self) { system in
              HStack {
                VStack(alignment: .leading) {
                  Text(system.core.name).bold()
                  Text(system.name).foregroundStyle(.secondary)
                }
                Spacer()
                if installed.contains(system) {
                  Label("Installed", systemImage: "checkmark.circle").foregroundStyle(lime)
                } else {
                  Button(installing && next == system ? "Downloading…" : "Install…") {
                    next = system
                    confirm = true
                  }.disabled(installing)
                }
              }
            }
            Text(message).foregroundStyle(.secondary)
              .alert(
                "Install " + next.core.name + " from Libretro?",
                isPresented: $confirm
              ) {
                Button("Cancel", role: .cancel) {}
                Button("Install") {
                  installing = true
                  message = ""
                  Task {
                    do {
                      try await installCore(next.core)
                      installed.insert(next)
                    } catch { message = error.localizedDescription }
                    installing = false
                  }
                }
              } message: {
                Text(
                  "Downloads an executable nightly core from buildbot.libretro.com and signs it locally. Only install if you trust this source."
                )
              }
          }.frame(maxWidth: .infinity, alignment: .leading).padding()
        } else if tab == 1 {
          VStack(alignment: .leading, spacing: 20) {
            Text("Screen layout").font(.title2.bold())
            LayoutPicker(m: m)
            Divider()
            Toggle("Integer scaling", isOn: $integer)
            Toggle("Smooth pixels", isOn: $smooth)
            Text(
              "Move each play window to its display. Folio remembers window positions for each monitor setup. Use the green window button to enter fullscreen."
            ).foregroundStyle(.secondary)
          }.frame(maxWidth: .infinity, alignment: .leading).padding()
        } else {
          VStack(spacing: 8) {
            Text(m.pad).font(.title2.bold())
            Label(
              m.listening.map { "Press a button for " + inputs[$0] }
                ?? (m.pad == "No controller" ? "Waiting for controller" : "Connected"),
              systemImage: "circle.fill"
            ).foregroundStyle(lime).font(.system(size: 11, design: .monospaced))
            PadDrawing(pressed: m.active)
            LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())], spacing: 6) {
              ForEach(inputs.indices, id: \.self) { i in
                HStack {
                  Text(inputs[i])
                  Spacer()
                  Button(m.listening == i ? "…" : inputs[m.mapping[i]]) { m.listening = i }.frame(
                    width: 72)
                }.padding(.horizontal, 12).frame(height: 29).background(
                  .white.opacity(0.05), in: RoundedRectangle(cornerRadius: 6))
              }
            }
            HStack {
              Text("Select a mapping, then press a button.").foregroundStyle(.secondary)
              Spacer()
              Button("Reset Defaults") {
                m.mapping = Array(inputs.indices)
                m.listening = nil
              }
            }
          }.padding(.horizontal, 12)
        }
      }
    }.padding(22).background(ink).tint(lime).preferredColorScheme(.dark).onChange(of: tab) { _, _ in
      m.listening = nil
    }
  }
}
extension AppDelegate {
  func poll() {
    let controller = GCController.controllers().first(where: { $0.extendedGamepad != nil })
    let name = controller?.vendorName ?? controller?.productCategory ?? "No controller"
    if m.pad != name { m.pad = name }
    var down = Set<Int>()
    if let pad = controller?.extendedGamepad {
      let isNintendo =
        (name + " " + (controller?.productCategory ?? "")).lowercased().range(
          of: "switch|nintendo|8bitdo|joy-con|pro controller", options: .regularExpression) != nil
      let faces = [pad.buttonA, pad.buttonB, pad.buttonX, pad.buttonY]
      let labels = faces.map { $0.sfSymbolsName?.prefix(1).uppercased() ?? "" }
      let valid = Set(labels) == Set(["A", "B", "X", "Y"])
      for j in faces.indices where faces[j].isPressed {
        let i =
          valid
          ? inputs.firstIndex(of: labels[j])! : (isNintendo ? [1, 0, 11, 10] : [0, 1, 10, 11])[j]
        down.insert(i)
      }
      let buttons: [GCControllerButtonInput?] = [
        pad.buttonOptions, pad.buttonMenu, pad.dpad.right, pad.dpad.left, pad.dpad.up,
        pad.dpad.down, pad.rightShoulder, pad.leftShoulder, pad.leftTrigger, pad.rightTrigger,
      ]
      for (j, b) in buttons.enumerated() where b?.isPressed == true {
        down.insert([2, 3, 4, 5, 6, 7, 8, 9, 12, 13][j])
      }
      let x = pad.leftThumbstick.xAxis.value
      let y = pad.leftThumbstick.yAxis.value
      if game?.az != true {
        if x > 0.55 { down.insert(4) }
        if x < -0.55 { down.insert(5) }
        if y > 0.55 { down.insert(6) }
        if y < -0.55 { down.insert(7) }
      }
      folioSetSticks(
        Int32(x * 32767), Int32(-y * 32767), Int32(pad.rightThumbstick.xAxis.value * 32767),
        Int32(-pad.rightThumbstick.yAxis.value * 32767))
    } else {
      folioSetSticks(0, 0, 0, 0)
    }
    let hit = down.subtracting(m.active)
    if m.active != down { m.active = down }
    if let target = m.listening, let key = hit.first {
      if let index = m.mapping.firstIndex(of: key) { m.mapping.swapAt(index, target) }
      m.listening = nil
    } else if main.isKeyWindow && !hit.isEmpty {
      let arr = m.results
      if let i = arr.firstIndex(where: { $0 == m.selected }) {
        let cols =
          prefs.bool(forKey: "list")
          ? 1
          : max(
            1,
            Int(
              (main.frame.width - 34)
                / ((prefs.double(forKey: "tile") == 0 ? 158 : prefs.double(forKey: "tile")) + 18)))
        let delta =
          hit.contains(4)
          ? 1 : hit.contains(5) ? -1 : hit.contains(6) ? -cols : hit.contains(7) ? cols : 0
        if hit.contains(0) {
          play(arr[i])
        } else if hit.contains(1) {
          m.detail = nil
        } else if delta != 0 {
          m.selected = arr[max(0, min(arr.count - 1, i + delta))]
        }
      }
    }
    // Libretro joypad bit for each entry of `inputs`.
    let bits = [8, 0, 2, 3, 7, 6, 4, 5, 11, 10, 9, 1, 12, 13]
    var mask: UInt32 = 0
    if settingsWindow?.isKeyWindow != true {
      for i in inputs.indices where down.contains(m.mapping[i]) || keyboard.contains(i) {
        mask |= 1 << bits[i]
      }
    }
    folioSetButtons(mask)
  }
}
