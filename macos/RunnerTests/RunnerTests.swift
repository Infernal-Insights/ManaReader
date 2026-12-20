import Foundation
import XCTest

@testable import Runner

final class RunnerTests: XCTestCase {
  // Invalid bookmark bytes exercise the disconnected-volume path without
  // requiring picker access or touching real source files on the test machine.
  func testPruneRetainsSourcesAndAncestorsOnly() throws {
    let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: file) }
    let paths = ["/Volumes/Books", "/Volumes/Bookshelf", "/Volumes/Book", "/Volumes/Comics/1.cbz"]
    let grants = Dictionary(uniqueKeysWithValues: paths.map { ($0, Data([0])) })
    try PropertyListEncoder().encode(grants).write(to: file)
    let access = LibraryAccess(storeURL: file)

    try access.prune(["/Volumes/Books/Series/1.cbz", "/Volumes/Comics/1.cbz"])
    XCTAssertEqual(try access.restore(), ["/Volumes/Books", "/Volumes/Comics/1.cbz"])
    try access.forget("/Volumes/Comics/1.cbz")
    XCTAssertEqual(try LibraryAccess(storeURL: file).restore(), ["/Volumes/Books"])
    try access.prune([])
    XCTAssertEqual(try access.restore(), [])
  }

  func testRefusesRelativePaths() {
    XCTAssertFalse(LibraryAccess().remember("../other"))
  }
}
