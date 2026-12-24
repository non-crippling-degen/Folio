// SPDX-License-Identifier: GPL-3.0-or-later
import AppKit
import Combine

/// A library folder with what the last scan found out about it.
struct FolderState: Identifiable, Equatable {
  var record: FolderRecord
  var available = true
  var games = 0
  var id: UUID { record.id }
}

/// The game library: the folders the user added, what is in them, and the
/// library window's state. Main thread. Scanning runs in the background at
/// low priority and never touches a running game.
final class Library: ObservableObject {
  @Published private(set) var games = [Game]()
  @Published private(set) var results = [Game]()
  @Published private(set) var folders = [FolderState]()
  @Published private(set) var scanning = false
  @Published var selected: Game?
  @Published var detail: Game?
  @Published var failure: String?
  /// Bumped when a cover changes, so cover views reload.
  @Published var revision = 0
  @Published var query = "" { didSet { filter() } }
  @Published var reverse = prefs.bool(forKey: "reverse") {
    didSet {
      prefs.set(reverse, forKey: "reverse")
      filter()
    }
  }
  @Published var layout = Layout(rawValue: prefs.string(forKey: "layout") ?? "") ?? .stacked {
    didSet {
      prefs.set(layout.rawValue, forKey: "layout")
      app.play.layoutChanged()
    }
  }
  @Published var onboarded = prefs.bool(forKey: "onboarded") {
    didSet { prefs.set(onboarded, forKey: "onboarded") }
  }

  private let url: URL
  private var file: LibraryFile
  private var rescan = false
  private var lastScan = Date.distantPast
  private var observers = [NSObjectProtocol]()

  init(url: URL = Paths.library) {
    self.url = url
    file = LibraryFile.load(url)
    folders = file.folders.map { FolderState(record: $0) }
    // Drives coming and going change what is available.
    let workspace = NSWorkspace.shared.notificationCenter
    for name in [
      NSWorkspace.didMountNotification, NSWorkspace.didUnmountNotification,
      NSWorkspace.didRenameVolumeNotification,
    ] {
      observers.append(
        workspace.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
          self?.reload()
        })
    }
  }

  var unavailableFolders: [FolderState] { folders.filter { !$0.available } }

  // MARK: Folders

  func add() {
    let panel = NSOpenPanel()
    panel.canChooseDirectories = true
    panel.canChooseFiles = false
    panel.allowsMultipleSelection = true
    panel.prompt = "Add Folder"
    panel.message = "Choose folders that contain Nintendo DS or 3DS games."
    if panel.runModal() == .OK { add(panel.urls) }
  }

  func add(_ urls: [URL]) {
    for url in urls where !file.folders.contains(where: { $0.path == url.path }) {
      file.folders.append(FolderRecord(path: url.path, bookmark: try? url.bookmarkData()))
    }
    foldersChanged()
  }
  func remove(_ folder: FolderState) {
    file.folders.removeAll { $0.id == folder.id }
    foldersChanged()
  }
  func setRecursive(_ folder: FolderState, _ recursive: Bool) {
    guard let index = file.folders.firstIndex(where: { $0.id == folder.id }) else { return }
    file.folders[index].recursive = recursive
    foldersChanged()
  }
  private func foldersChanged() {
    file.save(url)
    folders = file.folders.map { record in
      folders.first { $0.id == record.id }.map {
        FolderState(record: record, available: $0.available, games: $0.games)
      } ?? FolderState(record: record)
    }
    reload()
  }

  // MARK: Scanning

  /// Rescans when Folio comes to the front, but not on every click.
  func reloadIfStale() { if Date().timeIntervalSince(lastScan) > 10 { reload() } }

  func reload() {
    if scanning {
      rescan = true
      return
    }
    scanning = true
    let snapshot = file
    let adoptCovers = url == Paths.library
    Task.detached(priority: .utility) { [weak self] in
      var scanned = snapshot
      var found = [FoundFile]()
      var states = [FolderState]()
      for index in scanned.folders.indices {
        let before = scanned.folders[index].path
        let folder = Self.resolve(&scanned.folders[index])
        if before != folder.path {
          // The folder was renamed or moved. Its games moved with it.
          for g in scanned.games.indices where scanned.games[g].path.hasPrefix(before + "/") {
            scanned.games[g].path = folder.path + scanned.games[g].path.dropFirst(before.count)
          }
        }
        let list = Scanner.games(in: folder, recursive: scanned.folders[index].recursive)
        found += list ?? []
        states.append(
          FolderState(
            record: scanned.folders[index], available: list != nil, games: list?.count ?? 0))
      }
      let result = Scanner.reconcile(
        records: scanned.games, found: found, fingerprint: Scanner.fingerprint)
      scanned.games = result.records
      if adoptCovers, Covers.hasLegacyFiles {
        for record in scanned.games { Covers.adoptLegacy(path: record.path, id: record.id) }
      }
      let (final, present, folders) = (scanned, result.present, states)
      DispatchQueue.main.async {
        self?.finish(snapshot: snapshot, scanned: final, present, folders)
      }
    }
  }

  /// Follows a folder that was renamed or moved, and reports where it is now.
  private static func resolve(_ folder: inout FolderRecord) -> URL {
    var stale = false
    if let bookmark = folder.bookmark,
      let url = try? URL(
        resolvingBookmarkData: bookmark, options: [.withoutUI, .withoutMounting],
        bookmarkDataIsStale: &stale)
    {
      folder.path = url.path
      if stale { folder.bookmark = try? url.bookmarkData() }
      return url
    }
    let url = URL(fileURLWithPath: folder.path, isDirectory: true)
    if folder.bookmark == nil { folder.bookmark = try? url.bookmarkData() }
    return url
  }

  private func finish(
    snapshot: LibraryFile, scanned: LibraryFile, _ present: Set<String>, _ states: [FolderState]
  ) {
    scanning = false
    lastScan = Date()
    // Folders changed while scanning: the result is for a different library.
    guard file.folders == snapshot.folders else {
      rescan = false
      reload()
      return
    }
    // Keep edits the user made while the scan ran.
    var merged = scanned
    let current = Dictionary(uniqueKeysWithValues: file.games.map { ($0.id, $0) })
    for index in merged.games.indices {
      if let mine = current[merged.games[index].id] {
        merged.games[index].title = mine.title
        merged.games[index].artChecked = mine.artChecked
      }
    }
    if merged != file {
      file = merged
      file.save(url)
    }
    if folders != states { folders = states }
    publish(present)
    if rescan {
      rescan = false
      reload()
    }
  }

  private var present = Set<String>()
  private func publish(_ present: Set<String>? = nil) {
    if let present { self.present = present }
    let list = file.games.filter { self.present.contains($0.id) }.compactMap { record -> Game? in
      let url = URL(fileURLWithPath: record.path)
      guard let system = System.of(url) else { return nil }
      return Game(
        id: record.id, url: url, system: system,
        title: record.title ?? url.deletingPathExtension().lastPathComponent)
    }.sorted { $0.title.localizedStandardCompare($1.title) == .orderedAscending }
    // Titles are not part of a game's identity, so compare them explicitly.
    if list.map(\.id) != games.map(\.id) || list.map(\.title) != games.map(\.title)
      || list.map(\.url) != games.map(\.url)
    {
      games = list
    }
    filter()
  }

  private func filter() {
    var list = query.isEmpty ? games : games.filter { $0.title.localizedCaseInsensitiveContains(query) }
    if reverse { list.reverse() }
    results = list
    let wanted = selected?.id ?? prefs.string(forKey: "selectedGame")
    selected = list.first { $0.id == wanted } ?? list.first
    if let detail { self.detail = games.first { $0.id == detail.id } }
  }

  /// Columns of the grid at a given window width, for arrow-key navigation.
  func columns(width: CGFloat) -> Int {
    if prefs.bool(forKey: "list") { return 1 }
    return max(1, Int((width - 34) / (prefs.double(forKey: "tile") + 18)))
  }
  func move(by delta: Int) {
    guard let selected, let index = results.firstIndex(of: selected) else { return }
    self.selected = results[max(0, min(results.count - 1, index + delta))]
  }

  // MARK: Editing

  func rename(_ game: Game) {
    let alert = NSAlert()
    alert.messageText = "Rename game"
    alert.informativeText = "Only the title shown in Folio changes. The file keeps its name."
    let field = NSTextField(frame: NSRect(x: 0, y: 0, width: 350, height: 26))
    field.stringValue = game.title
    alert.accessoryView = field
    alert.window.initialFirstResponder = field
    alert.addButton(withTitle: "Save")
    alert.addButton(withTitle: "Cancel")
    guard alert.runModal() == .alertFirstButtonReturn,
      let index = file.games.firstIndex(where: { $0.id == game.id })
    else { return }
    let title = field.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
    file.games[index].title = title.isEmpty || title == game.base ? nil : title
    file.save(url)
    publish()
  }

  func setCover(_ source: URL, for game: Game) {
    do {
      try Covers.setCustom(source, for: game)
      revision += 1
    } catch { failure = error.localizedDescription }
  }
  func chooseCover(for game: Game) {
    let panel = NSOpenPanel()
    panel.allowedContentTypes = [.image]
    if panel.runModal() == .OK, let url = panel.url { setCover(url, for: game) }
  }
  func removeCover(for game: Game) {
    Covers.removeCustom(for: game)
    revision += 1
  }

  /// Whether to look for box art online now. Lookups that found nothing are
  /// not repeated for two weeks.
  func shouldFetchArt(for game: Game) -> Bool {
    guard prefs.bool(forKey: "boxArt"),
      let record = file.games.first(where: { $0.id == game.id })
    else { return false }
    return record.artChecked.map { Date().timeIntervalSince1970 - $0 > 14 * 86400 } ?? true
  }
  func artNotFound(for game: Game) {
    guard let index = file.games.firstIndex(where: { $0.id == game.id }) else { return }
    file.games[index].artChecked = Date().timeIntervalSince1970
    file.save(url)
  }
}
