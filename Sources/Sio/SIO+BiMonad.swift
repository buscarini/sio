//
//  SIO+BiMonad.swift
//  sio-iOS
//
//  Created by José Manuel Sánchez Peñarroja on 20/05/2019.
//  Copyright © 2019 sio. All rights reserved.
//

import Foundation

public extension SIO {
	@inlinable
	func biFlatMap<F, B>(
		_ io: SIO<R, F, B>
	) -> SIO<R, F, B> {
		self.biFlatMap({ _ in io }, { _ in io })
	}
	
	@inlinable
	func biFlatMap<F, B>(
		_ f: @escaping (E) -> SIO<R, F, B>,
		_ g: @escaping (A) -> SIO<R, F, B>
	) -> SIO<R, F, B> {
		let result: SIO<R, F, B>
		
		switch self.implementation {
			// These shortcuts skip `self`, so they're only valid when nothing
			// attached to it (scheduler, handlers, cancellation) would be lost.
			case let .success(val) where self.scheduler == nil && self.isPlain:
				result = g(val)
			case let .fail(e) where self.scheduler == nil && self.isPlain:
				result = f(e)
			case let .biFlatMap(impl) where self.scheduler == nil && self.isPlain:
				result = impl.biFlatMap(f, g)
			default:
				// `self` is forked in its own scheduler, so the result doesn't need it.
				let specific = BiFlatMap(sio: self, err: f, succ: g)
				result = SIO<R, F, B>(.biFlatMap(specific), cancel: nil)
		}
		
		return result
	}
}

public extension SIO {
	@inlinable
	func when(
		_ f: @escaping (A) -> Bool,
		run: @escaping (A) -> SIO<R, E, A>) -> SIO<R, E, A> {
		self.flatMap { value in
			guard f(value) else {
				return .of(value)
			}
			
			return run(value)
		}
	}
	
	@inlinable
	func `guard`<B>(
		_ f: @escaping (A) -> Bool,
		else left: @escaping (A) -> SIO<R, E, B>,
		run right: @escaping (A) -> SIO<R, E, B>
	) -> SIO<R, E, B> {
		self.flatMap { t in
			f(t) ? right(t) : left(t)
		}
	}
}
