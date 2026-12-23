//
//  FSUtilsTests.swift
//  SioEffectsTests
//
//  Created by José Manuel Sánchez Peñarroja on 02/06/2020.
//

import Foundation
import Sio
import SioEffects
import XCTest

class FSUtilsTests: XCTestCase {
	func testReadBundleString() async throws {
		let value = try await FS()
			.readStr(.module, name: "Resource", extension: "txt")
			.await
		
		XCTAssertEqual(value.trimmingCharacters(in: .whitespacesAndNewlines), "hello")
	}
	
	func testReadMissingResource() async {
		do {
			_ = try await FS().read(.module, name: "Missing", extension: "txt").await
			XCTFail("Should fail")
		} catch {
			XCTAssertEqual((error as NSError).code, NSFileReadNoSuchFileError)
		}
	}
	
	func testReadInvalidString() async {
		let fs = FS(readFile: { _ in .of(Data([0xFF, 0xFE, 0xFD])) })
		
		do {
			_ = try await fs.readStr(.module, name: "Resource", extension: "txt").await
			XCTFail("Should fail")
		} catch {
			XCTAssertEqual((error as NSError).code, NSFileReadUnknownStringEncodingError)
		}
	}
	
	func testAudioResource() async throws {
		let resource = try await AudioResource
			.resource("Resource", extension: "txt", bundle: .module)
			.constError(SIOError.empty)
			.await
		
		XCTAssertEqual(resource.url.rawValue.lastPathComponent, "Resource.txt")
	}
}
