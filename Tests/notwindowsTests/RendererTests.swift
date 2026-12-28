import Foundation
import Testing
@testable import notwindows

/// A session of `minutes` at `rate`, whose slowest moments ran at `slowest`.
private func result(_ renderer: String, _ rate: Double, slowest: Double? = nil, minutes: Double = 5, limit: Int? = nil, retina: Bool? = nil, day: Double = 0) -> PerformanceRecord {
    var record = PerformanceRecord(start: Date(timeIntervalSince1970: 1_766_000_000 + day * 86_400), renderer: renderer, frameLimit: limit, isRetina: retina)
    record.frameRate.add(rate, for: minutes * 60)
    record.slowestRate = slowest
    return record
}

struct RendererChoiceTests {
    private func names(_ api: GraphicsAPI?, is64Bit: Bool? = true, measured: String? = nil) -> [String] {
        RendererChoice.fitting(api: api, is64Bit: is64Bit, measured: measured).map(\.name)
    }

    @Test func offersOnlyWhatCanDrawTheGame() {
        #expect(names(.d3d11) == ["DXMT", "DXVK", "D3DMetal"])
        #expect(names(.d3d11, is64Bit: false) == ["DXMT", "DXVK"])
        #expect(names(.d3d10) == ["DXMT", "DXVK"])
        #expect(names(.d3d12) == ["D3DMetal"] && names(.d3d12, measured: "D3DMetal") == ["D3DMetal"])
        #expect(names(.d3d9) == ["D9VK", "WineD3D"] && names(.d3d8, measured: "WineD3D") == ["D9VK", "WineD3D"])
        #expect(names(.openGL).isEmpty && names(.vulkan).isEmpty && names(nil).isEmpty)
        // A launcher's program can say something else than what then draws the game.
        #expect(names(.d3d9, measured: "DXMT") == ["DXMT", "DXVK", "D3DMetal"])
        #expect(names(nil, measured: "D9VK") == ["D9VK", "WineD3D"])
    }

    @Test func changesOnlyItsOwnSetting() {
        var settings = GameSettings()
        let before = settings
        RendererChoice.direct3D(.d3dmetal).apply(to: &settings)
        #expect(settings.direct3DBackend == .d3dmetal && settings.direct3D9Backend == before.direct3D9Backend)
        #expect(RendererChoice.direct3D(.d3dmetal).isUsed(by: settings) && !RendererChoice.direct3D(.dxmt).isUsed(by: settings))
    }
}

struct RendererVerdictTests {
    private let modern = RendererChoice.fitting(api: .d3d11, is64Bit: true, measured: nil)

    @Test func namesTheFasterOne() throws {
        let verdict = try #require(RendererVerdict([result("DXMT", 56), result("DXVK", 40), result("D3DMetal", 64)], among: modern))
        #expect(verdict.kind == .faster)
        #expect(verdict.text == "D3DMetal was faster: 64 fps instead of 56 with DXMT.")
    }

    @Test func looksAtTheSlowestFramesWhenTheRatesAreLevel() throws {
        // As when the display holds both to its own rate.
        let smoother = try #require(RendererVerdict([result("DXMT", 60, slowest: 41), result("D3DMetal", 59.6, slowest: 52)], among: modern))
        #expect(smoother.text == "D3DMetal was smoother: its slowest 1% ran at 52 fps instead of 41 with DXMT.")
        #expect(RendererVerdict([result("DXMT", 60, slowest: 50), result("D3DMetal", 59, slowest: 52)], among: modern)?.kind == .equal)
        #expect(RendererVerdict([result("DXMT", 60, slowest: 50), result("D3DMetal", 59)], among: modern)?.kind == .equal, "one doesn't report it")
        // One that is far behind doesn't get in between.
        #expect(RendererVerdict([result("DXMT", 60, slowest: 50), result("DXVK", 30, slowest: 29), result("D3DMetal", 59, slowest: 40)], among: modern)?.other.renderer == "D3DMetal")
    }

    @Test func saysNothingWithoutAFairComparison() {
        #expect(RendererVerdict([], among: modern) == nil)
        #expect(RendererVerdict([result("DXMT", 56)], among: modern) == nil)
        #expect(RendererVerdict([result("DXMT", 30, limit: 30), result("D3DMetal", 64)], among: modern) == nil)
        #expect(RendererVerdict([result("DXMT", 30, retina: true, day: 1), result("D3DMetal", 64)], among: modern) == nil)
        #expect(RendererVerdict([result("DXMT", 56), result("D3DMetal", 64, minutes: 0.5)], among: modern) == nil)
        // A launcher's result isn't one of the game.
        #expect(RendererVerdict([result("DXMT", 56), result("D9VK", 64)], among: modern) == nil)
        // WineD3D has no limit, so having one set makes no difference to it.
        let older = RendererChoice.fitting(api: .d3d9, is64Bit: false, measured: nil)
        #expect(RendererVerdict([result("WineD3D", 40, limit: 60), result("D9VK", 64)], among: older)?.best.renderer == "D9VK")
    }
}

extension LibraryTests {
    @Suite(.serialized)
    @MainActor
    struct RendererTrialTests {
        let fake: FakeWine
        var library: GameLibrary { fake.library }

        init() throws { fake = try FakeWine() }

        @Test func triesARendererOnce() async throws {
            let game = try fake.addGame("Tried")
            #expect(game.settings.direct3DBackend == .dxmt)
            library.play(game.id, trying: .direct3D(.d3dmetal))
            #expect(await fake.wait { library.state(of: game.id).isRunning })
            #expect(library.heartbeats[game.id]?.setup?.settings.direct3DBackend == .d3dmetal)
            #expect(try String(contentsOf: game.lastLogURL, encoding: .utf8).contains("d3dmetal"))
            #expect(library.game(game.id)?.settings.direct3DBackend == .dxmt)
            library.stop(game.id)
            #expect(await fake.wait { library.state(of: game.id) == .idle })
            #expect(library.game(game.id)?.lastSession?.triedRenderer == "D3DMetal")

            library.play(game.id)
            #expect(await fake.wait { library.state(of: game.id).isRunning })
            #expect(library.heartbeats[game.id]?.setup?.settings.direct3DBackend == .dxmt)
            library.stop(game.id)
            #expect(await fake.wait { library.state(of: game.id) == .idle })
            #expect(library.game(game.id)?.lastSession?.triedRenderer == nil)
        }

        @Test func aTryLeavesTheKnownGoodSetupAlone() throws {
            let game = try fake.addGame("Kept")
            func play(_ duration: TimeInterval, exit: Int32 = 0, trying renderer: String?) {
                var setup = KnownGoodSetup(game: library.game(game.id)!)
                if renderer != nil { setup.settings.direct3DBackend = .d3dmetal }
                var heartbeat = SessionHeartbeat.starting(at: Date(), setup: setup)
                heartbeat.triedRenderer = renderer
                library.recordSession(PlaySession(start: Date(), duration: duration, exitCode: exit), heartbeat: heartbeat, for: game.id, announce: false)
            }
            play(600, trying: "D3DMetal")
            #expect(library.game(game.id)?.knownGood == nil)
            play(600, trying: nil)
            #expect(library.game(game.id)?.isKnownGood == true)
            play(600, trying: "D3DMetal")
            #expect(library.game(game.id)?.isKnownGood == true)
            // Failing at once with another renderer isn't a problem with the game.
            play(2, exit: 1, trying: "D3DMetal")
            #expect(library.game(game.id)?.lastSession?.isQuickCrash == false)
            #expect(library.attention(library.game(game.id)!) == nil)
            play(2, exit: 1, trying: nil)
            #expect(library.game(game.id)?.lastSession?.isQuickCrash == true)
        }
    }
}
