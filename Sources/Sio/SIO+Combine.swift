//
//  SIO+Combine.swift
//  SioCodecTests
//
//  Created by José Manuel Sánchez Peñarroja on 30/05/2020.
//

import Foundation

#if canImport(Combine)
import Combine

@available(iOS 13.0, *)
@available(OSX 10.15, *)
@available(tvOS 13.0, *)
extension SIO where R == Void, E: Error {
	public var future: AnyPublisher<A, E> {
		let task = self.result()
		
		return Future<A, E> { promise in
			task.run(promise)
		}
		.handleEvents(receiveCancel: {
			// `task` may not share the later stages of `self`, so cancel both
			task.cancel()
			self.cancel()
		})
		.eraseToAnyPublisher()
	}
}

#endif
