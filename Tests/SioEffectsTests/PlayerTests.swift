import Foundation
import AVFoundation
import XCTest
import Sio
import SioEffects

/// They don't depend on an audio device: the end of the playback is simulated.
class PlayerTests: XCTestCase {
	/// One minute of silence, so it never finishes by itself during a test.
	private static let silence: Data = {
		let rate: UInt32 = 8000
		let size = rate * 60
		var data = Data()
		
		func append<T: FixedWidthInteger>(_ value: T) {
			withUnsafeBytes(of: value.littleEndian) { data.append(contentsOf: $0) }
		}
		
		data.append(contentsOf: "RIFF".utf8)
		append(36 + size)
		data.append(contentsOf: "WAVEfmt ".utf8)
		append(UInt32(16))
		append(UInt16(1)) // PCM
		append(UInt16(1)) // Channels
		append(rate)
		append(rate) // Bytes per second
		append(UInt16(1)) // Bytes per frame
		append(UInt16(8)) // Bits per sample
		data.append(contentsOf: "data".utf8)
		append(size)
		data.append(Data(repeating: 128, count: Int(size)))
		return data
	}()
	
	@MainActor
	private func withResource(_ body: @MainActor (AudioResource) async throws -> Void) async throws {
		let url = FileManager.default.temporaryDirectory
			.appendingPathComponent(UUID().uuidString + ".wav")
		try Self.silence.write(to: url)
		defer { try? FileManager.default.removeItem(at: url) }
		
		try await body(AudioResource(XCTUnwrap(FileURL(url: url))))
	}
	
	@MainActor
	func testInitializersSetTheDelegate() async throws {
		try await withResource { resource in
			let url = resource.url.rawValue
			let players = try [
				AudioPlayer(resource),
				AudioPlayer(contentsOf: url),
				AudioPlayer(contentsOf: url, fileTypeHint: AVFileType.wav.rawValue),
				AudioPlayer(data: Self.silence),
				AudioPlayer(data: Self.silence, fileTypeHint: AVFileType.wav.rawValue)
			]
			
			for player in players {
				var finished: Bool?
				player.playFinished = { finished = $0 }
				player.delegate?.audioPlayerDidFinishPlaying?(player, successfully: true)
				XCTAssertEqual(finished, true)
			}
		}
	}
	
	@MainActor
	func testCreateFailsWithInvalidAudio() async throws {
		let url = try XCTUnwrap(Bundle.module.url(forResource: "Resource", withExtension: "txt"))
		let resource = try AudioResource(XCTUnwrap(FileURL(url: url)))
		
		do {
			_ = try await Player.create.provide(resource).await
			XCTFail("It's not an audio file")
		} catch {}
	}
	
	@MainActor
	func testPlayResolvesWhenItFinishes() async throws {
		try await withResource { resource in
			let player = try await Player.create.provide(resource).await
			player.player.volume = 0
			var finished = 0
			
			player.play.run { finished += 1 }
			XCTAssertEqual(finished, 0)
			
			player.player.stop()
			player.player.audioPlayerDidFinishPlaying(player.player, successfully: true)
			XCTAssertEqual(finished, 1)
		}
	}
	
	@MainActor
	func testCancelStopsPlaying() async throws {
		try await withResource { resource in
			let player = try await Player.create.provide(resource).await
			player.player.volume = 0
			let task = player.play
			
			task.run { XCTFail("Cancelled") }
			task.cancel()
			
			XCTAssertFalse(player.player.isPlaying)
			player.player.audioPlayerDidFinishPlaying(player.player, successfully: true)
		}
	}
}
