//
//  Request.swift
//  SioEffects
//
//  Created by José Manuel Sánchez Peñarroja on 06/12/2019.
//

import Foundation

public struct Request: Equatable {
	public var method: HTTPMethod
	public var url: RemoteURL
	public var cachePolicy: URLRequest.CachePolicy
	public var timeout: TimeInterval
	public var headers: [String: String]?
	public var successCodes: Range<Int>
	public var queryParams: RequestParameters
	public var bodyParams: RequestParameters
	
	public init(
		method: HTTPMethod,
		url: RemoteURL,
		cachePolicy: URLRequest.CachePolicy,
		timeout: TimeInterval,
		headers: [String: String]?,
		successCodes: Range<Int>,
		queryParams: RequestParameters,
		bodyParams: RequestParameters
	) {
		self.method = method
		self.url = url
		self.cachePolicy = cachePolicy
		self.timeout = timeout
		self.headers = headers
		self.successCodes = successCodes
		self.queryParams = queryParams
		self.bodyParams = bodyParams
	}
}

public extension Request {
	func urlRequest() throws -> URLRequest {
		var result = URLRequest(
			url: self.url.rawValue,
			cachePolicy: self.cachePolicy,
			timeoutInterval: self.timeout
		)
		
		result.httpMethod = self.method.rawValue.uppercased()
		
		self.headers?.forEach { name, value in
			result.setValue(value, forHTTPHeaderField: name)
		}
		
		return try self.bodyParams.addToBody(
			self.queryParams.addToQuery(result)
		)
	}
}

private extension RequestParameters {
	var dictionary: [String: Any] {
		Dictionary(
			items.map { ($0.name, $0.value as Any? ?? NSNull()) },
			uniquingKeysWith: { _, last in last }
		)
	}
	
	func addToQuery(_ request: URLRequest) throws -> URLRequest {
		guard items.isEmpty == false else {
			return request
		}
		
		if case let .other(encode) = encoding {
			return try encode(request, dictionary)
		}
		
		guard
			let url = request.url,
			var components = URLComponents(url: url, resolvingAgainstBaseURL: true)
		else {
			throw URLError(.badURL)
		}
		
		components.queryItems = (components.queryItems ?? []) + items
		
		var result = request
		result.url = components.url
		return result
	}
	
	func addToBody(_ request: URLRequest) throws -> URLRequest {
		guard items.isEmpty == false else {
			return request
		}
		
		var result = request
		let contentType: String
		
		switch encoding {
			case .url:
				contentType = "application/x-www-form-urlencoded"
				result.httpBody = Data(formEncoded.utf8)
			case .json:
				contentType = "application/json"
				result.httpBody = try JSONSerialization.data(withJSONObject: dictionary)
			case let .other(encode):
				return try encode(request, dictionary)
		}
		
		if result.value(forHTTPHeaderField: "Content-Type") == nil {
			result.setValue(contentType, forHTTPHeaderField: "Content-Type")
		}
		
		return result
	}
	
	var formEncoded: String {
		var allowed = CharacterSet(charactersIn: "a"..."z")
		allowed.insert(charactersIn: "A"..."Z")
		allowed.insert(charactersIn: "0"..."9")
		allowed.insert(charactersIn: "-._*")
		
		let encode = { (string: String) in
			string.addingPercentEncoding(withAllowedCharacters: allowed) ?? ""
		}
		
		return items
			.map { "\(encode($0.name))=\(encode($0.value ?? ""))" }
			.joined(separator: "&")
	}
}
