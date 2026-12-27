import XCTest
@testable import OrkestroCore
@testable import OrkestroNet

/// One large file moved by several connections: how it is shared out (SplitPlan).
final class SplitPlanTests: XCTestCase {
    private let mb: Int64 = 1024 * 1024

    /// Move a part to its end in steps; returns the bytes moved.
    @discardableResult
    private func finish(_ plan: SplitPlan, _ part: SplitPlan.Part) throws -> Int64 {
        var n: Int64 = 0
        while true {
            let c = try plan.claim(part, 256 * 1024)
            if c == 0 { return n }
            plan.moved(part, c)
            n += Int64(c)
        }
    }

    func testOneConnectionDoesItAll() throws {
        let plan = SplitPlan(size: 10 * mb + 5, tail: 256 * 1024)
        XCTAssertTrue(plan.join())
        let a = try XCTUnwrap(plan.next())
        XCTAssertEqual(a.pos, 0)
        XCTAssertEqual(try finish(plan, a), 10 * mb + 5 - 256 * 1024)
        let end = try XCTUnwrap(plan.next())
        XCTAssertEqual(try finish(plan, end), 256 * 1024)
        XCTAssertNil(plan.next())
        plan.leave(nil, nil)
        XCTAssertNoThrow(try plan.waitAll())
        XCTAssertEqual(plan.left, 0)
        XCTAssertFalse(plan.join())
    }

    func testAnotherTakesHalfOfWhatIsAhead() throws {
        let plan = SplitPlan(size: 16 * mb)
        XCTAssertTrue(plan.join())
        XCTAssertTrue(plan.join())
        let a = try XCTUnwrap(plan.next())
        XCTAssertEqual(try plan.claim(a, Int(mb)), Int(mb))
        let b = try XCTUnwrap(plan.next())
        // Half of the 15 MB that are not being moved yet.
        XCTAssertEqual(b.pos, mb + 15 * mb / 2)
        plan.moved(a, Int(mb))
        XCTAssertEqual(try finish(plan, a), 15 * mb / 2)
        XCTAssertEqual(plan.whole, b.start)
        // The first one is done: it takes half of the other's.
        let c = try XCTUnwrap(plan.next())
        XCTAssertGreaterThan(c.pos, b.pos)
        XCTAssertEqual(try finish(plan, b) + finish(plan, c), 15 * mb / 2)
        XCTAssertNil(plan.next())
        XCTAssertEqual(plan.mostWorkers, 2)
    }

    func testALostConnectionLeavesItsPartToTheOthers() throws {
        let plan = SplitPlan(size: 8 * mb, tail: 1000)
        XCTAssertTrue(plan.join())
        XCTAssertTrue(plan.join())
        let a = try XCTUnwrap(plan.next())
        let b = try XCTUnwrap(plan.next())
        XCTAssertEqual(try plan.claim(a, 4096), 4096)
        plan.moved(a, 1000)
        plan.leave(a, FilesError.lost)
        try finish(plan, b)
        // Everything but the start is there: the file is whole up to where the first one came.
        XCTAssertEqual(plan.whole, 1000)
        let again = try XCTUnwrap(plan.next())
        XCTAssertEqual(again.pos, 1000)
        try finish(plan, again)
        // The end only now.
        let end = try XCTUnwrap(plan.next())
        XCTAssertEqual(end.start, 8 * mb - 1000)
        try finish(plan, end)
        XCTAssertNil(plan.next())
        plan.leave(nil, nil)
        XCTAssertNoThrow(try plan.waitAll())
    }

    func testErrorsEndTheTransfer() throws {
        // The last connection is lost.
        let plan = SplitPlan(size: 8 * mb)
        XCTAssertTrue(plan.join())
        plan.leave(plan.next(), FilesError.lost)
        XCTAssertThrowsError(try plan.waitAll()) { XCTAssertEqual($0 as? FilesError, .lost) }
        XCTAssertFalse(plan.join())
        // No space on one: the others stop too.
        let full = SplitPlan(size: 8 * mb)
        XCTAssertTrue(full.join())
        XCTAssertTrue(full.join())
        let a = try XCTUnwrap(full.next())
        full.leave(full.next(), FilesError.noSpace)
        XCTAssertThrowsError(try full.claim(a, 10)) { XCTAssertEqual($0 as? FilesError, .noSpace) }
        XCTAssertNil(full.next())
    }

    /// Many threads, some of which are lost on the way: every byte is moved exactly once.
    func testManyAtOnce() throws {
        for round in 0..<20 {
            let size = 24 * mb + Int64(round)
            let plan = SplitPlan(size: size, tail: 256 * 1024)
            let moved = Locked<[(Int64, Int64)]>([])
            let group = DispatchGroup()
            // All of them before the first begins: it may be done before the next one comes.
            for _ in 0..<4 { XCTAssertTrue(plan.join()) }
            for w in 0..<4 {
                DispatchQueue.global().async(group: group) {
                    var steps = 0
                    while let part = plan.next() {
                        while let n = try? plan.claim(part, 64 * 1024), n > 0 {
                            steps += 1
                            if w > 0 && steps == 20 * w {
                                plan.leave(part, FilesError.lost)
                                return
                            }
                            let at = part.pos
                            moved.mutate { $0.append((at, Int64(n))) }
                            plan.moved(part, n)
                        }
                    }
                    plan.leave(nil, nil)
                }
            }
            XCTAssertNoThrow(try plan.waitAll())
            group.wait()
            var at: Int64 = 0
            for (from, n) in moved.value.sorted(by: { $0.0 < $1.0 }) {
                XCTAssertEqual(from, at)
                at = from + n
            }
            XCTAssertEqual(at, size)
            XCTAssertEqual(moved.value.last?.0, size - 64 * 1024)
        }
    }

    func testStepsGetShorterTowardsTheEnd() throws {
        let plan = SplitPlan(size: 4 * mb)
        XCTAssertTrue(plan.join())
        let a = try XCTUnwrap(plan.next())
        XCTAssertEqual(try plan.claim(a, 256 * 1024), 256 * 1024)
        plan.moved(a, 256 * 1024)
        while plan.left > mb { plan.moved(a, try plan.claim(a, 256 * 1024)) }
        XCTAssertEqual(try plan.claim(a, 256 * 1024), 64 * 1024)
        // Another one still finds work in the last megabyte.
        XCTAssertTrue(plan.join())
        XCTAssertGreaterThan(try XCTUnwrap(plan.next()).pos, a.pos)
    }
}
