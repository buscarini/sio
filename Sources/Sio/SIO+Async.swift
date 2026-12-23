import Foundation

/// Makes sure that a continuation is resumed only once.
private final class ResumeOnce<A> {
	private let lock = NSLock()
	private var continuation: CheckedContinuation<A, Error>?
	
	init(_ continuation: CheckedContinuation<A, Error>) {
		self.continuation = continuation
	}
	
	func resume(with result: Result<A, Error>) {
		let current: CheckedContinuation<A, Error>? = lock.withLock {
			defer { continuation = nil }
			return continuation
		}
		
		current?.resume(with: result)
	}
}

/// Owns the Swift concurrency tasks started by an effect, to cancel them with it.
private final class RunningTasks {
	private let lock = NSLock()
	private var cancelled = false
	private var nextId = 0
	private var tasks: [Int: _Concurrency.Task<Void, Never>] = [:]
	
	func run(_ operation: @escaping () async -> Void) {
		lock.withLock {
			guard cancelled == false else { return }
			
			nextId += 1
			let id = nextId
			tasks[id] = _Concurrency.Task {
				await operation()
				self.remove(id)
			}
		}
	}
	
	func cancel() {
		let running: [_Concurrency.Task<Void, Never>] = lock.withLock {
			cancelled = true
			defer { tasks = [:] }
			return Array(tasks.values)
		}
		
		running.forEach { $0.cancel() }
	}
	
	private func remove(_ id: Int) {
		lock.withLock { tasks[id] = nil }
	}
}

extension SIO where R == Void, E: Error {
	/// Forks the effect and waits for it. Throws a `CancellationError` if the
	/// effect is cancelled, because it would never finish.
	public var await: A {
		get async throws {
			try await withCheckedThrowingContinuation { continuation in
				let once = ResumeOnce(continuation)
				
				guard let handler = self.addCancelHandler({
					once.resume(with: .failure(CancellationError()))
				}) else {
					once.resume(with: .failure(CancellationError()))
					return
				}
				
				self.fork { error in
					self.removeCancelHandler(handler)
					once.resume(with: .failure(error))
				} _: { value in
					self.removeCancelHandler(handler)
					once.resume(with: .success(value))
				}
			}
		}
	}
}

extension SIO {
	public static func await(
		_ f: @escaping () async -> A
	) -> SIO<R, E, A> {
		let tasks = RunningTasks()
		
		return SIO({ _, _, resolve in
			tasks.run {
				resolve(await f())
			}
		}, cancel: tasks.cancel)
	}
}

extension SIO where R == Void, E == any Error {
	public static func tryAwait(
		_ f: @escaping () async throws -> A
	) -> IO<any Error, A> {
		let tasks = RunningTasks()
		
		return SIO({ _, reject, resolve in
			tasks.run {
				do {
					resolve(try await f())
				} catch {
					reject(error)
				}
			}
		}, cancel: tasks.cancel)
	}
}
