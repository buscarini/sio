import Foundation
import XCTest
import CombineSchedulers
import Sio

private struct Failure: Error, Equatable {}

class OperatorTests: XCTestCase {
	// MARK: Effects
	
	func testRunOnErrorKeepsTheError() {
		var errors: [String] = []
		
		IO<String, Int>.rejected("err").runOnError { errors.append($0) }
			.assertErr("err", scheduler: nil)
		IO<String, Int>.of(1).runOnError { errors.append($0) }
			.assert(1, scheduler: nil)
		
		XCTAssertEqual(errors, ["err"])
	}
	
	func testRunOnSuccessKeepsTheValue() {
		var values: [Int] = []
		
		IO<String, Int>.of(1).runOnSuccess { values.append($0) }
			.assert(1, scheduler: nil)
		IO<String, Int>.rejected("err").runOnSuccess { values.append($0) }
			.assertErr("err", scheduler: nil)
		
		XCTAssertEqual(values, [1])
	}
	
	func testOnErrorAndOnSuccessDo() {
		var calls: [String] = []
		let log = { (name: String) in UIO<Void>.effect { _ in calls.append(name) } }
		
		IO<String, Int>.rejected("err")
			.onError(do: log("error")).onSuccess(do: log("success"))
			.assertErr("err", scheduler: nil)
		IO<String, Int>.of(1)
			.onError(do: log("error")).onSuccess(do: log("success"))
			.assert(1, scheduler: nil)
		
		XCTAssertEqual(calls, ["error", "success"])
	}
	
	// MARK: Conditions
	
	func testWhen() {
		let double = { (value: Int) in
			IO<String, Int>.of(value).when({ $0 > 10 }, run: { .of($0 * 2) })
		}
		
		double(5).assert(5, scheduler: nil)
		double(20).assert(40, scheduler: nil)
	}
	
	func testGuard() {
		let check = { (value: Int) in
			IO<String, Int>.of(value).guard(
				{ $0 > 0 },
				else: { .rejected("invalid \($0)") },
				run: { .of("valid \($0)") }
			)
		}
		
		check(1).assert("valid 1", scheduler: nil)
		check(-1).assertErr("invalid -1", scheduler: nil)
	}
	
	func testOptionalDefault() {
		IO<String, Int>.rejected("err").optional(default: 3).assert(3, scheduler: nil)
		IO<String, Int>.of(1).optional(default: 3).assert(1, scheduler: nil)
	}
	
	func testFromOptional() {
		let effect = SIO<Int, Void, Int>.from { $0 > 0 ? $0 : nil }
		
		effect.provide(1).constError("nil").assert(1, scheduler: nil)
		effect.provide(-1).constError("nil").assertErr("nil", scheduler: nil)
	}
	
	func testIgnoreErrorsNeverFinishesOnError() {
		var values: [Int] = []
		
		IO<String, Int>.rejected("err").ignoreErrors().run { values.append($0) }
		XCTAssertEqual(values, [])
		IO<String, Int>.of(1).ignoreErrors().run { values.append($0) }
		XCTAssertEqual(values, [1])
	}
	
	func testNeverDiscardsTheResult() {
		var executed = false
		var finished = false
		
		UIO<Int>.sync { _ in
			executed = true
			return .right(1)
		}
		.never
		.fork((), { _ in finished = true }, { _ in finished = true })
		
		XCTAssert(executed)
		XCTAssertFalse(finished)
	}
	
	// MARK: Requirements
	
	func testAdapt() {
		let requirement: SIO<Int, String, Int> = IO<String, Int>.of(1).adaptR()
		requirement.provide(5).assert(1, scheduler: nil)
		
		let error: SIO<Void, String, Int> = UIO<Int>.of(2).adaptE()
		error.assert(2, scheduler: nil)
	}
	
	func testAccessM() {
		let effect: SIO<Int, String, Int> = accessM(Int.self) { r in
			r > 0 ? .of(r * 2) : .rejected("negative")
		}
		
		effect.provide(4).assert(8, scheduler: nil)
		effect.provide(-4).assertErr("negative", scheduler: nil)
	}
	
	// MARK: Main queue
	
	func testMainVariantsRunInMain() {
		let finish = expectation(description: "finish")
		finish.expectedFulfillmentCount = 2
		
		DispatchQueue.global().async {
			UIO<Bool>.syncMain { _ in .right(Thread.isMainThread) }.run { isMain in
				XCTAssert(isMain)
				finish.fulfill()
			}
			
			UIO<Int>.of(1).runMain { _ in
				XCTAssert(Thread.isMainThread)
				finish.fulfill()
			}
		}
		
		wait(for: [finish], timeout: 2)
	}
	
	func testTimeoutKeepsFastResults() {
		let scheduler = DispatchQueue.test
		
		IO<String, Int>.of(1).timeout(1, scheduler).assert(1, scheduler: scheduler)
		IO<String, Int>.of(1).timeoutTo(0, 1, scheduler).assert(1, scheduler: scheduler)
		IO<String, Int>.rejected("err").timeoutTo(0, 1, scheduler)
			.assertErr("err", scheduler: scheduler)
	}
	
	// MARK: Swift concurrency
	
	func testTryAwait() async throws {
		let value = try await IO<any Error, Int>.tryAwait { 1 }.await
		XCTAssertEqual(value, 1)
		
		do {
			_ = try await IO<any Error, Int>.tryAwait { throw Failure() }.await
			XCTFail("Should throw")
		} catch {
			XCTAssertEqual(error as? Failure, Failure())
		}
	}
	
	func testTryAwaitDoesntStartAfterCancel() {
		let started = expectation(description: "started")
		started.isInverted = true
		let task = IO<any Error, Void>.tryAwait { started.fulfill() }
		
		task.cancel()
		task.runForget()
		
		wait(for: [started], timeout: 0.1)
	}
	
	func testTaskReturnsResults() async throws {
		let value = try await IO<Failure, Int>.of(1).task
		XCTAssertEqual(value, 1)
		let other = try await IO<Failure, Int>.of(2).nonCancellableTask
		XCTAssertEqual(other, 2)
		
		do {
			_ = try await IO<Failure, Int>.rejected(Failure()).task
			XCTFail("Should throw")
		} catch {
			XCTAssertEqual(error as? Failure, Failure())
		}
	}
	
	func testCancellingSwiftTaskCancelsTheEffect() async {
		let started = expectation(description: "started")
		let cancelled = expectation(description: "cancelled")
		let effect = IO<Failure, Int>({ _, _, _ in started.fulfill() }, cancel: { cancelled.fulfill() })
		
		let task = _Concurrency.Task { try await effect.task }
		await fulfillment(of: [started], timeout: 2)
		task.cancel()
		await fulfillment(of: [cancelled], timeout: 2)
		
		let result = await task.result
		XCTAssertThrowsError(try result.get()) { XCTAssert($0 is CancellationError) }
	}
	
	// MARK: Other
	
	/// Only the required methods, to test the default `update`.
	private final class PlainRef: AnyRef {
		private var state = 1
		func value() async -> Int { state }
		func modify(_ newState: Int) async { state = newState }
	}
	
	func testDefaultRefUpdate() async {
		let ref = PlainRef()
		
		let old = await ref.update { (state: inout Int) -> String in
			defer { state += 1 }
			return "\(state)"
		}
		let value = await ref.value()
		
		XCTAssertEqual(old, "1")
		XCTAssertEqual(value, 2)
	}
	
	func testApplyToObjectReturnsIt() {
		final class Object { var value = 0 }
		let object = Object()
		let set: (Object) -> Void = { $0.value += 1 }
		
		let piped: Object = object |> set
		let applied: Object = set <| object
		
		XCTAssert(piped === object && applied === object)
		XCTAssertEqual(object.value, 2)
	}
	
	func testSeconds() {
		let seconds: Seconds<Double> = 1.5
		
		XCTAssertEqual(seconds.map { Int($0 * 1000) }, 1500)
		XCTAssertEqual(zip(seconds, 2, with: +), 3.5)
	}
	
	func testIsOptional() {
		var value: Int? = 1
		XCTAssertEqual(value.some, 1)
		value.some = nil
		XCTAssertNil(value)
	}
	
	func testEitherConst() {
		XCTAssertEqual(Either<String, Int>.right(1).const("a"), .right("a"))
		XCTAssertEqual(Either<String, Int>.left("err").const("a"), .left("err"))
	}
}
