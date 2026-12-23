//
//  SIO+Race.swift
//  sio-iOS
//
//  Created by José Manuel Sánchez Peñarroja on 23/05/2019.
//  Copyright © 2019 sio. All rights reserved.
//

import Foundation

public func race<R, E, A>(_ left: SIO<R, E, A>, _ right: SIO<R, E, A>) -> SIO<R, E, A> {
	let l: SIO<R, E, A> = left
	let r: SIO<R, E, A> = right

	return SIO<R, E, A>.init({ env, reject, resolve in
		// Both sides can finish concurrently, so the shared state is protected by
		// a lock. Callbacks run outside of it to avoid deadlocks on reentrancy.
		let lock = NSLock()
		var resolved = false
		var leftError: E?
		var rightError: E?
		
		let succeed = { (loser: SIO<R, E, A>, value: A) in
			let isFirst: Bool = lock.withLock {
				defer { resolved = true }
				return resolved == false
			}
			
			guard isFirst else { return }
			
			loser.cancel()
			resolve(value)
		}
		
		let fail = { (update: () -> Void) in
			let error: E? = lock.withLock {
				update()
				
				guard resolved == false else { return nil }
				
				let result: E?
				switch (leftError, rightError) {
					case let (e?, _?):
						result = e
					// A cancelled side will never finish, so don't wait for it
					case let (e?, nil) where r.cancelled:
						result = e
					case let (nil, e?) where l.cancelled:
						result = e
					default:
						result = nil
				}
				
				resolved = result != nil
				return result
			}
			
			if let error {
				reject(error)
			}
		}
		
		l.fork(env, { e in
			fail { leftError = e }
		}, { a in
			succeed(r, a)
		})
		
		r.fork(env, { e in
			fail { rightError = e }
		}, { a in
			succeed(l, a)
		})
	}) {
		l.cancel()
		r.cancel()
	}
}
