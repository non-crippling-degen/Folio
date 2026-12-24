// SPDX-License-Identifier: GPL-3.0-or-later
import SwiftUI

let lime = Color(red: 0.81, green: 0.98, blue: 0.34)
let ink = Color(red: 0.081, green: 0.09, blue: 0.11)

// The class named `State` would otherwise shadow SwiftUI's in some scopes.
typealias ViewState<Value> = SwiftUI.State<Value>

/// The Folio mark: two slanted lime bars.
struct Mark: View {
  var body: some View {
    HStack(spacing: 3) {
      ForEach(0..<2) { _ in Rectangle().fill(lime).frame(width: 7, height: 16) }
    }.transformEffect(CGAffineTransform(a: 1, b: 0, c: -0.42, d: 1, tx: 3, ty: 0)).padding(
      .horizontal, 5
    ).accessibilityHidden(true)
  }
}

/// The primary lime button.
struct Prominent: View {
  let title: String
  var symbol: String?
  var action: () -> Void
  @Environment(\.isEnabled) private var enabled
  var body: some View {
    Button(action: action) {
      Group {
        if let symbol { Label(title, systemImage: symbol) } else { Text(title) }
      }.font(.system(size: 15, weight: .bold)).padding(.horizontal, 23).frame(height: 36)
        .foregroundStyle(.black).background(
          lime.opacity(enabled ? 1 : 0.4), in: RoundedRectangle(cornerRadius: 8))
    }.buttonStyle(.plain)
  }
}

struct WindowDrag: NSViewRepresentable {
  final class Area: NSView {
    override func mouseDown(with event: NSEvent) { window?.performDrag(with: event) }
  }
  func makeNSView(context: Context) -> Area { Area() }
  func updateNSView(_ view: Area, context: Context) {}
}

/// The folders in the library, with their state. Used by onboarding and
/// Settings.
struct FolderList: View {
  @ObservedObject var m: Library
  var body: some View {
    VStack(alignment: .leading, spacing: 10) {
      ForEach(m.folders) { folder in
        HStack(spacing: 10) {
          Image(systemName: folder.available ? "folder" : "exclamationmark.triangle")
            .foregroundStyle(folder.available ? lime : .orange).accessibilityHidden(true)
          VStack(alignment: .leading, spacing: 2) {
            Text(folder.record.path).lineLimit(1).truncationMode(.middle).help(folder.record.path)
            Text(
              folder.available
                ? (folder.games == 1 ? "1 game" : "\(folder.games) games")
                : "Not available. Reconnect its drive, or remove it if it was deleted."
            ).font(.caption).foregroundStyle(.secondary)
          }
          Spacer()
          Toggle(
            "Subfolders",
            isOn: Binding(
              get: { folder.record.recursive }, set: { m.setRecursive(folder, $0) })
          ).toggleStyle(.checkbox).help("Also look in folders inside this one")
          Button("Remove") { m.remove(folder) }
            .accessibilityLabel("Remove \(folder.record.path)")
        }
      }
      HStack {
        Button("Add Folder…") { m.add() }
        if !m.folders.isEmpty { Button("Rescan") { m.reload() } }
        if m.scanning { ProgressView().controlSize(.small) }
      }
    }
  }
}

/// The two emulator cores with install controls.
struct CoreList: View {
  @ObservedObject var cores = Cores.shared
  @ViewState private var pending: System?
  var body: some View {
    VStack(alignment: .leading, spacing: 12) {
      ForEach(System.allCases, id: \.self) { system in
        HStack {
          VStack(alignment: .leading, spacing: 2) {
            Text(system.core.name).bold()
            Text(
              cores.installed.contains(system)
                ? "\(system.name) · installed "
                  + (cores.installedDate(system)?.formatted(date: .abbreviated, time: .omitted)
                    ?? "")
                : "\(system.name) · not installed"
            ).font(.caption).foregroundStyle(.secondary)
          }
          Spacer()
          if cores.busy == system {
            ProgressView().controlSize(.small)
          } else {
            if cores.installed.contains(system) {
              Image(systemName: "checkmark.circle.fill").foregroundStyle(lime)
                .accessibilityLabel("Installed")
            }
            Menu(cores.installed.contains(system) ? "Update" : "Install") {
              Button("Download from Libretro…") { pending = system }
              Button("Choose File…") { cores.chooseFile(system) }
            }.fixedSize().disabled(cores.busy != nil)
          }
        }
      }
      if !cores.message.isEmpty { Text(cores.message).foregroundStyle(.orange) }
    }
    .alert(
      "Download \(pending?.core.name ?? "") from Libretro?",
      isPresented: Binding(get: { pending != nil }, set: { if !$0 { pending = nil } })
    ) {
      Button("Cancel", role: .cancel) {}
      Button("Download") { if let pending { cores.download(pending) } }
    } message: {
      Text(
        "Folio downloads the latest nightly build from buildbot.libretro.com and signs it for this Mac. A core is a program that runs with Folio's access to your files. Only continue if you trust that source."
      )
    }
  }
}
