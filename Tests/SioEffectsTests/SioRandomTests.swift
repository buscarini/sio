//
//  SioRandomTests.swift
//  SioEffectsTests
//
//  Created by José Manuel Sánchez Peñarroja on 13/08/2019.
//

import Foundation
import XCTest

import Sio
import SioEffects

class SIORandomTests: XCTestCase {
	func testLCRNG() {
		var gen = LCRNG(seed: 1)
		
		XCTAssert(gen.next() == 2862933558814942250)
		XCTAssert(gen.next() == 11788423209769308335)
		XCTAssert(gen.next() == 16127330271062048800)
		XCTAssert(gen.next() == 694254729704690381)
	}
	
	func testRandomInt() {
		let finish = expectation(description: "finished")
		
		let gen = LCRNG(seed: 1)

		Random.Default.randomInt(0...9)
			.fork(.init(.init(gen)), absurd, { num in
				XCTAssert(num == 1)
				finish.fulfill()
			})
		
		waitForExpectations(timeout: 1, handler: nil)
	}
	
	func testRandomId() {
		let finish = expectation(description: "finished")

		let rnd = Random()
		let gen = LCRNG(seed: 1)

		let segment = rnd.oneOf([
			rnd.digit(),
			rnd.uppercaseLetter()
		])
			.replicate(6)
			.map { $0.joined() }
		
		let id = segment
			.replicate(3)
			.map { $0.joined(separator: "-") }
			
		id
			.fork(.init(.init(gen)), {
				XCTFail()
			}, { id in
				XCTAssert(id == "6A1N9J-H133I5-60R0BO")
				finish.fulfill()
			})
		
		waitForExpectations(timeout: 1, handler: nil)
	}
	
	func testLCRG() {
		var gen = LCRNG(seed: 5)
		var gen2 = LCRNG(seed: 5)
		
		XCTAssertEqual(gen.next(), gen2.next())
	}
	
	// MARK: Generators
	
	private typealias Generator = Ref<AnyRandomNumberGenerator>
	
	/// Runs it 50 times with the same generator.
	private func samples<E: Error, A>(
		_ effect: SIO<Ref<AnyRandomNumberGenerator>, E, A>,
		seed: UInt64 = 1
	) async throws -> [A] {
		let generator = Generator(.init(LCRNG(seed: seed)))
		return try await effect.replicate(50).provide(generator).await
	}
	
	private func check<A: Comparable & Hashable>(
		_ effect: SIO<Ref<AnyRandomNumberGenerator>, Never, A>,
		_ range: ClosedRange<A>,
		line: UInt = #line
	) async throws {
		let values = try await samples(effect)
		let again = try await samples(effect)
		let other = try await samples(effect, seed: 2)
		
		XCTAssert(values.allSatisfy(range.contains), line: line)
		XCTAssertGreaterThan(Set(values).count, 1, "It should change", line: line)
		XCTAssertEqual(values, again, "Same seed", line: line)
		XCTAssertNotEqual(values, other, "Different seed", line: line)
	}
	
	func testNumbers() async throws {
		let random = Random()
		
		try await check(random.int(-5...5), -5...5)
		try await check(random.uint(3...9), 3...9)
		try await check(random.float(0...1), 0...1)
		try await check(random.double(-1...0), -1...0)
	}
	
	func testLetters() async throws {
		let random = Random()
		let cases = [
			(random.lowercaseLetter(), "a"..."z"),
			(random.uppercaseLetter(), "A"..."Z"),
			(random.digit(), "0"..."9")
		]
		
		for (effect, range) in cases {
			let values = try await samples(effect.constError(SIOError.empty))
			XCTAssert(values.allSatisfy { $0.count == 1 && range.contains($0) })
			XCTAssertGreaterThan(Set(values).count, 1)
		}
	}
	
	func testElement() async throws {
		let random = Random()
		let values = try await samples(random.element([1, 2, 3]))
		XCTAssertEqual(Set(values), [1, 2, 3])
		
		let empty = try await samples(random.element([Int]()))
		XCTAssertEqual(Set(empty), [nil])
	}
	
	func testDefaultElementFailsWhenEmpty() async throws {
		let element = Random.Default.element(in: [Int]()).constError(SIOError.empty)
		
		do {
			_ = try await samples(element)
			XCTFail("There are no elements")
		} catch {
			XCTAssertEqual(error as? SIOError, .empty)
		}
	}
	
	func testInjectedGenerators() async throws {
		let random = Random(
			int: { .of($0.lowerBound) },
			uint: { .of($0.upperBound) },
			float: { .of($0.lowerBound) },
			double: { .of($0.upperBound) }
		)
		
		let int = try await samples(random.int(1...5))
		let uint = try await samples(random.uint(1...5))
		XCTAssertEqual(Set(int), [1])
		XCTAssertEqual(Set(uint), [5])
	}
}
