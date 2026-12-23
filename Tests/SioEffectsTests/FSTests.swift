import Foundation
import XCTest
import Sio
import SioEffects

class FSTests: XCTestCase {
	private let fs = FS()
	private var root: URL!
	
	override func setUpWithError() throws {
		root = FileManager.default.temporaryDirectory
			.appendingPathComponent(UUID().uuidString, isDirectory: true)
		try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
	}
	
	override func tearDownWithError() throws {
		try FileManager.default.removeItem(at: root)
	}
	
	private func file(_ name: String) throws -> FileURL {
		try XCTUnwrap(FileURL(url: root.appendingPathComponent(name, isDirectory: false)))
	}
	
	private func exists(_ url: FileURL) -> Bool {
		FileManager.default.fileExists(atPath: url.rawValue.path)
	}
	
	func testWriteAndRead() async throws {
		let url = try file("a")
		
		let written = try await fs.writeFile(Data("hi".utf8), url).await
		XCTAssertEqual(written, url)
		
		let data = try await fs.readFile(url).await
		XCTAssertEqual(data, Data("hi".utf8))
	}
	
	func testReadMissingFile() async throws {
		let url = try file("missing")
		
		do {
			_ = try await fs.readFile(url).await
			XCTFail("Should fail")
		} catch {
			XCTAssertEqual((error as NSError).domain, NSCocoaErrorDomain)
		}
	}
	
	func testCopyMoveLinkAndRemove() async throws {
		let (a, b, c, d) = try (file("a"), file("b"), file("c"), file("d"))
		_ = try await fs.writeFile(Data("hi".utf8), a).await
		
		try await fs.copy(a.rawValue, b.rawValue).await
		XCTAssert(exists(a) && exists(b))
		
		try await fs.move(b.rawValue, c.rawValue).await
		XCTAssert(exists(b) == false && exists(c))
		
		try await fs.link(c.rawValue, d.rawValue).await
		let linked = try await fs.readFile(d).await
		XCTAssertEqual(linked, Data("hi".utf8))
		
		try await fs.removeFile(a).await
		XCTAssertFalse(exists(a))
		
		let names = try await fs.lsDir(root).await.map(\.lastPathComponent)
		XCTAssertEqual(names.sorted(), ["c", "d"])
	}
	
	func testCreateFileDir() async throws {
		let url = try file("x/y/file")
		
		do {
			_ = try await fs.createFileDir(at: url, createIntermediate: false).await
			XCTFail("The intermediate folder doesn't exist")
		} catch {}
		
		let created = try await fs.createFileDir(at: url, createIntermediate: true).await
		XCTAssertEqual(created, url)
		
		// It creates only the folder
		XCTAssertFalse(exists(url))
		_ = try await fs.writeFile(Data(), url).await
		XCTAssert(exists(url))
	}
	
	func testMarkSkipBackup() async throws {
		let url = try file("a")
		_ = try await fs.writeFile(Data(), url).await
		try await fs.markSkipBackup(url.rawValue).await
		
		let fresh = URL(fileURLWithPath: url.rawValue.path)
		let values = try fresh.resourceValues(forKeys: [.isExcludedFromBackupKey])
		XCTAssertEqual(values.isExcludedFromBackup, true)
	}
}
