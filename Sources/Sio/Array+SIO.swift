import Foundation

import Combine

extension Array {
	@inlinable
	public func forEach<R, E, A>(_ f: @escaping (Element) -> SIO<R, E, A>) -> SIO<R, E, [A]> {
		Sio.sequence(self.map(f))
	}
	
	@inlinable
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

		let concat = SIO<R, E, ([A], [A]) -> [A]>.of(+)
		let half = self.count/2
		let left = self[0..<half]
		let right = self[half..<count]

		return ap(
			concat,
			Array(left).traverse(scheduler, f),
			Array(right).traverse(scheduler, f),
			scheduler
		)
	}
	
	@inlinable
	public func wither<R, E, A, S: Scheduler>(
		_ scheduler: S,
		_ f: @escaping (Element) -> SIO<R, E, A?>
	) -> SIO<R, E, [A]> {
		guard let first = self.first else {
			return .of([])
		}

		guard self.count > 1 else {
			return f(first).map { [$0].compactMap { $0 } }
		}

		let concat = SIO<R, E, ([A], [A]) -> [A]>.of(+)
		let half = self.count/2
		let left = self[0..<half]
		let right = self[half..<count]

		return ap(
			concat,
			Array(left).wither(scheduler, f),
			Array(right).wither(scheduler, f),
			scheduler
		)
	}
	
	/// Runs the steps one after another. They are run in a loop instead of being
	/// nested, so the number of elements isn't limited by the size of the stack.
	public func foldM<R, E, S>(_ initial: S, _ f: @escaping (S, Element) -> SIO<R, E, S>) -> SIO<R, E, S> {
		var state = initial
		
		for index in indices {
			let step = f(state, self[index])
			
			// Available values don't need to be chained
			if case let .success(value) = step.implementation, step.scheduler == nil, step.isPlain {
				state = value
				continue
			}
			
			let stages = StagesInProgress<R, E, S>()
			
			return SIO({ r, reject, resolve in
				self.runFold(step, index, f, stages, r, reject, resolve)
			}, cancel: {
				let running = stages.cancel()
				step.cancel()
				running.forEach { $0.cancel() }
			})
		}
		
		return .of(state)
	}
	
	private func runFold<R, E, S>(
		_ first: SIO<R, E, S>,
		_ firstIndex: Int,
		_ f: @escaping (S, Element) -> SIO<R, E, S>,
		_ stages: StagesInProgress<R, E, S>,
		_ r: R,
		_ reject: @escaping (E) -> Void,
		_ resolve: @escaping (S) -> Void
	) {
		var step = first
		var index = firstIndex
		
		while true {
			let current = step
			let next = index + 1
			
			guard stages.add(current) else {
				current.cancel()
				return
			}
			
			// If the step finishes before `fork` returns, continue in this loop. If it
			// finishes later or in another thread, continue from there. The variables
			// are only accessed from this thread, so they don't need a lock.
			let thread = Thread.current
			var forking = true
			var finished: S?
			
			current.fork(r, { e in
				stages.remove(current)
				reject(e)
			}, { value in
				stages.remove(current)
				
				if Thread.current === thread, forking {
					finished = value
				}
				else if next < self.count {
					self.runFold(f(value, self[next]), next, f, stages, r, reject, resolve)
				}
				else {
					resolve(value)
				}
			})
			forking = false
			
			guard let value = finished else {
				return
			}
			
			guard next < self.count else {
				resolve(value)
				return
			}
			
			step = f(value, self[next])
			index = next
		}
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

@inlinable
public func sequence<R, E, A>(_ ios: [SIO<R, E, A>]) -> SIO<R, E, [A]> {
	sequence(ios.map { io in
		io.map { [$0] }
	})
}

public func sequence<R, E, A>(
	_ ios: [SIO<R, E, [A]>]
) -> SIO<R, E, [A]> {
	ios.foldM([]) { acc, io in
		io.map { acc + $0 }
	}
}
