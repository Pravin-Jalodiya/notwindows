import AppKit
import Testing
@testable import notwindows

private func app(_ name: String, type: String = "Game", systems: String? = "windows", mac: String = "", release: String? = "released") -> VDF.Value {
    var common: [(key: String, value: VDF.Value)] = [("name", .string(name)), ("type", .string(type)), ("osextended", .string(mac))]
    if let systems { common.append(("oslist", .string(systems))) }
    if let release { common.append(("ReleaseState", .string(release))) }
    return .object([("common", .object(common))])
}

/// Puts apps into a Steam's files, with a picture for each. `split` writes them the way clients since December 2026 do.
private func addAccount(_ apps: [UInt32: VDF.Value], split: Bool = true, in prefix: URL) throws {
    let cache = "drive_c/Program Files (x86)/Steam/appcache/"
    for (id, _) in apps { try makeFile(cache + (split ? "librarycache/\(id)/library_600x900.jpg" : "librarycache/\(id)_library_600x900.jpg"), in: prefix) }
    let list = apps.sorted { $0.key < $1.key }.map { (id: $0.key, info: $0.value) }
    try makeFile(cache + (split ? "appinfo/appinfo_00.vdf" : "appinfo.vdf"), in: prefix,
                 contents: TestAppInfo.build(magic: split ? 0x0756_442A : 0x0756_4429, apps: list))
}

struct SteamAccountTests {
    @Test(arguments: [true, false])
    func listsOnlyGamesForWindows(split: Bool) throws {
        let prefix = try temporaryFolder()
        try makeFile("drive_c/Program Files (x86)/Steam/Steam.exe", in: prefix)
        try addAccount([10: app("Zebra"), 20: app("Ant", systems: "windows,macos", mac: "macos64"), 30: app("Ant Soundtrack", type: "Music"),
                        40: app("More Ants", type: "DLC"), 50: app("Ant Demo", type: "demo"), 60: app("Proton", type: "Tool"),
                        70: app("Mac Only", systems: "macos", mac: "macosapplesilicon"), 80: app("Not Out Yet", release: "prerelease"),
                        90: app("Ancient", systems: nil, release: nil)], split: split, in: prefix)
        try makeFile("drive_c/Program Files (x86)/Steam/appcache/librarycache/assetcache.vdf", in: prefix)
        let account = SteamAccount.read(launcherID: UUID(), prefix: prefix, knownAppIDs: [10])
        #expect(account.games.map(\.name) == ["Ancient", "Ant", "Zebra"])
        #expect(account.games.filter(\.isInstalling).map(\.id) == [10])
        #expect(account.macVersions == [20, 70])
    }

    @Test func countsOnlyMacVersionsThatStillRun() {
        #expect(SteamAccount.hasMacVersion(app("A", systems: "windows,macos,linux", mac: "macos64")))
        #expect(SteamAccount.hasMacVersion(app("A", systems: "windows,macos", mac: "macosapplesilicon,macosnotarized")))
        // 32-bit, like Team Fortress 2's.
        #expect(!SteamAccount.hasMacVersion(app("A", systems: "windows,macos,linux")))
        #expect(!SteamAccount.hasMacVersion(app("A", systems: "windows", mac: "macos64")))
    }

    @Test func anEmptyPrefixHasNoAccount() throws {
        #expect(SteamAccount.read(launcherID: UUID(), prefix: try temporaryFolder(), knownAppIDs: []) == SteamAccount())
    }
}

extension LibraryTests {
    @Suite(.serialized)
    @MainActor
    struct NotInstalledTests {
        let fake: FakeWine
        var library: GameLibrary { fake.library }

        init() throws { fake = try FakeWine() }

        private func sync(_ steam: Game) async throws {
            let before = library.steamAccounts[steam.id]
            library.syncSteamLibrary(steam.id, announce: false)
            #expect(await fake.wait { library.steamAccounts[steam.id] != before })
        }

        @Test func leavesOutWhatIsInstalled() async throws {
            let (steam, racer) = try fake.addSteam()
            #expect(library.notInstalled.isEmpty)
            try makeFile("drive_c/Program Files (x86)/Steam/steamapps/appmanifest_7.acf", in: steam.prefixURL,
                         contents: Data(#""AppState" { "appid" "7" "name" "Racer" "installdir" "racer" "StateFlags" "4" }"#.utf8))
            try addAccount([7: app("Racer", systems: "windows,macos", mac: "macos64"), 8: app("Runner")], in: steam.prefixURL)
            try await sync(steam)
            #expect(library.notInstalled.map(\.name) == ["Runner"])
            #expect(library.hasMacVersion(racer))
            library.update(racer.id) { $0.libraryStatus = .uninstalled }
            #expect(library.notInstalled.map(\.name) == ["Racer", "Runner"])
        }

        @Test func listsAGameOfTwoAccountsOnce() async throws {
            let (first, _) = try fake.addSteam()
            let (second, _) = try fake.addSteam()
            try addAccount([8: app("Runner")], in: first.prefixURL)
            try addAccount([8: app("Runner"), 9: app("Alpine")], in: second.prefixURL)
            try await sync(first)
            try await sync(second)
            #expect(library.notInstalled.map(\.name) == ["Alpine", "Runner"])
            #expect(library.notInstalled.first { $0.id == 9 }?.launcherID == second.id)
        }

        @Test func installsThroughSteam() async throws {
            let (steam, _) = try fake.addSteam()
            try addAccount([8: app("Runner")], in: steam.prefixURL)
            try await sync(steam)
            let runner = try #require(library.notInstalled.first)
            library.install(runner)
            #expect(await fake.wait { library.state(of: steam.id).isRunning })
            // Nothing is asked of Steam until it's signed in.
            #expect(library.steamInstallTasks[8] != nil && !fake.calls(steam).contains { $0.contains("steam://install") })
            // The install goes on in Steam's window, so it isn't started without one.
            #expect(!fake.calls(steam).contains { $0.contains("-silent") })
            try fake.logOn(steam)
            #expect(await fake.wait { fake.calls(steam).contains { $0.hasSuffix("steam://install/8") } })
            #expect(await fake.wait { library.steamInstallTasks.isEmpty })
            library.stop(steam.id, force: true)
            #expect(await fake.wait { library.state(of: steam.id) == .idle })
        }

        @Test func cancellingAnInstallLeavesSteamRunning() async throws {
            let (steam, _) = try fake.addSteam()
            let runner = SteamOwnedGame(id: 8, name: "Runner", launcherID: steam.id, prefix: steam.prefixURL, hasMacVersion: false)
            library.install(runner)
            #expect(await fake.wait { library.state(of: steam.id).isRunning })
            library.cancelInstall(runner)
            #expect(await fake.wait { library.steamInstallTasks.isEmpty })
            #expect(library.state(of: steam.id).isRunning && library.alert == nil)
            library.install(runner)
            library.stop(steam.id, force: true)
            #expect(await fake.wait { library.alert?.message == "Runner needs Steam to install." })
        }
    }
}
