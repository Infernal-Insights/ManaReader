import Flutter
import UIKit
import XCTest

class RunnerTests: XCTestCase {
  func testOfflineShelfIsExcludedFromBackup() throws {
    let support = try FileManager.default.url(
      for: .applicationSupportDirectory,
      in: .userDomainMask,
      appropriateFor: nil,
      create: false
    )
    let shelf = support.appendingPathComponent("shelf", isDirectory: true)
    let values = try shelf.resourceValues(forKeys: [.isExcludedFromBackupKey])
    XCTAssertEqual(values.isExcludedFromBackup, true)
  }
}
