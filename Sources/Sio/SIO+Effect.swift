//import Sio
import Foundation
//import ComposableArchitecture
import Combine

public enum EffectError: Error {
	case deallocated
}

extension SIO where R == Void, E: Error {
	/// Waits for the effect, and cancels it if the current task is cancelled.
	public func task(id: String) async throws -> A {
		try await withTaskCancellationHandler {
			try await self.await
		} onCancel: {
			#if DEBUG
			print("On cancel #task \(id)")
			#endif
			self.cancel()
		}
	}
	
	public var task: A {
		get async throws {
			try await self.task(id: "unknown")
		}
	}
	
	/// Waits for the effect, ignoring the cancellation of the current task.
	public var nonCancellableTask: A {
		get async throws {
			try await self.await
		}
	}
}
