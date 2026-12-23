import Foundation
import XCTest
import Sio
import SioEffects

class ConsoleTests: XCTestCase {
	func testMock() {
		let console = Console.mock("line")
		
		console.getLine().assert("line", scheduler: nil)
		console.printLine("ignored").assert({ _ in true }, scheduler: nil)
	}
	
	func testDefaultPrintLineResolves() {
		Console.default.printLine("printed by ConsoleTests")
			.assert({ _ in true }, scheduler: nil)
	}
	
	func testCustom() {
		var printed: [String] = []
		let console = Console(
			printLine: { line in .effect { _ in printed.append(line) } },
			getLine: { .rejected(.empty) }
		)
		
		console.printLine("a").runForget()
		XCTAssertEqual(printed, ["a"])
		console.getLine().assertErr(.empty, scheduler: nil)
	}
	
	func testDefaultDateIsEvaluatedOnEachRun() {
		let effect = Dates().date
		var dates: [Date] = []
		
		let before = Date()
		effect.run { dates.append($0) }
		Thread.sleep(forTimeInterval: 0.01)
		effect.run { dates.append($0) }
		
		XCTAssertEqual(dates.count, 2)
		XCTAssertGreaterThanOrEqual(dates[0], before)
		XCTAssertGreaterThan(dates[1], dates[0])
	}
}
