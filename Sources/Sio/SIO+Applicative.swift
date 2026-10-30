import Foundation
import Combine

@inlinable
public func liftA2<R, E, A, B, C, S: Scheduler>(
	_ iof: SIO<R, E, (A) -> (B) -> C>,
	_ first: SIO<R, E, A>,
	_ second: SIO<R, E, B>,
	_ scheduler: S
) -> SIO<R, E, C> {
	ap(ap(iof, first, scheduler), second, scheduler)
}

@inlinable
public func ap<R, E, A, B, C, S: Scheduler>(
	_ iof: SIO<R, E, (A, B) -> C>,
	_ first: SIO<R, E, A>,
	_ second: SIO<R, E, B>,
	_ scheduler: S
) -> SIO<R, E, C> {
	liftA2(iof.map(curry), first, second, scheduler)
}

public func ap<R, E, A, B, S: Scheduler>(
	_ left: SIO<R, E, (A) -> B>,
	_ right: SIO<R, E, A>,
	_ scheduler: S
) -> SIO<R, E, B> {
	
	let l = left
	let r = right

	// The scheduler may not be serial (e.g. an immediate scheduler), and the
	// tasks can finish concurrently, so the shared state is protected by a lock.
	// Callbacks run outside of the lock to avoid deadlocks on reentrancy.
	let lock = NSLock()
	var cancelled = false

	return SIO<R, E, B>({ (env, reject: @escaping (E) -> (), resolve: @escaping (B) -> ()) in

		var resolved: Bool?
		var leftVal: Either<E, (A) -> B>?
		var rightVal: Either<E, A>?

		let checkContinue: (@escaping () -> Void) -> Void = { update in
			scheduler.run {
				lock.lock()

				update()

				guard
					resolved == nil,
					cancelled == false,
					l.cancelled == false,
					r.cancelled == false
				else {
					lock.unlock()
					return
				}

				let action: (() -> Void)?

				switch (leftVal, rightVal) {
					case let (.right(ab)?, .right(a)?):
						resolved = true
						action = { resolve(ab(a)) }

					case let (.left(e)?, .some):
						resolved = false
						action = { reject(e) }

					case let (.some, .left(e)?):
						resolved = false
						action = { reject(e) }

					case let (.left(e)?, _):
						resolved = true
						action = {
							r.cancel()
							reject(e)
						}

					case let (_, .left(e)?):
						resolved = true
						action = {
							l.cancel()
							reject(e)
						}

					default:
						action = nil
				}

				lock.unlock()

				action?()
			}
		}
		
		l.fork(env, { error in
			checkContinue {
				leftVal = .left(error)
			}
			
		}, { loadedF in
			checkContinue {
				leftVal = .right(loadedF)
			}
		})
		
		r.fork(env, { error in
			checkContinue {
				rightVal = .left(error)
			}
		}, { loadedVal in
			checkContinue {
				rightVal = .right(loadedVal)
			}
		})
		
	}, cancel: {
		scheduler.run {
			lock.lock()
			cancelled = true
			lock.unlock()

			l.cancel()
			r.cancel()
		}
	})
}
