import Foundation
import XCTest
import Sio
import SioCodec
import SioValueStore

class ValueStoreOperationsTests: XCTestCase {
	private var saved: Int?
	
	private var store: ValueStoreA<Void, String, Int> {
		.init(
			load: .sync { _ in Either.from(self.saved, "missing") },
			save: { value in
				.sync { _ in
					self.saved = value
					return .right(value)
				}
			},
			remove: .sync { _ in
				self.saved = nil
				return .right(())
			}
		)
	}
	
	func testSetSavesOrRemoves() {
		store.set(1).assert({ _ in true }, scheduler: nil)
		XCTAssertEqual(saved, 1)
		store.set(nil).assert({ _ in true }, scheduler: nil)
		XCTAssertNil(saved)
	}
	
	func testRequirements() {
		let multiplier = ValueStoreA<Int, String, Int>(
			load: environment(Int.self),
			save: { a in environment(Int.self).map { $0 * a } },
			remove: .rejected("removed")
		)
		
		for provided in [multiplier.provide(3), multiplier.pullbackR { (_: Void) in 3 }] {
			provided.load.assert(3, scheduler: nil)
			provided.save(5).assert(15, scheduler: nil)
			provided.remove.assertErr("removed", scheduler: nil)
		}
		
		saved = 7
		store.require(String.self).load.provide("ignored").assert(7, scheduler: nil)
	}
	
	func testConstError() {
		store.constError(404).load.assertErr(404, scheduler: nil)
	}
	
	func testLoadAll() {
		ValueStoreA<Void, String, [Int]>.of([1, 2, 3, 4])
			.loadAll { $0 > 2 }
			.assert([3, 4], scheduler: nil)
	}
	
	func testReversedCodecOperator() {
		let codec = Codec<Void, String, Int>.stringInt.mapError { _ in "codec" }
		let strings = codec <<< store
		
		strings.save("12").assert("12", scheduler: nil)
		XCTAssertEqual(saved, 12)
		strings.save("abc").assertErr("codec", scheduler: nil)
		XCTAssertEqual(saved, 12)
	}
	
	func testLoadAndRemoveCanBeReplaced() {
		var store = self.store
		store.load = .of(9)
		store.remove = .rejected("locked")
		
		store.load.assert(9, scheduler: nil)
		store.remove.assertErr("locked", scheduler: nil)
	}
}
