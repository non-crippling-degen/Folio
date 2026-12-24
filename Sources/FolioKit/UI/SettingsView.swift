// SPDX-License-Identifier: GPL-3.0-or-later
import SwiftUI

/// A line drawing of a controller that lights up the buttons being held.
struct PadDrawing: View {
  @ObservedObject var monitor: InputMonitor
  var body: some View {
    let pressed = monitor.pressed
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
      func circle(_ x: Double, _ y: Double, _ r: Double, _ c: Control? = nil, _ label: String = "") {
        let ring = Path(ellipseIn: CGRect(x: x - r, y: y - r, width: r * 2, height: r * 2))
        let on = c.map(pressed.contains) ?? false
        if on { ctx.fill(ring, with: .color(lime)) } else { line(ring) }
        ctx.draw(
          Text(label).font(.system(size: 13, weight: .bold)).foregroundColor(on ? .black : .white),
          at: CGPoint(x: x, y: y))
      }
      for r in [19.0, 24] {
        circle(84, 62, r)
        circle(228, 111, r)
      }
      circle(301, 64, 12, .a, "A")
      circle(276, 89, 12, .b, "B")
      circle(276, 39, 12, .x, "X")
      circle(251, 64, 12, .y, "Y")
      circle(148, 47, 10, .select, "−")
      circle(212, 47, 10, .start, "+")
      for (c, x, y) in [(Control.right, 150, 110), (.left, 116, 110), (.up, 133, 93), (.down, 133, 127)]
      {
        let box = Path(
          roundedRect: CGRect(x: x - 8, y: y - 8, width: 16, height: 16), cornerRadius: 3)
        if pressed.contains(c) { ctx.fill(box, with: .color(lime)) } else { line(box) }
      }
      for (x, c, far) in [(65, Control.l, Control.zl), (248, .r, .zr)] {
        let b = Path(roundedRect: CGRect(x: x, y: 5, width: 48, height: 6), cornerRadius: 3)
        ctx.fill(
          b, with: .color(pressed.contains(c) || pressed.contains(far) ? lime : .white.opacity(0.6)))
      }
    }.frame(height: 184)
      .accessibilityLabel(
        pressed.isEmpty
          ? "Controller diagram. No buttons held."
          : "Held: " + pressed.map(\.label).sorted().joined(separator: ", "))
  }
}

struct SettingsView: View {
  @ObservedObject var m: Library
  @ObservedObject var input: Input
  @AppStorage("integer") var integer = false
  @AppStorage("smooth") var smooth = false
  @AppStorage("swap") var swap = false
  @AppStorage("gap") var gap = 0
  @AppStorage("hardware") var hardware = true
  @AppStorage("scale") var scale = 1
  @AppStorage("startFullscreen") var startFullscreen = false
  @AppStorage("tile") var tile = 158.0
  @AppStorage("boxArt") var boxArt = true
  @ViewState var tab = 0

  var body: some View {
    VStack(spacing: 18) {
      Picker("Section", selection: $tab) {
        Text("Library").tag(0)
        Text("Display").tag(1)
        Text("Controls").tag(2)
      }.pickerStyle(.segmented).labelsHidden().frame(width: 340)
      ScrollView {
        Group {
          switch tab {
          case 0: library
          case 1: display
          default: controls
          }
        }.frame(maxWidth: .infinity, alignment: .leading).padding()
      }
    }.padding(22).background(ink).tint(lime).preferredColorScheme(.dark)
      .onChange(of: tab) { _, tab in
        input.listening = nil
        input.monitor.watching = tab == 2
      }
      .onDisappear { input.monitor.watching = false }
  }

  private var library: some View {
    VStack(alignment: .leading, spacing: 16) {
      Text("Game folders").font(.title2.bold())
      FolderList(m: m)
      Divider()
      Text("Covers").font(.title2.bold())
      Slider(value: $tile, in: 120...280) { Text("Cover size") }
      Toggle("Download cover art", isOn: $boxArt)
      Text(
        "Covers come from the Libretro thumbnail collection and are matched by the game's file name, which is sent to GitHub and libretro.com. A cover you drop on a game always wins."
      ).font(.caption).foregroundStyle(.secondary)
      Divider()
      Text("Emulator cores").font(.title2.bold())
      CoreList()
    }
  }

  private var display: some View {
    VStack(alignment: .leading, spacing: 16) {
      Text("Screens").font(.title2.bold())
      HStack {
        Text("Layout")
        LayoutPicker(m: m)
      }
      Toggle("Swap the top and bottom screens", isOn: $swap)
      HStack {
        Slider(value: Binding(get: { Double(gap) }, set: { gap = Int($0.rounded()) }), in: 0...96) {
          Text("Gap between screens")
        }
        Text("\(gap) px").font(.system(.body, design: .monospaced)).frame(width: 52, alignment: .trailing)
      }
      Divider()
      Text("Picture").font(.title2.bold())
      Toggle("Integer scaling", isOn: $integer)
      Text("Only enlarges by whole numbers, so every game pixel is the same size.").font(.caption)
        .foregroundStyle(.secondary)
      Toggle("Smooth pixels", isOn: $smooth)
      Text("Off keeps pixels sharp. On blends neighbouring pixels.").font(.caption)
        .foregroundStyle(.secondary)
      Divider()
      Text("Nintendo 3DS").font(.title2.bold())
      Toggle("Draw with the graphics card", isOn: $hardware).disabled(Paths.moltenVK == nil)
      Picker("Internal resolution", selection: $scale) {
        ForEach(1...(System.threeDS.core.hardware?.maxScale ?? 1), id: \.self) { scale in
          // Verbatim, so that 1200 is not written 1,200.
          Text(
            verbatim: scale == 1
              ? "Native, 400 × 240" : "\(scale)x, \(400 * scale) × \(240 * scale)"
          ).tag(scale)
        }
      }.disabled(!hardware || Paths.moltenVK == nil).frame(maxWidth: 360)
      Text(
        Paths.moltenVK == nil
          ? "This copy of Folio has no MoltenVK, so 3DS games are drawn by the processor."
          : "Uses the core's Vulkan renderer, which is far faster than drawing with the processor and can draw above the console's resolution. If Vulkan cannot start, Folio says so and draws with the processor. Changes apply to the next game you start."
      ).font(.caption).foregroundStyle(.secondary)
      Divider()
      Text("Windows").font(.title2.bold())
      Toggle("Start games in fullscreen", isOn: $startFullscreen)
      Text(
        "With Separate Windows, drag each window to the display you want it on. Folio remembers where every window was for each set of connected displays. The green button, or Control-Command-F, fills the window's display without affecting the others."
      ).font(.caption).foregroundStyle(.secondary)
    }
    .onChange(of: swap) { _, _ in app.play.arrange() }
  }

  private var controls: some View {
    VStack(alignment: .leading, spacing: 14) {
      Text(input.controllerName).font(.title2.bold())
      Label(status, systemImage: "circle.fill").foregroundStyle(lime).font(
        .system(size: 11, design: .monospaced))
      PadDrawing(monitor: input.monitor)
      if input.controllerName != "No controller" {
        bindings(
          Control.buttons, value: { Input.display(input.padBindings[$0]) },
          listening: { .pad($0) })
        HStack {
          Text("Choose a button here, then press the one on your controller.").font(.caption)
            .foregroundStyle(.secondary)
          Spacer()
          Button("Reset Controller") { input.resetPad() }
        }
      } else {
        Text(
          "Connect a controller by Bluetooth or USB and it appears here. Switch, Xbox, PlayStation, 8BitDo and other controllers macOS recognises all work."
        ).font(.caption).foregroundStyle(.secondary)
      }
      Divider()
      Text("Keyboard").font(.title2.bold())
      bindings(
        Control.allCases, value: { input.keys[$0].map(KeyNames.name) ?? "—" },
        listening: { .key($0) })
      HStack {
        Text("Choose a control, then press a key. Escape cancels.").font(.caption)
          .foregroundStyle(.secondary)
        Spacer()
        Button("Reset Keyboard") { input.resetKeys() }
      }
    }.onAppear { input.monitor.watching = tab == 2 }
  }

  private var status: String {
    switch input.listening {
    case .pad(let control): "Press a controller button for \(control.label)"
    case .key(let control): "Press a key for \(control.label)"
    case nil: input.controllerName == "No controller" ? "Waiting for a controller" : "Connected"
    }
  }

  private func bindings(
    _ list: [Control], value: @escaping (Control) -> String,
    listening: @escaping (Control) -> Input.Listening
  ) -> some View {
    LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())], spacing: 6) {
      ForEach(list, id: \.self) { control in
        HStack {
          Text(control.label).lineLimit(1)
          Spacer()
          Button(input.listening == listening(control) ? "…" : value(control)) {
            input.listening = listening(control)
          }.frame(minWidth: 72).accessibilityLabel(
            "\(control.label), currently \(value(control)). Change")
        }.padding(.horizontal, 12).frame(height: 29).background(
          .white.opacity(0.05), in: RoundedRectangle(cornerRadius: 6))
      }
    }
  }
}
