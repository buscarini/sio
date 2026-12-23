# Sio — Agent Guidance

## Commands

- **Build:** `swift build`
- **Test all:** `swift test`
- **Single target:** `swift test --filter <TargetName>` (e.g. `SioCodecTests`)
- **Single test:** `swift test --filter testCancellation`

CI runs `swift build -v && swift test -v` on `macOS-latest` via `.github/workflows/swift.yml`.

## Package structure (SPM, tools-version 5.10)

Six library products in `Package.swift`.

| Product | Sources | Tests | Notes |
|---|---|---|---|
| `Sio` | `Sources/Sio/` | `SioTests` | Core — `SIO<R, E, A>` type |
| `SioCodec` | `Sources/SioCodec/` | `SioCodecTests` | Bidirectional codecs (JSON, Base64, dates, etc.) |
| `SioValueStore` | `Sources/SioValueStore/` | `SioValueStoreTests` | Typed value storage (+UserDefaults) |
| `SioIValueStore` | `Sources/SioIValueStore/` | `SioIValueStoreTests` | Indexed variant of ValueStore |
| `SioEffects` | `Sources/SioEffects/` | `SioEffectsTests` | Console, FS, Random, Date, Audio |
| `SioNetwork` | `Sources/SioNetwork/` | `SioNetworkTests` | HTTP requests, snapshot-tested |

`Sources/Animations/` exists but is **not** wired into SPM products.

Dependencies: `combine-schedulers` (from pointfreeco), `swift-snapshot-testing` (SioNetworkTests only).

## Core type & aliases

`SIO<R, E, A>` — a typed effect with Requirements, Error, Success.

Convenience aliases (`Sources/Sio/SIO+Typealias.swift`):

```swift
typealias UIO<A>   = SIO<Void, Never, A>
typealias IO<E, A>  = SIO<Void, E, A>
typealias TaskR<R, A> = SIO<R, Error, A>
@available(*, deprecated, message: "Use an explicit name instead...")
typealias Task<A>   = SIO<Void, Error, A>
```

`Task` is **deprecated** — avoid using it. Use `IO`, `UIO`, or an explicit type instead.

## Testing quirks

- Uses XCTest (classic `XCTestCase` subclass style, **not** the new Swift Testing `@Suite`/`@Test`).
- Tests rely on `XCTestExpectation` + `waitForExpectations`. Many tests use `DispatchQueue.test` (from `CombineSchedulers`) to control time synchronously.
- Custom `.assert(value:, scheduler:)` and `.assertErr(error:, scheduler:)` helpers on `SIO where R == Void` (defined in `Tests/SioTests/Sio+Tests.swift`). These `fork` the effect, advance the scheduler, and wait on an expectation.
- Snapshot testing via `assertSnapshot(matching:as: .dump)` in `SioNetworkTests` (stores in `Tests/SioNetworkTests/__Snapshots__/`).
- `SioEffectsTests` includes a copied resource file (`Resource.txt`).
- `TestScheduler.swift` and `ImmediateScheduler.swift` in Sources/Sio/ are **commented out** (dead code — not part of the build).

## Deprecated / dead code

- `Task` typealias — deprecated due to Swift concurrency naming collision.
- `TestScheduler` / `ImmediateScheduler` — commented out. The project uses `CombineSchedulers`' `DispatchQueue.test` instead.
- `Sio.xcodeproj` / `Sio.xcworkspace` / `Sio.podspec` etc. exist but the canonical build is **SPM**.

## Conversions cheat sheet

Documented in `conversions.md`:

| Transform | Method |
|---|---|
| `SIO<Void, E, A> → SIO<R, E, A>` | `.require(R.self)` |
| `SIO<R, E, A> → SIO<Void, E, A>` | `.provide(r)` |
| `SIO<R, E, A> → SIO<R, Never, A?>` | `.optional()` |
| `SIO<R, E, A> → SIO<R, Never, A>` | `.catch(a)` |
| `SIO<R, E, A> → SIO<R, Never, Result<A, E>>` | `.result()` |
| `SIO<R, E, A> → SIO<R, E, Void>` | `.discard` (or `.void`) |
