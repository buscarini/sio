//
//  SIO+Network.swift
//  SioEffects
//
//  Created by José Manuel Sánchez Peñarroja on 06/12/2019.
//

import Foundation
import Sio

public struct Network {
	public var request: SIO<Request, NetworkError, (Data, HTTPResponse)>
	
	public init(
		request: SIO<Request, NetworkError, (Data, HTTPResponse)> = Default.request
	) {
		self.request = request
	}
	
	// MARK: Defaults
	public enum Default {
		public static var request: SIO<Request, NetworkError, (Data, HTTPResponse)> {
			// The effect can be forked and cancelled from any thread
			let lock = NSLock()
			var tasks: [UUID: URLSessionDataTask] = [:]
			var cancelled = false
			
			return .init({ (request, reject, resolve) in
				guard let urlRequest = try? request.urlRequest() else {
					reject(NetworkError.unknown)
					return
				}
				
				let id = UUID()
				let session = URLSession(configuration: .default)
				let task = session.dataTask(with: urlRequest) { (data, response, error) in
					lock.withLock { tasks[id] = nil }
					
					guard let response = response as? HTTPURLResponse else {
						reject(NetworkError.unknown)
						return
					}
					
					let httpResponse = HTTPResponse.init(
						responseCode: .init(rawValue: response.statusCode),
						url: response.url ?? request.url.rawValue,
						headerFields: response.allHeaderFields
					)
					
					if let data = data, request.successCodes.contains(response.statusCode) {
						resolve((data, httpResponse))
					}
					else {
						reject(NetworkError.response(httpResponse, error, data))
					}
				}

				// Sessions are never released unless they are invalidated
				session.finishTasksAndInvalidate()
				
				let proceed: Bool = lock.withLock {
					guard cancelled == false else { return false }
					tasks[id] = task
					return true
				}
				
				if proceed {
					task.resume()
				}
				else {
					task.cancel()
				}
			}, cancel: {
				let running: [URLSessionDataTask] = lock.withLock {
					cancelled = true
					defer { tasks = [:] }
					return Array(tasks.values)
				}
				
				running.forEach { $0.cancel() }
			})
		}
	}
}
