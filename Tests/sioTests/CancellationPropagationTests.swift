import Foundation
import XCTest
import Combine
import CombineSchedulers
import Sio

/// Thread safe counter, the effects under test may run in any queue.
private final class Counter {
	private let lock = NSLock()
	private var _value = 0
	
	var value: Int {
		lock.lock()
		defer { lock.unlock() }
		return _value
	}
	
	func increment() {
		lock.lock()
		defer { lock.unlock() }
		_value += 1
	}
}

class CancellationPropagationTests: XCTestCase {
	/// An effect that never finishes and counts how many times it's cancelled.
	private func pending<E>(_ cancelled: Counter) -> IO<E, Int> {
		IO<E, Int>({ _, _, _ in }, cancel: cancelled.increment)
	}
	
	// MARK: biFlatMap
	
	func testCancelReachesSecondStageAfterAsync() {
		let cancelled = Counter()
		let task = UIO<Int>({ _, _, resolve in resolve(1) })
			.flatMap { _ in self.pending(cancelled) }
		
		task.runForget()
		task.cancel()
		
		XCTAssertEqual(cancelled.value, 1)
	}
	
	func testCancelReachesSecondStageAfterSync() {
		let cancelled = Counter()
		let task = UIO<Int>.sync { _ in .right(1) }
			.flatMap { _ in self.pending(cancelled) }
		
		task.runForget()
		task.cancel()
		
		XCTAssertEqual(cancelled.value, 1)
	}
	
	func testCancelReachesErrorStage() {
		let cancelled = Counter()
		let task: UIO<Int> = IO<String, Int>.sync { _ in .left("err") }
			.flatMapError { _ in self.pending(cancelled) }
		
		task.runForget()
		task.cancel()
		
		XCTAssertEqual(cancelled.value, 1)
	}
	
	func testCancelReachesDeepStage() {
		let cancelled = Counter()
		let sync = UIO<Int>.sync { _ in .right(1) }
		let task = sync
			.flatMap { _ in sync }
			.flatMap { _ in sync.flatMap { _ in self.pending(cancelled) } }
			.map { $0 + 1 }
		
		task.runForget()
		task.cancel()
		
		XCTAssertEqual(cancelled.value, 1)
	}
	
	func testCancelReachesEveryConcurrentFork() {
		let cancelled = Counter()
		let task = UIO<Int>.sync { _ in .right(1) }
			.flatMap { _ in self.pending(cancelled) }
		
		task.runForget()
		task.runForget()
		task.cancel()
		
		XCTAssertEqual(cancelled.value, 2)
	}
	
	func testCancelFromContinuationCancelsNextStage() {
		let started = Counter()
		var task: UIO<Int>?
		task = UIO<Int>.sync { _ in .right(1) }
			.flatMap { _ in
				task?.cancel()
				return UIO<Int>.sync { _ in
					started.increment()
					return .right(2)
				}
			}
		
		task?.run { _ in XCTFail("Cancelled") }
		
		XCTAssertEqual(started.value, 0)
	}
	
	func testCancelTwiceRunsHandlersOnce() {
		let cancelled = Counter()
		let task = pending(cancelled) as UIO<Int>
		
		task.runForget()
		task.cancel()
		task.cancel()
		
		XCTAssertEqual(cancelled.value, 1)
	}
	
	func testConcurrentCancelStress() {
		let queue = DispatchQueue(label: "stress", attributes: .concurrent)
		let group = DispatchGroup()
		
		for _ in 0..<500 {
			let task = UIO<Int>.sync { _ in .right(1) }
				.scheduleOn(queue)
				.flatMap { UIO<Int>.of($0).scheduleOn(queue) }
				.flatMap { UIO<Int>.of($0).scheduleOn(queue) }
			
			queue.async(group: group) { task.runForget() }
			queue.async(group: group) { task.cancel() }
		}
		
		XCTAssertEqual(group.wait(timeout: .now() + 10), .success)
	}
	
	func testLongSequenceCancelsFromBackgroundThread() {
		let cancelled = Counter()
		let reached = expectation(description: "reached")
		let done = expectation(description: "done")
		let queue = DispatchQueue(label: "sequence")
		
		let task = Array(1...2000).forEach { item -> UIO<Int> in
			item < 2000
				? UIO<Int>.of(item).scheduleOn(queue)
				: UIO<Int>({ _, _, _ in reached.fulfill() }, cancel: cancelled.increment)
		}
		
		task.runForget()
		wait(for: [reached], timeout: 10)
		
		DispatchQueue.global().async {
			task.cancel()
			done.fulfill()
		}
		wait(for: [done], timeout: 5)
		
		XCTAssertEqual(cancelled.value, 1)
	}
	
	func testLongSequencesDontOverflowBackgroundStack() {
		let finish = expectation(description: "finish")
		finish.expectedFulfillmentCount = 2
		let queue = DispatchQueue(label: "sequence")
		let values = Array(1...5000)
		
		let sync = values.forEach { item in UIO<Int>.sync { _ in .right(item) } }
		let async = values.forEach { UIO<Int>.of($0).scheduleOn(queue) }
		
		DispatchQueue.global().async {
			[sync, async].forEach { task in
				task.run { result in
					XCTAssertEqual(result, values)
					finish.fulfill()
				}
			}
		}
		
		wait(for: [finish], timeout: 20)
	}
	
	func testSequenceKeepsTheQueueOfEachStep() {
		let finish = expectation(description: "finish")
		let key = DispatchSpecificKey<Bool>()
		let queue = DispatchQueue(label: "sequence")
		queue.setSpecific(key: key, value: true)
		
		Array(1...200)
			.foldM(0) { acc, item -> UIO<Int> in
				XCTAssert(item == 1 || DispatchQueue.getSpecific(key: key) == true)
				return UIO<Int>.of(acc + item).scheduleOn(queue)
			}
			.run { result in
				XCTAssertEqual(result, 20100)
				XCTAssertEqual(DispatchQueue.getSpecific(key: key), true)
				finish.fulfill()
			}
		
		wait(for: [finish], timeout: 5)
	}
	
	func testTraverseFailureCancelsOnlyUnfinished() {
		let finished = Counter()
		let cancelled = Counter()
		let failed = Counter()
		var fail: ((String) -> Void)?
		
		let tasks: [IO<String, Int>] = [
			IO<String, Int>({ _, _, resolve in resolve(1) }, cancel: finished.increment),
			IO<String, Int>({ _, reject, _ in fail = reject }),
			pending(cancelled)
		]
		
		tasks.traverse(DispatchQueue.immediate) { $0 }.fork({ e in
			XCTAssertEqual(e, "err")
			failed.increment()
		}, { _ in XCTFail("Should fail") })
		fail?("err")
		
		XCTAssertEqual(finished.value, 0)
		XCTAssertEqual(cancelled.value, 1)
		XCTAssertEqual(failed.value, 1)
	}
	
	func testTraverseCancelReachesEveryTask() {
		let cancelled = Counter()
		let task = [1, 2, 3].traverse(DispatchQueue.immediate) { _ -> UIO<Int> in
			self.pending(cancelled)
		}
		
		task.runForget()
		task.cancel()
		
		XCTAssertEqual(cancelled.value, 3)
	}
	
	func testTraverseKeepsOrderAndOptionals() {
		let tasks = Array(0..<50)
		let result = expectation(description: "result")
		
		tasks.traverse(DispatchQueue.immediate) { item -> UIO<Int?> in
			UIO<Int?>({ _, _, resolve in
				DispatchQueue.global().async { resolve(item % 2 == 0 ? item : nil) }
			})
		}
		.run { values in
			XCTAssertEqual(values, tasks.map { $0 % 2 == 0 ? $0 : nil })
			result.fulfill()
		}
		
		wait(for: [result], timeout: 5)
	}
	
	func testSequenceCanBeForkedSeveralTimes() {
		let task = [1, 2, 3].forEach { item in UIO<Int>.sync { _ in .right(item) } }
		
		task.assert([1, 2, 3], scheduler: nil)
		task.assert([1, 2, 3], scheduler: nil)
	}
	
	// MARK: Scheduler and handlers are kept when chaining
	
	func testSchedulerIsKeptWhenMappingValue() {
		let scheduler = DispatchQueue.test
		let result = Counter()
		
		UIO<Int>.of(1)
			.scheduleOn(scheduler.eraseToAnyScheduler())
			.map { $0 + 1 }
			.run { _ in result.increment() }
		
		XCTAssertEqual(result.value, 0)
		scheduler.advance()
		XCTAssertEqual(result.value, 1)
	}
	
	func testSchedulerIsKeptWhenMappingFlatMap() {
		let scheduler = DispatchQueue.test
		let result = Counter()
		
		UIO<Int>.sync { _ in .right(1) }
			.flatMap { value in UIO<Int>.sync { _ in .right(value) } }
			.scheduleOn(scheduler.eraseToAnyScheduler())
			.map { $0 + 1 }
			.run { _ in result.increment() }
		
		XCTAssertEqual(result.value, 0)
		scheduler.advance()
		XCTAssertEqual(result.value, 1)
	}
	
	func testDelayIsAppliedOnceWhenChaining() {
		let scheduler = DispatchQueue.test
		let result = Counter()
		
		let source = UIO<Int>({ _, _, resolve in resolve(1) })
			.scheduleOn(scheduler.eraseToAnyScheduler())
		source.delay = 1
		
		source.map { $0 + 1 }.run { _ in result.increment() }
		
		scheduler.advance(by: .seconds(1))
		XCTAssertEqual(result.value, 1)
	}
	
	func testOnCancelIsKeptWhenChaining() {
		let cancelled = Counter()
		let sync = UIO<Int>.sync { _ in .right(1) }
		let source = sync.flatMap { _ in sync }
		source.onCancel = cancelled.increment
		
		source.map { $0 + 1 }.cancel()
		
		XCTAssertEqual(cancelled.value, 1)
	}
	
	// MARK: Operators
	
	func testForkOnPropagatesCancel() {
		let cancelled = Counter()
		let task = (pending(cancelled) as UIO<Int>).forkOn(.main)
		
		task.runForget()
		task.cancel()
		
		XCTAssertEqual(cancelled.value, 1)
	}
	
	func testIgnoreErrorsPropagatesCancel() {
		let cancelled = Counter()
		let task = (pending(cancelled) as IO<String, Int>).ignoreErrors()
		
		task.runForget()
		task.cancel()
		
		XCTAssertEqual(cancelled.value, 1)
	}
	
	func testFuturePropagatesCancelToSecondStage() {
		let cancelled = Counter()
		let cancellable = IO<SIOError, Int>.sync { _ in .right(1) }
			.flatMap { _ in self.pending(cancelled) }
			.future
			.sink(receiveCompletion: { _ in }, receiveValue: { _ in })
		
		cancellable.cancel()
		
		XCTAssertEqual(cancelled.value, 1)
	}
	
	func testAwaitCancelsTask() {
		let started = expectation(description: "started")
		let cancelled = expectation(description: "cancelled")
		
		let task = UIO<Void>.await {
			await withTaskCancellationHandler {
				started.fulfill()
				try? await _Concurrency.Task.sleep(nanoseconds: 5_000_000_000)
			} onCancel: {
				cancelled.fulfill()
			}
		}
		
		task.runForget()
		wait(for: [started], timeout: 2)
		task.cancel()
		wait(for: [cancelled], timeout: 2)
	}
	
	func testRaceResolvesOnce() {
		for _ in 0..<2000 {
			let finish = expectation(description: "finish")
			finish.assertForOverFulfill = true
			
			let side = { (value: Int) in
				UIO<Int> { _, _, resolve in
					DispatchQueue.global().async { resolve(value) }
				}
			}
			
			race(side(1), side(2)).run { _ in finish.fulfill() }
			wait(for: [finish], timeout: 2)
		}
	}
	
	func testRaceFailsWhenOtherSideIsCancelled() {
		let scheduler = DispatchQueue.test
		let finish = expectation(description: "finish")
		let left = IO<String, Int>.of(1).delay(1, scheduler)
		let right = IO<String, Int>.rejected("err").delay(1, scheduler)
		
		race(left, right).fork({ e in
			XCTAssertEqual(e, "err")
			finish.fulfill()
		}, { _ in XCTFail("Should fail") })
		left.cancel()
		scheduler.advance(by: .seconds(1))
		
		wait(for: [finish], timeout: 1)
	}
	
	// MARK: Release
	
	func testReleaseRunsOnceWhenCancelledAfterCompletion() {
		let released = Counter()
		let task = UIO<Int>.sync { _ in .right(1) }
			.onTermination(.effect { _ in released.increment() })
		
		task.runForget()
		task.cancel()
		
		XCTAssertEqual(released.value, 1)
	}
	
	func testReleaseRunsOnceWhenLaterStageIsCancelled() {
		let released = Counter()
		let cancelled = Counter()
		let task = UIO<Int>.sync { _ in .right(1) }
			.onTermination(.effect { _ in released.increment() })
			.flatMap { _ in self.pending(cancelled) }
		
		task.runForget()
		task.cancel()
		
		XCTAssertEqual(released.value, 1)
		XCTAssertEqual(cancelled.value, 1)
	}
	
	func testReleaseInProgressIsNotCancelled() {
		let scheduler = DispatchQueue.test
		let released = Counter()
		let release = UIO<Void>.effect { _ in released.increment() }
			.scheduleOn(scheduler.eraseToAnyScheduler())
		let task = UIO<Int>.sync { _ in .right(1) }.onTermination(release)
		
		task.runForget()
		task.cancel()
		scheduler.advance()
		
		XCTAssertEqual(released.value, 1)
	}
	
	func testBracketReleasesOnCancel() {
		let released = Counter()
		let cancelled = Counter()
		let task = UIO<Int>.sync { _ in .right(1) }.bracket({ _ in
			.effect { _ in released.increment() }
		}, { _ in
			self.pending(cancelled)
		})
		
		task.runForget()
		task.cancel()
		
		XCTAssertEqual(cancelled.value, 1)
		XCTAssertEqual(released.value, 1)
	}
	
	// MARK: Swift concurrency
	
	func testAwaitingCancelledEffectThrows() {
		let finish = expectation(description: "finish")
		let task = IO<SIOError, Int>.of(1)
		task.cancel()
		
		_Concurrency.Task {
			do {
				_ = try await task.task
				XCTFail("Should throw")
			} catch {
				XCTAssert(error is CancellationError)
			}
			finish.fulfill()
		}
		
		wait(for: [finish], timeout: 2)
	}
	
	func testCancellingEffectResumesAwait() {
		let finish = expectation(description: "finish")
		let started = expectation(description: "started")
		let task = IO<SIOError, Int> { _, _, _ in started.fulfill() }
		
		_Concurrency.Task {
			do {
				_ = try await task.await
				XCTFail("Should throw")
			} catch {
				XCTAssert(error is CancellationError)
			}
			finish.fulfill()
		}
		
		wait(for: [started], timeout: 2)
		task.cancel()
		wait(for: [finish], timeout: 2)
	}
	
	func testRefUpdateIsAtomic() async {
		let ref = Ref(0)
		
		await withTaskGroup(of: Void.self) { group in
			for _ in 0..<2000 {
				group.addTask {
					await ref.update { (state: inout Int) -> Void in state += 1 }
				}
			}
		}
		
		let value = await ref.value()
		XCTAssertEqual(value, 2000)
	}
	
	func testReplicateZero() {
		UIO<Int>.of(1).replicate(0)
			.assert([], scheduler: nil)
	}
}
