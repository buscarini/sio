import Foundation
import XCTest
import Sio
import SioCodec

class SioCodecConversionTests: XCTestCase {
	func testStringInt() {
		let codec = Codec<Void, String, Int>.stringInt
		
		XCTAssertEqual(codec.to("12").right, 12)
		XCTAssertNil(codec.to("1.5").right)
		XCTAssertEqual(codec.from(-3).right, "-3")
	}
	
	func testStringTimeInterval() {
		let codec = Codec<Void, String, TimeInterval>.stringTimeInterval
		
		XCTAssertEqual(codec.to("1.5").right, 1.5)
		XCTAssertNil(codec.to("abc").right)
		XCTAssertEqual(codec.from(2.25).right, "2.25")
	}
	
	func testEpochString() {
		let codec = Codec<Void, Date, String>.epochString
		let date = Date(timeIntervalSince1970: 1234.5)
		
		XCTAssertEqual(codec.to(date).right, "1234.5")
		XCTAssertEqual(codec.from("1234.5").right, date)
		XCTAssertNil(codec.from("yesterday").right)
	}
	
	func testDimap() {
		// Pairs of conversions that are different on each side, to notice if they
		// are applied to the wrong one.
		let codec = Codec<Void, Int, String>.int
		
		let both = codec.bidimap(
			{ (a: Double) in Int(a) }, { Double($0) },
			{ (b: [Character]) in String(b) }, { Array($0) }
		)
		XCTAssertEqual(both.to(12).right, ["1", "2"])
		XCTAssertEqual(both.from(["3", "4"]).right, 34)
		XCTAssertNil(both.from(["x"]).right)
		
		let left = codec.dimapLeft({ (a: Double) in Int(a) }, { Double($0) })
		XCTAssertEqual(left.to(12).right, "12")
		XCTAssertEqual(left.from("34").right, 34.0)
		
		let right = codec.dimapRight({ (b: [Character]) in String(b) }, { Array($0) })
		XCTAssertEqual(right.to(12).right, ["1", "2"])
		XCTAssertEqual(right.from(["3"]).right, 3)
	}
}
