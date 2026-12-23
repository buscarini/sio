//
//  SIO+Events.swift
//  Sio
//
//  Created by José Manuel Sánchez Peñarroja on 27/06/2019.
//

import Foundation

/// Keeps track of the forks of an effect, to know if it still has something to
/// clean up when it's cancelled.
final class ForkTracker {
	private let lock = NSLock()
	private var started = false
	private var active = 0
	private var cancelled = false
	
	func start() {
		lock.withLock {
			started = true
			active += 1
		}
	}
	
	/// Returns false if the cancellation came first, so it owns the clean up.
	func finish() -> Bool {
		lock.withLock {
			guard cancelled == false else {
				return false
			}
			
			active = max(0, active - 1)
			return true
		}
	}
	
	/// Returns false if everything had already finished.
	func cancel() -> Bool {
		lock.withLock {
			cancelled = true
			return started == false || active > 0
		}
	}
}

public extension SIO {
	/// Runs `task` if the effect is cancelled before it finishes.
	func onCancellation(_ task: SIO<Void, Never, Void>) -> SIO<R, E, A> {
		let tracker = ForkTracker()
		
		return SIO({ r, reject, resolve in
			tracker.start()
			self.fork(r, { e in
				guard tracker.finish() else { return }
				reject(e)
			}, { a in
				guard tracker.finish() else { return }
				resolve(a)
			})
		}, cancel: {
			let unfinished = tracker.cancel()
			self.cancel()
			
			if unfinished {
				task.fork(absurd, { _ in })
			}
		})
	}
	
	@inlinable
	func onCompletion(_ task: SIO<Void, Never, Void>) -> SIO<R, E, A> {
		return self.biFlatMap({ e in
			task
				.adapt()
				.flatMap { _ in
					.rejected(e)
				}
			
		}, { a in
			task
				.adapt()
				.const(a)
		})
	}
	
	/// Runs `task` when the effect finishes or is cancelled, but not both.
	///
	/// It's not `onCompletion` + `onCancellation` because cancelling while `task`
	/// is running after a completion would cancel `task` too.
	func onTermination(_ task: SIO<Void, Never, Void>) -> SIO<R, E, A> {
		let tracker = ForkTracker()
		
		return SIO({ r, reject, resolve in
			tracker.start()
			self.fork(r, { e in
				guard tracker.finish() else { return }
				task.fork(absurd, { _ in reject(e) })
			}, { a in
				guard tracker.finish() else { return }
				task.fork(absurd, { _ in resolve(a) })
			})
		}, cancel: {
			let unfinished = tracker.cancel()
			self.cancel()
			
			if unfinished {
				task.fork(absurd, { _ in })
			}
		})
	}
}
