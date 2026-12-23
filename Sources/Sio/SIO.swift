import Foundation

import CombineSchedulers

/// There's a lock for each effect, so it has to be cheaper to create than `NSLock`.
/// It's allocated because `os_unfair_lock` needs a stable address, and the owner has
/// to call `deallocate` in its `deinit`.
struct UnfairLock {
	private let pointer: UnsafeMutablePointer<os_unfair_lock>
	
	init() {
		pointer = .allocate(capacity: 1)
		pointer.initialize(to: os_unfair_lock())
	}
	
	func deallocate() {
		pointer.deinitialize(count: 1)
		pointer.deallocate()
	}
	
	@inline(__always)
	func withLock<T>(_ body: () -> T) -> T {
		os_unfair_lock_lock(pointer)
		defer { os_unfair_lock_unlock(pointer) }
		return body()
	}
}

/// Swift IO R: Requirements, E: Error, A: Success Value
public final class SIO<R, E, A> {
	public typealias ErrorCallback = (E) -> ()
	public typealias ResultCallback = (A) -> ()
	public typealias EmptyCallback = () -> ()
	
	public typealias Sync = (R) -> Either<E, A>?
	public typealias Async = (R, @escaping ErrorCallback, @escaping ResultCallback) -> ()
	
	public var scheduler: AnySchedulerOf<DispatchQueue>?
	public var delay: Seconds<TimeInterval> = 0
	public var onCancel: EmptyCallback?
	
	@usableFromInline
	enum Implementation {
		case success(A)
		case fail(E)
		case sync(Sync)
		case async(Async)
		case biFlatMap(BiFlatMapBase<R, E, A>)
		
		var bfm: BiFlatMapBase<R, E, A>? {
			switch self {
				case let .biFlatMap(bfm):
					return bfm
				default:
					return nil
			}
		}
	}
	
	@usableFromInline
	var implementation: Implementation
	
	/// Protects all the mutable state below. Callbacks always run outside of it.
	private let lock = UnfairLock()
	
	private var _running = false
	public var running: Bool {
		get {
			lock.withLock { _running }
		}
		set {
			lock.withLock { _running = newValue }
		}
	}
	
	//	var _fork: Computation
	@usableFromInline
	let _cancel: EmptyCallback?
	
	private var _cancelled = false
	public var cancelled: Bool {
		lock.withLock { _cancelled }
	}
	
	/// Handlers registered by whoever is waiting for this effect to finish.
	private var cancelHandlers: [Int: EmptyCallback] = [:]
	private var nextHandlerId = 0
	
	deinit {
		lock.deallocate()
	}
	
	/// There's no state attached to this instance (a cancellation or a handler),
	/// that would be lost if an operator uses its implementation directly.
	@usableFromInline
	var isPlain: Bool {
		self.onCancel == nil && self.cancelled == false
	}
	
	@inlinable
	public init(sync: @escaping Sync) {
		self.implementation = .sync(sync)
		self._cancel = nil
	}
	
	@inlinable
	public static func sync(_ sync: @escaping Sync) -> SIO<R, E, A> {
		.init(sync: sync)
	}
	
	@inlinable
	public static func syncMain(_ sync: @escaping Sync) -> SIO<R, E, A> {
		SIO.init(sync: sync)
			.scheduleOn(DispatchQueue.main)
	}
	
	@inlinable
	public init(_ async: @escaping Async) {
		self.implementation = .async(async)
		self._cancel = nil
	}
	
	@inlinable
	public init(_ async: @escaping Async, cancel: EmptyCallback?) {
		self.implementation = .async(async)
		
		self._cancel = cancel
	}
	
	@usableFromInline
	init(_ implementation: Implementation, cancel: EmptyCallback?) {
		self.implementation = implementation
		
		self._cancel = cancel
	}
	
	public func fork(
		_ requirement: R,
		_ reject: @escaping ErrorCallback,
		_ resolve: @escaping ResultCallback
	) {
		guard let scheduler = self.scheduler else {
			start(requirement, reject, resolve)
			return
		}
		
		scheduler.run(after: self.delay) {
			self.start(requirement, reject, resolve)
		}
	}
	
	/// Marks it as running. Returns false if it was cancelled.
	private func begin() -> Bool {
		lock.withLock {
			guard _cancelled == false else { return false }
			_running = true
			return true
		}
	}
	
	/// Marks it as not running. Returns false if it was cancelled.
	private func finish() -> Bool {
		lock.withLock {
			_running = false
			return _cancelled == false
		}
	}
	
	private func start(
		_ requirement: R,
		_ reject: @escaping ErrorCallback,
		_ resolve: @escaping ResultCallback
	) {
		guard begin() else {
			return
		}
		
		switch self.implementation {
			case let .success(a):
				resolve(a)
				self.running = false
			case let .fail(e):
				reject(e)
				self.running = false
			case let .sync(sync):
				defer { self.running = false }
				
				let res = sync(requirement)
				guard self.cancelled == false else {
					return
				}
				
				switch res {
					case let .left(e)?:
						reject(e)
					case let .right(a)?:
						resolve(a)
					case nil:
						return
				}
			case let .async(async):
				async(
					requirement,
					{ error in
						guard self.finish() else { return }
						reject(error)
					},
					{ result in
						guard self.finish() else { return }
						resolve(result)
					}
				)
			case let .biFlatMap(impl):
				impl.fork(requirement, { stage, e in
					impl.finished(stage)
					guard self.finish() else { return }
					reject(e)
				}, { stage, a in
					impl.finished(stage)
					guard self.finish() else { return }
					resolve(a)
				})
		}
	}
	
	/// Cancels the effect and every stage of it that is in progress.
	/// It's permanent, and the handlers run only the first time it's called.
	public func cancel() {
		// Iterative, because long chains would overflow the small stacks of
		// background threads.
		var pending = [self]
		
		while let current = pending.popLast() {
			guard let handlers = current.markCancelled() else {
				continue
			}
			
			if let bfm = current.implementation.bfm {
				pending.append(contentsOf: bfm.cancel())
			}
			
			current._cancel?()
			current.onCancel?()
			handlers.forEach { $0() }
		}
	}
	
	/// Returns nil if it was already cancelled.
	private func markCancelled() -> [EmptyCallback]? {
		lock.withLock {
			guard _cancelled == false else {
				return nil
			}
			
			_cancelled = true
			let handlers = Array(cancelHandlers.values)
			cancelHandlers = [:]
			return handlers
		}
	}
	
	/// Returns nil, without registering the handler, if it's already cancelled.
	func addCancelHandler(_ handler: @escaping EmptyCallback) -> Int? {
		lock.withLock {
			guard _cancelled == false else {
				return nil
			}
			
			nextHandlerId += 1
			cancelHandlers[nextHandlerId] = handler
			return nextHandlerId
		}
	}
	
	func removeCancelHandler(_ id: Int) {
		lock.withLock {
			cancelHandlers[id] = nil
		}
	}
}

/// The effects started by another one, that have to be cancelled with it.
/// The parent can be forked several times concurrently, so there can be many.
///
/// It isn't generic to avoid the runtime cost of instantiating its type for each
/// combination of parameters. An instance must hold only one type of effect.
final class StagesInProgress {
	private let lock = UnfairLock()
	private var stages: [AnyObject] = []
	private var _cancelled = false
	
	deinit {
		lock.deallocate()
	}
	
	var cancelled: Bool {
		lock.withLock { _cancelled }
	}
	
	/// Returns false if it was already cancelled, so the stage must not start.
	func add(_ stage: AnyObject) -> Bool {
		lock.withLock {
			guard _cancelled == false else {
				return false
			}
			
			stages.append(stage)
			return true
		}
	}
	
	func remove(_ stage: AnyObject) {
		lock.withLock {
			if let index = stages.firstIndex(where: { $0 === stage }) {
				stages.remove(at: index)
			}
		}
	}
	
	/// Returns the stages that have to be cancelled.
	func cancel<R, E, A>() -> [SIO<R, E, A>] {
		let running: [AnyObject] = lock.withLock {
			_cancelled = true
			defer { stages = [] }
			return stages
		}
		
		return running.compactMap { $0 as? SIO<R, E, A> }
	}
}

@usableFromInline
class BiFlatMapBase<R, E, A> {
	/// The callbacks receive the stage that produced the value, to be able to
	/// call `finished` without adding more frames to the stack for each stage.
	func fork(
		_ r: R,
		_ reject: @escaping (SIO<R, E, A>, E) -> Void,
		_ resolve: @escaping (SIO<R, E, A>, A) -> Void
	) {
		fatalError()
	}
	
	@usableFromInline
	func biFlatMap<F, B>(
		_ f: @escaping (E) -> SIO<R, F, B>,
		_ g: @escaping (A) -> SIO<R, F, B>
	) -> SIO<R, F, B> {
		fatalError()
	}
	
	/// Forgets about a second stage that doesn't need to be cancelled anymore.
	func finished(_ stage: SIO<R, E, A>) {}
	
	/// Cancels the first stage, and returns the second stages in progress for
	/// the caller to cancel them.
	func cancel() -> [SIO<R, E, A>] { [] }
}

@usableFromInline
final class BiFlatMap<R, E0, E, A0, A>: BiFlatMapBase<R, E, A> {
	private let sio: SIO<R, E0, A0>
	private let err: (E0) -> SIO<R, E, A>
	private let succ: (A0) -> SIO<R, E, A>
	
	private let stages = StagesInProgress()
	
	@usableFromInline
	init(
		sio: SIO<R, E0, A0>,
		err: @escaping (E0) -> SIO<R, E, A>,
		succ: @escaping (A0) -> SIO<R, E, A>
	) {
		self.sio = sio
		self.err = err
		self.succ = succ
	}
	
	@usableFromInline
	override func biFlatMap<F, B>(
		_ f: @escaping (E) -> SIO<R, F, B>,
		_ g: @escaping (A) -> SIO<R, F, B>
	) -> SIO<R, F, B> {
		let specific = BiFlatMap<R, E0, F, A0, B>(
			sio: self.sio,
			err: { e0 in
				self.err(e0).biFlatMap(f, g)
			},
			succ: { a0 in
				self.succ(a0).biFlatMap(f, g)
			}
		)
		
		return SIO<R, F, B>(.biFlatMap(specific), cancel: nil)
	}
	
	override func cancel() -> [SIO<R, E, A>] {
		let running: [SIO<R, E, A>] = stages.cancel()
		self.sio.cancel()
		return running
	}
	
	override func finished(_ stage: SIO<R, E, A>) {
		stages.remove(stage)
	}
	
	override func fork(
		_ r: R,
		_ reject: @escaping (SIO<R, E, A>, E) -> Void,
		_ resolve: @escaping (SIO<R, E, A>, A) -> Void
	) {
		let next = { (stage: SIO<R, E, A>) in
			guard self.stages.add(stage) else {
				// It was cancelled while creating the stage. It has to be notified
				// because it may own resources (see `bracket`).
				stage.cancel()
				return
			}
			
			stage.fork(r, { reject(stage, $0) }, { resolve(stage, $0) })
		}
		
		self.sio.fork(r, { e in
			guard self.stages.cancelled == false else {
				return
			}
			
			next(self.err(e))
		}, { a in
			guard self.stages.cancelled == false else {
				return
			}
			
			next(self.succ(a))
		})
	}
}
