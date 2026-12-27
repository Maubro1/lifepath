import XCTest
@testable import Core

final class BackupsTests: XCTestCase {
    private let zone = TimeZone(identifier: "Europe/Amsterdam")!, now = Date(timeIntervalSince1970: 1_798_000_020)   // on a whole minute
    private func ago(_ days: Double) -> Date { now.addingTimeInterval(-days * 86_400) }

    func testNamesRoundTrip() {
        for automatic in [true, false] {
            let n = Backups.Name(date: now, automatic: automatic)
            XCTAssertEqual(Backups.parse(Backups.file(n, zone: zone), zone: zone), n)
        }
        XCTAssertNotNil(Backups.parse("LifePath-backup-2026-11-24-2232.lifepath", zone: zone))   // made by earlier versions
    }

    func testOtherFilesAreLeftAlone() {
        for f in ["photo.jpg", "LifePath-0.9.66.ipa", "LifePath-backup-.lifepath", "LifePath-backup-2026-13-40-9999.lifepath", ".DS_Store", "",
                  "LifePath-backup-2026-11-24-2232 2.lifepath", "LifePath-backup-2026-11-24-2232.lifepath.zip", "-auto.lifepath"] {
            XCTAssertNil(Backups.parse(f, zone: zone), f)
            XCTAssertNil(Backups.untrash(Backups.trashed(f, at: now), zone: zone), f)
        }
        XCTAssertNil(Backups.untrash("LifePath-backup-2026-11-24-2232.lifepath", zone: zone))
    }

    func testDue() {
        XCTAssertTrue(Backups.due(last: nil, days: 7, now: now))
        XCTAssertFalse(Backups.due(last: ago(0), days: 7, now: now))
        XCTAssertFalse(Backups.due(last: ago(6.9), days: 7, now: now))
        XCTAssertTrue(Backups.due(last: ago(6.97), days: 7, now: now))
        XCTAssertTrue(Backups.due(last: ago(400), days: 7, now: now))
        XCTAssertFalse(Backups.due(last: ago(-0.5), days: 7, now: now))
        XCTAssertTrue(Backups.due(last: ago(-30), days: 7, now: now))   // the clock was ahead when it was made
    }

    func testSurplusNeverHoldsABackupMadeByHand() {
        let names = (0..<10).map { Backups.Name(date: ago(Double($0)), automatic: $0 % 2 == 0) }.shuffled()
        XCTAssertEqual(Backups.surplus(names, keep: 3).map(\.date), [ago(6), ago(8)])
        XCTAssertEqual(Backups.surplus(names, keep: 5), [])
        XCTAssertEqual(Backups.surplus(names, keep: 0), [])
    }

    func testTrash() throws {
        let file = Backups.file(Backups.Name(date: ago(9), automatic: true), zone: zone)
        let back = try XCTUnwrap(Backups.untrash(Backups.trashed(file, at: now), zone: zone))
        XCTAssertEqual(back.file, file); XCTAssertEqual(back.deleted, now)
        XCTAssertEqual(Backups.left(deleted: ago(0.25), days: 1, now: now), 0.75 * 86_400)
        XCTAssertEqual(Backups.left(deleted: ago(1), days: 1, now: now), 0)
        XCTAssertEqual(Backups.left(deleted: ago(50), days: 30, now: now), 0)
        XCTAssertEqual(Backups.left(deleted: ago(-5), days: 1, now: now), 86_400)
        XCTAssertNil(Backups.left(deleted: ago(500), days: 0, now: now))
    }
}
