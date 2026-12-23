import Foundation
import XCTest
import CombineSchedulers
import Sio
import SioCodec
import SioValueStore
import SioIValueStore

/// Synchronous store, to check what ends up saved for each key.
private final class Memory<V> {
	var values: [Int: V]
	
	init(_ values: [Int: V] = [:]) {
		self.values = values
	}
	
	var store: IValueStoreA<Void, Int, String, V> {
		.init(
			load: { k in .sync { _ in Either.from(self.values[k], "missing \(k)") } },
			save: { k, value in
				.sync { _ in
					self.values[k] = value
					return .right(value)
				}
			},
			remove: { k in
				.sync { _ in
					self.values[k] = nil
					return .right(())
				}
			}
		)
	}
}

private extension SIO where R == Void {
	/// The result of a synchronous effect.
	var sync: Either<E, A>? {
		var result: Either<E, A>?
		self.either().run { result = $0 }
		return result
	}
}

class IValueStoreIndexedTests: XCTestCase {
	// MARK: Creation
	
	func testOf() {
		let store = IValueStoreA<Void, Int, String, Int>.of(1)
		
		XCTAssertEqual(store.load(5).sync, .right(1))
		XCTAssertEqual(store.save(5, 2).sync, .right(1))
		XCTAssertNotNil(store.remove(5).sync?.right)
	}
	
	func testRejected() {
		let store = IValueStoreA<Void, Int, String, Int>.rejected("err")
		
		XCTAssertEqual(store.load(5).sync, .left("err"))
		XCTAssertEqual(store.save(5, 2).sync, .left("err"))
		XCTAssertNotNil(store.remove(5).sync?.right)
	}
	
	// MARK: Transformations
	
	func testDiMapError() {
		let failing = IValueStoreA<Void, Int, String, Int>(
			load: { _ in .rejected("load") },
			save: { _, _ in .rejected("save") },
			remove: { _ in .rejected("remove") }
		)
		.diMapError { $0.count }
		
		XCTAssertEqual(failing.load(1).sync, .left(4))
		XCTAssertEqual(failing.save(1, 1).sync, .left(4))
		XCTAssertEqual(failing.remove(1).sync?.left, 6)
	}
	
	func testOptional() {
		let memory = Memory([1: 10])
		let store = memory.store.optional()
		
		XCTAssertEqual(store.load(1).sync?.right, .some(10))
		XCTAssertEqual(store.load(2).sync?.right, .some(nil))
		XCTAssertEqual(store.save(2, 20).sync?.right, .some(20))
		XCTAssertNotNil(store.remove(1).sync?.right)
		XCTAssertEqual(memory.values, [2: 20])
	}
	
	func testDefaultIsOnlyUsedForMissingKeys() {
		let memory = Memory([1: 10])
		let store = memory.store.default(0)
		
		XCTAssertEqual(store.load(1).sync, .right(10))
		XCTAssertEqual(store.load(2).sync, .right(0))
		XCTAssertEqual(memory.values, [1: 10])
	}
	
	func testProcess() {
		let memory = Memory<String>()
		let store = memory.store.process({ (value: Int) in
			value < 0 ? .rejected("negative") : .of("\(value)")
		}, { string in
			.from(Int(string), "not a number")
		})
		
		XCTAssertEqual(store.save(1, 5).sync, .right(5))
		XCTAssertEqual(memory.values, [1: "5"])
		XCTAssertEqual(store.save(1, -5).sync, .left("negative"))
		XCTAssertEqual(memory.values, [1: "5"])
		
		memory.values[2] = "abc"
		XCTAssertEqual(store.load(1).sync, .right(5))
		XCTAssertEqual(store.load(2).sync, .left("not a number"))
	}
	
	func testCodec() {
		let codec = Codec<Void, Int, String>.int.mapError { _ in "codec" }
		let memory = Memory([2: "abc"])
		
		for store in [memory.store >>> codec, codec <<< memory.store, memory.store.coded(codec)] {
			memory.values[1] = nil
			XCTAssertEqual(store.save(1, 7).sync, .right(7))
			XCTAssertEqual(memory.values[1], "7")
			XCTAssertEqual(store.load(1).sync, .right(7))
			XCTAssertEqual(store.load(2).sync, .left("codec"))
		}
	}
	
	func testPullbackR() {
		let store = IValueStoreA<Int, Int, String, Int>(
			load: { k in environment(Int.self).map { $0 + k } },
			save: { _, a in environment(Int.self).map { $0 + a } },
			remove: { _ in .rejected("removed") }
		)
		.pullbackR { (string: String) in string.count }
		
		XCTAssertEqual(store.load(10).provide("abc").sync, .right(13))
		XCTAssertEqual(store.save(10, 100).provide("abc").sync, .right(103))
		XCTAssertEqual(store.remove(10).provide("abc").sync?.left, "removed")
	}
	
	// MARK: Operations
	
	func testUpdateOnlyChangesTheKey() {
		let memory = Memory([1: 10, 2: 20])
		
		XCTAssertEqual(memory.store.update(1) { $0 + 1 }.sync, .right(11))
		XCTAssertEqual(memory.store.update(3) { $0 + 1 }.sync, .left("missing 3"))
		XCTAssertEqual(memory.values, [1: 11, 2: 20])
	}
	
	func testLoadAll() {
		let memory = Memory([1: [1, 2, 3, 4]])
		
		XCTAssertEqual(memory.store.loadAll(key: 1) { $0 % 2 == 0 }.sync, .right([2, 4]))
	}
	
	func testCopy() {
		let origin = Memory([1: 10])
		let target = Memory<String>()
		
		XCTAssertEqual(origin.store.copy(to: target.store, key: 1) { "\($0)" }.sync, .right("10"))
		XCTAssertEqual(origin.values, [1: 10])
		XCTAssertEqual(target.values, [1: "10"])
	}
	
	func testMove() {
		let origin = Memory([1: 10, 2: 20])
		let target = Memory<String>()
		
		XCTAssertEqual(origin.store.move(to: target.store, key: 1) { "\($0)" }.sync, .right("10"))
		XCTAssertEqual(origin.values, [2: 20])
		XCTAssertEqual(target.values, [1: "10"])
	}
	
	func testMoveKeepsTheOriginIfItCantBeSaved() {
		let origin = Memory([1: 10])
		let target = IValueStoreA<Void, Int, String, Int>.rejected("full")
		
		XCTAssertEqual(origin.store.move(to: target, key: 1, adapt: id).sync, .left("full"))
		XCTAssertEqual(origin.values, [1: 10])
	}
	
	func testMigrate() {
		let old = Memory([1: 10])
		let new = Memory<Int>()
		
		XCTAssertEqual(new.store.migrate(from: old.store, key: 1).sync, .right(10))
		XCTAssertEqual(new.values, [1: 10])
		XCTAssertEqual(old.values, [:])
	}
	
	func testMigratePrefersTheNewValue() {
		let old = Memory([1: 10])
		let new = Memory([1: 99])
		
		XCTAssertEqual(new.store.migrate(from: old.store, key: 1).sync, .right(99))
		XCTAssertEqual(new.values, [1: 99])
		XCTAssertEqual(old.values, [:])
	}
	
	func testCached() {
		let cache = Memory([1: 1])
		let origin = Memory([1: 10, 2: 20])
		let store = origin.store.cached(by: cache.store)
		
		XCTAssertEqual(store.load(1).sync, .right(1), "The cache goes first")
		XCTAssertEqual(store.load(2).sync, .right(20))
		
		XCTAssertEqual(store.save(3, 30).sync, .right(30))
		XCTAssertEqual(cache.values[3], 30)
		XCTAssertEqual(origin.values[3], 30)
		
		XCTAssertNotNil(store.remove(1).sync?.right)
		XCTAssertNil(cache.values[1])
		XCTAssertNil(origin.values[1])
	}
	
	func testReplacing() {
		let old = Memory([1: 1, 2: 2])
		let new = Memory([1: 10])
		let store = new.store.replacing(old.store)
		
		XCTAssertEqual(store.load(1).sync, .right(10))
		XCTAssertEqual(old.values, [2: 2], "The replaced value is removed")
		
		XCTAssertEqual(store.load(2).sync, .right(2))
		XCTAssertEqual(old.values, [:], "The old value is moved")
		XCTAssertEqual(new.values, [1: 10, 2: 2])
		
		XCTAssertEqual(store.save(3, 3).sync, .right(3))
		XCTAssertEqual(new.values[3], 3)
		
		old.values[3] = 0
		XCTAssertNotNil(store.remove(3).sync?.right)
		XCTAssertNil(new.values[3])
		XCTAssertNil(old.values[3])
	}
	
	func testRef() async throws {
		let ref = Ref<[Int: String]>([1: "a"])
		let store: IValueStoreA<Void, Int, Void, String> = ref.iValueStore()
		
		let saved = try await store.save(2, "b").constError(SIOError.empty).await
		XCTAssertEqual(saved, "b")
		try await store.remove(1).constError(SIOError.empty).await
		
		let missing = try await store.load(1).optional().mapError { _ -> SIOError in }.await
		XCTAssertNil(missing)
		let value = await ref.value()
		XCTAssertEqual(value, [2: "b"])
	}
	
	func testZipRemovesBoth() {
		let left = Memory([1: 1])
		let right = Memory([1: "a"])
		let store = zip(left.store, right.store, DispatchQueue.immediate)
		
		XCTAssertNotNil(store.remove(1).sync?.right)
		XCTAssertEqual(left.values, [:])
		XCTAssertEqual(right.values, [:])
	}
}
