// SPDX-License-Identifier: GPL-3.0-or-later
import SwiftUI

/// Shown in the library window the first time Folio opens: what it is, where
/// the games are, which cores to install, and how to play.
struct Onboarding: View {
  @ObservedObject var m: Library
  @ObservedObject var input: Input
  @ObservedObject private var cores = Cores.shared
  @AppStorage("boxArt") private var boxArt = true
  @ViewState private var step = 0
  private let titles = ["Welcome", "Games", "Emulator cores", "Playing"]

  var body: some View {
    VStack(spacing: 0) {
      ScrollView {
        VStack(alignment: .leading, spacing: 18) {
          Text("STEP \(step + 1) OF \(titles.count)").font(
            .system(size: 12, design: .monospaced)
          ).tracking(2).foregroundStyle(lime)
          Text(titles[step]).font(.system(size: 34, weight: .bold))
          page
        }.frame(maxWidth: 620, alignment: .leading).padding(40).frame(maxWidth: .infinity)
      }
      Divider()
      HStack {
        if step > 0 { Button("Back") { step -= 1 } }
        Spacer()
        if step < titles.count - 1 {
          Prominent(title: step == 1 && m.folders.isEmpty ? "Skip for Now" : "Continue") {
            step += 1
          }
        } else {
          Prominent(title: "Open Library") { m.onboarded = true }
        }
      }.padding(.horizontal, 26).frame(height: 56)
    }
  }

  @ViewBuilder private var page: some View {
    switch step {
    case 0:
      Text(
        "Folio plays Nintendo DS and Nintendo 3DS games on your Mac, with each console screen in its own window if you like."
      ).font(.title3)
      Text(
        "Folio does not include games, system files or emulator cores. Use games you have dumped from cartridges and consoles you own."
      ).foregroundStyle(.secondary)
      Text(
        "Folio has no accounts and no tracking. The only thing it can send is a cover art lookup, which you can turn off in the last step."
      ).foregroundStyle(.secondary)
    case 1:
      Text(
        "Choose the folders that hold your games. Folio only reads them. It never moves, renames or deletes your files."
      ).foregroundStyle(.secondary)
      FolderList(m: m)
      Text("Folders on external drives work too. Their games reappear when the drive is connected.")
        .font(.caption).foregroundStyle(.secondary)
    case 2:
      Text(
        "Folio runs games with two open-source emulator cores. Install the ones for the systems you play. You can do this later in Settings."
      ).foregroundStyle(.secondary)
      CoreList()
    default:
      Label(
        input.controllerName == "No controller"
          ? "No controller connected. Connect one any time by Bluetooth or USB."
          : "\(input.controllerName) is connected and ready.",
        systemImage: "gamecontroller")
      Text(
        "On the keyboard: arrow keys for the D-pad, Z and X for A and B, A and S for X and Y, Q and E for L and R, Return for Start and Space for Select. I, J, K and L move the 3DS Circle Pad. Click or drag on the lower screen to use the stylus. Everything can be changed in Settings."
      ).foregroundStyle(.secondary)
      Divider()
      Toggle("Download cover art", isOn: $boxArt)
      Text(
        "Folio looks covers up in the Libretro thumbnail collection, hosted on GitHub and libretro.com. Each lookup sends a game's file name, without its folder, to those servers."
      ).font(.caption).foregroundStyle(.secondary)
    }
  }
}
