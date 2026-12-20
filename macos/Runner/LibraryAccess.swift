import Foundation

/// Only the user's chosen sources and linked books need durable access.
/// Restored permissions are read-only, including when a save panel previously
/// granted write permission to a selected file.
final class LibraryAccess {
  private let files = FileManager.default
  private var active: [String: URL] = [:]
  private var saved: [String: Data]?
  private let storeURL: URL?

  init(storeURL: URL? = nil) {
    self.storeURL = storeURL
  }

  deinit {
    for url in active.values { url.stopAccessingSecurityScopedResource() }
  }

  private func support() throws -> URL {
    try files.url(
      for: .applicationSupportDirectory, in: .userDomainMask, appropriateFor: nil, create: true)
  }

  func freeBytes() throws -> Int64? {
    let capacity = try support().resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey])
    return capacity.volumeAvailableCapacityForImportantUsage
  }

  private func location() throws -> URL {
    if let storeURL = storeURL { return storeURL }
    return try support().appendingPathComponent("manashelf-bookmarks.plist")
  }

  private func bookmarks() throws -> [String: Data] {
    if let saved = saved { return saved }
    let file = try location()
    let data = files.fileExists(atPath: file.path)
      ? try PropertyListDecoder().decode([String: Data].self, from: Data(contentsOf: file))
      : [:]
    saved = data
    return data
  }

  private func save(_ data: [String: Data]) throws {
    let bytes = try PropertyListEncoder().encode(data)
    try bytes.write(to: location(), options: .atomic)
    saved = data
  }

  private func bookmark(_ url: URL) throws -> Data {
    try url.bookmarkData(
      options: [.withSecurityScope, .securityScopeAllowOnlyReadAccess],
      includingResourceValuesForKeys: nil, relativeTo: nil)
  }

  func remember(_ path: String) -> Bool {
    guard path.hasPrefix("/"), files.isReadableFile(atPath: path) else { return false }
    do {
      let url = URL(fileURLWithPath: path).standardizedFileURL
      var data = try bookmarks()
      // A new selection may replace a stale grant, even at the same path.
      data[url.path] = try bookmark(url)
      try save(data)
      return true
    } catch {
      return false
    }
  }

  func restore() throws -> [String] {
    var data = try bookmarks()
    var unavailable: [String] = []
    var updated = false
    for (path, bytes) in data {
      if active[path] != nil && files.isReadableFile(atPath: path) { continue }
      active.removeValue(forKey: path)?.stopAccessingSecurityScopedResource()
      do {
        var stale = false
        let url = try URL(
          resolvingBookmarkData: bytes, options: [.withSecurityScope, .withoutUI, .withoutMounting],
          relativeTo: nil, bookmarkDataIsStale: &stale)
        // A moved book needs explicit relinking. Keep both the original path
        // and the user's saved reading state for temporarily offline volumes.
        guard url.standardizedFileURL.path == path, url.startAccessingSecurityScopedResource() else {
          unavailable.append(path)
          continue
        }
        guard files.isReadableFile(atPath: path) else {
          url.stopAccessingSecurityScopedResource()
          unavailable.append(path)
          continue
        }
        active[path] = url
        if stale, let replacement = try? bookmark(url) {
          data[path] = replacement
          updated = true
        }
      } catch {
        unavailable.append(path)
      }
    }
    if updated { try save(data) }
    return unavailable.sorted()
  }

  func forget(_ path: String) throws {
    var data = try bookmarks()
    if data.removeValue(forKey: path) != nil { try save(data) }
    active.removeValue(forKey: path)?.stopAccessingSecurityScopedResource()
  }

  func prune(_ retained: [String]) throws {
    let data = try bookmarks()
    guard !data.isEmpty else { return }
    // Resolve ancestry lexically so disconnected drives are preserved. Avoid
    // prefix matches between siblings such as /Books and /Bookshelf.
    var keep = Set<String>()
    for path in retained where path.hasPrefix("/") {
      var current = URL(fileURLWithPath: path, isDirectory: false).standardizedFileURL.path
      while keep.insert(current).inserted && current != "/" {
        current = (current as NSString).deletingLastPathComponent
      }
    }
    let remaining = data.filter { keep.contains($0.key) }
    if remaining.count < data.count {
      try save(remaining)
      for path in data.keys where remaining[path] == nil {
        active.removeValue(forKey: path)?.stopAccessingSecurityScopedResource()
      }
    }
  }
}
