import Foundation

import Combine

extension Array {
	@inlinable
	public func forEach<R, E, A>(_ f: @escaping (Element) -> SIO<R, E, A>) -> SIO<R, E, [A]> {
		Sio.sequence(self.map(f))
	}
	
	/// Runs all the effects concurrently. If any of them fails, the ones that haven't
	/// finished are cancelled. The results are collected in `scheduler`.
	public func traverse<R, E, A, S: Scheduler>(
		_ scheduler: S,
		_ f: @escaping (Element) -> SIO<R, E, A>
	) -> SIO<R, E, [A]> {
		guard let first = self.first else {
			return .of([])
		}
		guard self.count > 1 else {
			return f(first).map { [$0] }
		}
		
		return collect(self.map(f), scheduler)
	}
	
	@inlinable
	public func wither<R, E, A, S: Scheduler>(
		_ scheduler: S,
		_ f: @escaping (Element) -> SIO<R, E, A?>
	) -> SIO<R, E, [A]> {
		self.traverse(scheduler, f).map { $0.compactMap { $0 } }
	}
	
	public func foldM<R, E, S>(_ initial: S, _ f: @escaping (S, Element) -> SIO<R, E, S>) -> SIO<R, E, S> {
		runSteps(initial, f) { $0 = $1 }
	}
}

private func collect<R, E, A, S: Scheduler>(
	_ tasks: [SIO<R, E, A>],
	_ scheduler: S
) -> SIO<R, E, [A]> {
	SIO({ env, reject, resolve in
		// The scheduler may not be serial, so the state is protected by a lock.
		// Callbacks run outside of it to avoid deadlocks on reentrancy.
		let lock = NSLock()
		var results = [A?](repeating: nil, count: tasks.count)
		var remaining = tasks.count
		var failed = false
		
		for (index, task) in tasks.enumerated() {
			task.fork(env, { error in
				scheduler.run {
					let unfinished: [SIO<R, E, A>]? = lock.withLock {
						guard failed == false else { return nil }
						failed = true
						
						return tasks.indices
							.filter { $0 != index && results[$0] == nil }
							.map { tasks[$0] }
					}
					
					guard let unfinished else { return }
					unfinished.forEach { $0.cancel() }
					reject(error)
				}
			}, { value in
				scheduler.run {
					let values: [A]? = lock.withLock {
						guard failed == false, results[index] == nil else { return nil }
						results[index] = .some(value)
						remaining -= 1
						
						return remaining == 0 ? results.compactMap { $0 } : nil
					}
					
					if let values {
						resolve(values)
					}
				}
			})
		}
	}, cancel: {
		scheduler.run {
			tasks.forEach { $0.cancel() }
		}
	})
}

extension Array {
	/// Runs the steps one after another. They are run in a loop instead of being
	/// nested, so the number of elements isn't limited by the size of the stack.
	///
	/// `combine` updates the state in place, to be able to accumulate the results
	/// without copying them for each step.
	func runSteps<R, E, S, B>(
		_ initial: S,
		_ step: @escaping (S, Element) -> SIO<R, E, B>,
		_ combine: @escaping (inout S, B) -> Void
	) -> SIO<R, E, S> {
		var state = initial
		
		for index in indices {
			let current = step(state, self[index])
			
			// Available values don't need to be chained
			if case let .success(value) = current.implementation, current.scheduler == nil, current.isPlain {
				combine(&state, value)
				continue
			}
			
			let stages = StagesInProgress()
			let available = state
			
			return SIO({ r, reject, resolve in
				StepsRun(self, step, combine, stages, available, r, reject, resolve)
					.run(current, index)
			}, cancel: {
				let running: [SIO<R, E, B>] = stages.cancel()
				current.cancel()
				running.forEach { $0.cancel() }
			})
		}
		
		return .of(state)
	}
}

/// The state of each fork of `runSteps`. The steps run one at a time, so it's never
/// accessed concurrently.
private final class StepsRun<Element, R, E, S, B> {
	private let elements: [Element]
	private let step: (S, Element) -> SIO<R, E, B>
	private let combine: (inout S, B) -> Void
	private let stages: StagesInProgress
	private var state: S
	private let r: R
	private let reject: (E) -> Void
	private let resolve: (S) -> Void
	
	init(
		_ elements: [Element],
		_ step: @escaping (S, Element) -> SIO<R, E, B>,
		_ combine: @escaping (inout S, B) -> Void,
		_ stages: StagesInProgress,
		_ state: S,
		_ r: R,
		_ reject: @escaping (E) -> Void,
		_ resolve: @escaping (S) -> Void
	) {
		self.elements = elements
		self.step = step
		self.combine = combine
		self.stages = stages
		self.state = state
		self.r = r
		self.reject = reject
		self.resolve = resolve
	}
	
	func run(_ first: SIO<R, E, B>, _ firstIndex: Int) {
		var next: SIO<R, E, B>? = first
		var index = firstIndex
		
		while let current = next {
			guard stages.add(current) else {
				current.cancel()
				return
			}
			
			// If the step finishes before `fork` returns, continue in this loop. If it
			// finishes later or in another thread, continue from there. The variables
			// are only accessed from this thread, so they don't need a lock.
			let thread = pthread_self()
			let following = index + 1
			var forking = true
			var finished = false
			
			current.fork(r, { e in
				self.stages.remove(current)
				self.reject(e)
			}, { value in
				self.stages.remove(current)
				self.combine(&self.state, value)
				
				if pthread_equal(pthread_self(), thread) != 0, forking {
					finished = true
				}
				else if let next = self.advance(to: following) {
					self.run(next, following)
				}
			})
			forking = false
			
			guard finished else {
				return
			}
			
			next = advance(to: following)
			index = following
		}
	}
	
	/// Creates the next step, or resolves with the final state if there are no more.
	private func advance(to index: Int) -> SIO<R, E, B>? {
		guard index < elements.count else {
			resolve(state)
			return nil
		}
		
		return step(state, elements[index])
	}
}

@inlinable
public func parallel<R, E, A, S: Scheduler>(
	_ ios: [SIO<R, E, A>],
	_ scheduler: S
) -> SIO<R, E, [A]> {
	ios.traverse(scheduler) { $0 }
}

@inlinable
public func concat<R, E, A, S: Scheduler>(
	_ first: SIO<R, E, [A]>,
	_ second: SIO<R, E, [A]>,
	_ scheduler: S
) -> SIO<R, E, [A]> {
	ap(SIO.of(+), first, second, scheduler)
}

public func sequence<R, E, A>(_ ios: [SIO<R, E, A>]) -> SIO<R, E, [A]> {
	ios.runSteps([]) { _, io in
		io
	} _: { result, value in
		result.append(value)
	}
}

public func sequence<R, E, A>(
	_ ios: [SIO<R, E, [A]>]
) -> SIO<R, E, [A]> {
	ios.runSteps([]) { _, io in
		io
	} _: { result, values in
		result.append(contentsOf: values)
	}
}
