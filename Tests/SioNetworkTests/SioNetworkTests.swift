
import Foundation
import XCTest
import Network

import Sio
import SioEffects
import SioCodec
import SioNetwork

import SnapshotTesting

class SIONetworkTests: XCTestCase {
	func testGet() {
		let urlString = "https://postman-echo.com/get"
		
		let req = SioNetwork.Network()
			.getRequest(urlString)
			
		XCTAssertNotNil(req)
		XCTAssertEqual(req?.url.rawValue.absoluteString, urlString)
		XCTAssertEqual(req?.method, .get)
		XCTAssertEqual(req?.successCodes, 200..<300)
	}
	
	func testSnapshotGet() {
		let urlString = "https://postman-echo.com/get"
		
		let req = SioNetwork.Network()
			.getRequest(urlString)

		assertSnapshot(matching: req, as: .dump)
	}
	
	private func request(
		_ method: HTTPMethod = .post,
		query: [URLQueryItem] = [],
		body: RequestParameters = .empty
	) -> Request {
		Request(
			method: method,
			url: RemoteURL("https://example.com/path?a=1")!,
			cachePolicy: .useProtocolCachePolicy,
			timeout: 5,
			headers: ["X-Test": "yes"],
			successCodes: 200..<300,
			queryParams: RequestParameters(items: query, encoding: .url),
			bodyParams: body
		)
	}
	
	func testURLRequestMethodHeadersAndQuery() throws {
		let result = try request(query: [URLQueryItem(name: "b", value: "x y")]).urlRequest()
		
		XCTAssertEqual(result.httpMethod, "POST")
		XCTAssertEqual(result.value(forHTTPHeaderField: "X-Test"), "yes")
		XCTAssertEqual(result.url?.absoluteString, "https://example.com/path?a=1&b=x%20y")
		XCTAssertNil(result.httpBody)
	}
	
	func testURLRequestFormBody() throws {
		let items = [URLQueryItem(name: "a", value: "1&2"), URLQueryItem(name: "b", value: "x+y")]
		let result = try request(body: .init(items: items, encoding: .url)).urlRequest()
		
		XCTAssertEqual(result.httpBody.map { String(decoding: $0, as: UTF8.self) }, "a=1%262&b=x%2By")
		XCTAssertEqual(result.value(forHTTPHeaderField: "Content-Type"), "application/x-www-form-urlencoded")
	}
	
	func testURLRequestJSONBody() throws {
		let items = [URLQueryItem(name: "a", value: "1")]
		let result = try request(body: .init(items: items, encoding: .json)).urlRequest()
		
		XCTAssertEqual(result.httpBody.map { String(decoding: $0, as: UTF8.self) }, "{\"a\":\"1\"}")
		XCTAssertEqual(result.value(forHTTPHeaderField: "Content-Type"), "application/json")
	}
	
	/// Uses a closed local port, to check the whole flow without a real server.
	func testDefaultRequestFailsWithoutConnection() {
		let finish = expectation(description: "finish")
		
		SioNetwork.Network().get("http://127.0.0.1:1/").fork({ _ in
			finish.fulfill()
		}, { _ in
			XCTFail("Should fail")
		})
		
		wait(for: [finish], timeout: 10)
	}
	
	/// Runs a request against a local server that always answers with `status`.
	private func response(status: Int) throws -> Either<NetworkError, (Data, HTTPResponse)>? {
		let listener = try NWListener(using: .tcp, on: .any)
		defer { listener.cancel() }
		
		let ready = expectation(description: "ready")
		listener.stateUpdateHandler = { state in
			if case .ready = state { ready.fulfill() }
		}
		listener.newConnectionHandler = { connection in
			connection.start(queue: .global())
			connection.receive(minimumIncompleteLength: 1, maximumLength: 65536) { _, _, _, _ in
				let answer = "HTTP/1.1 \(status) Status\r\nContent-Length: 4\r\nConnection: close\r\n\r\nbody"
				connection.send(content: Data(answer.utf8), completion: .contentProcessed { _ in
					connection.cancel()
				})
			}
		}
		listener.start(queue: .global())
		wait(for: [ready], timeout: 5)
		
		let port = try XCTUnwrap(listener.port).rawValue
		let finish = expectation(description: "finish")
		var result: Either<NetworkError, (Data, HTTPResponse)>?
		
		SioNetwork.Network().get("http://127.0.0.1:\(port)/").either().run { value in
			result = value
			finish.fulfill()
		}
		wait(for: [finish], timeout: 10)
		
		return result
	}
	
	func testSuccessCodesResolve() throws {
		for status in [200, 299] {
			let (data, response) = try XCTUnwrap(self.response(status: status)?.right)
			XCTAssertEqual(response.responseCode.rawValue, status)
			XCTAssertEqual(String(decoding: data, as: UTF8.self), "body")
		}
	}
	
	func testOtherCodesFailWithTheResponse() throws {
		for status in [300, 404, 500] {
			guard case let .response(response, error, data)? = try self.response(status: status)?.left else {
				XCTFail("\(status) should fail with the response")
				continue
			}
			
			XCTAssertEqual(response.responseCode.rawValue, status)
			XCTAssertNil(error)
			XCTAssertEqual(data.map { String(decoding: $0, as: UTF8.self) }, "body")
		}
	}
	
	func testGetCreation() throws {
		let url = try XCTUnwrap(RemoteURL("https://example.com/path"))
		let request = Request.get(url, [URLQueryItem(name: "a", value: "1")])
		
		XCTAssertEqual(request.successCodes, 200..<300)
		
		let result = try request.urlRequest()
		XCTAssertEqual(result.httpMethod, "GET")
		XCTAssertEqual(result.url?.absoluteString, "https://example.com/path?a=1")
	}
	
	func testRemoteURLRejectsFiles() {
		XCTAssertNil(RemoteURL("file:///tmp/file"))
	}
	
	func testInvalidURLFails() {
		var failed = false
		SioNetwork.Network().get("file:///tmp/file").fork({ _ in failed = true }, { _ in })
		XCTAssert(failed)
	}
	
	func testCustomEncoding() throws {
		let encoding = ParametersEncoding.other { request, params in
			var result = request
			result.setValue(params["a"] as? String, forHTTPHeaderField: "X-Param")
			return result
		}
		let items = [URLQueryItem(name: "a", value: "1")]
		
		let body = try request(body: .init(items: items, encoding: encoding)).urlRequest()
		XCTAssertEqual(body.value(forHTTPHeaderField: "X-Param"), "1")
		XCTAssertNil(body.httpBody)
		
		var query = request()
		query.queryParams = .init(items: items, encoding: encoding)
		XCTAssertEqual(try query.urlRequest().value(forHTTPHeaderField: "X-Param"), "1")
	}
	
	func testParametersEncodingEquality() {
		let other = ParametersEncoding.other { request, _ in request }
		
		XCTAssertEqual(ParametersEncoding.url, .url)
		XCTAssertNotEqual(ParametersEncoding.url, .json)
		XCTAssertNotEqual(other, .json)
		XCTAssertEqual(Set([ParametersEncoding.url, .json, other, .url, .json, other]).count, 3)
	}
	
	func testCancelledRequestDoesntFinish() {
		let finish = expectation(description: "finish")
		finish.isInverted = true
		
		let task = SioNetwork.Network().get("http://127.0.0.1:1/")
		task.fork({ _ in finish.fulfill() }, { _ in finish.fulfill() })
		task.cancel()
		
		wait(for: [finish], timeout: 0.3)
	}
}
