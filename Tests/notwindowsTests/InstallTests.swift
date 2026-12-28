import AppKit
import Testing
@testable import notwindows

struct SetupFileTests {
    @Test func recognisesInstallersByName() {
        func isSetup(_ name: String) -> Bool { SetupFile.isSetup(URL(fileURLWithPath: "/nowhere/\(name)")) }
        for name in ["setup.exe", "SteamSetup.exe", "setup_the_witcher_1.0_(64bit).exe", "Install.exe", "vlcsetup.exe", "GameInstaller.exe",
                     "setup64.exe", "game.msi", "game.zip", "disc.ISO"] {
            #expect(isSetup(name), "\(name)")
        }
        for name in ["game.exe", "Hades.exe", "unins000.exe", "Uninstall.exe", "uninstaller.exe", "start.bat", "Setup.lnk", "SetupMaster3000.com"] {
            #expect(!isSetup(name), "\(name)")
        }
    }

    @Test func aProgramInAPrefixIsInstalledAlready() throws {
        let prefix = try temporaryFolder()
        try makeFile("system.reg", in: prefix)
        #expect(!SetupFile.isSetup(try makeFile("drive_c/Games/Old/setup.exe", in: prefix)))
    }

    @Test func keepsArchivesInTheirFolder() async throws {
        #expect(["Game/bin/game.exe", "a..b/c", "..."].allSatisfy(SetupFile.isSafe))
        #expect(!["/etc/hosts", "../up", "a/../../up", #"a\..\..\up"#, #"C:\Windows\x"#, #"\\server\x"#].contains(where: SetupFile.isSafe))

        let folder = try temporaryFolder()
        try makeFile("inside/game.exe", in: folder)
        try makeFile("outside.txt", in: folder)
        let archive = folder.appendingPathComponent("bad.zip")
        _ = try await ProcessRunner.output(URL(fileURLWithPath: "/usr/bin/tar"),
                                           ["-P", "--format", "zip", "-cf", archive.path, "-C", folder.appendingPathComponent("inside").path, "game.exe", "../outside.txt"])
        let target = folder.appendingPathComponent("target")
        await #expect(throws: SetupFile.Problem.self) { try await SetupFile.unpack(archive, into: target) }
        #expect(!target.exists)
    }

    @Test func findsADiscsInstaller() async throws {
        let disc = try temporaryFolder()
        try makeFile("AUTORUN.INF", in: disc, contents: Data("[autorun]\r\nicon=game.ico\r\nOpen = Bin\\Start.exe /auto\r\n".utf8))
        try makeFile("bin/start.exe", in: disc)
        try makeFile("setup.exe", in: disc)
        #expect(SetupFile.installer(in: disc)?.lastPathComponent == "start.exe")
        try makeFile("AUTORUN.INF", in: disc, contents: Data("[autorun]\nopen=..\\up.exe\n".utf8))
        #expect(SetupFile.installer(in: disc)?.lastPathComponent == "setup.exe")

        let image = try temporaryFolder().appendingPathComponent("disc.iso")
        _ = try await ProcessRunner.output(URL(fileURLWithPath: "/usr/bin/hdiutil"), ["makehybrid", "-iso", "-joliet", "-o", image.path, disc.path])
        let opened = try await SetupFile.openDisc(image)
        #expect(opened.isOurs)
        #expect(SetupFile.installer(in: opened.volume)?.lastPathComponent.lowercased() == "setup.exe")
        // One that is open already belongs to the player, so it stays open.
        let again = try await SetupFile.openDisc(image)
        #expect(!again.isOurs)
        await again.eject()
        #expect(opened.volume.exists)
        await opened.eject()
        #expect(!opened.volume.exists)
    }

    @Test func readsWhatGOGStarts() throws {
        let folder = try temporaryFolder()
        let game = try makeFile("Quest/bin/quest.exe", in: folder), root = folder.appendingPathComponent("Quest")
        func info(_ path: String) -> Data { Data(#"{"playTasks":[{"isPrimary":true,"type":"FileTask","path":"\#(path)"}]}"#.utf8) }
        #expect(InstalledGame.parseGOG(info(#"Bin\\Quest.exe"#), folder: root)?.executable.path == game.path)
        #expect(InstalledGame.parseGOG(info(#"..\\Other\\other.exe"#), folder: root) == nil)
        #expect(InstalledGame.parseGOG(info("missing.exe"), folder: root) == nil)
        #expect(InstalledGame.parseGOG(Data("{broken".utf8), folder: root) == nil)

        try makeFile("Quest/goggame-1.info", in: folder, contents: info(#"bin\\quest.exe"#))
        // Its expansion has a file of its own, with nothing to start.
        try makeFile("Quest/goggame-2.info", in: folder, contents: Data(#"{"playTasks":[]}"#.utf8))
        #expect(InstalledGame.fromGOG(near: [game], in: folder, changedSince: nil)?.executable.path == game.path)
        #expect(InstalledGame.fromGOG(near: [game], in: folder, changedSince: Date().addingTimeInterval(60)) == nil)
        // With two games there it isn't clear which one was meant.
        let other = try makeFile("Other/other.exe", in: folder)
        try makeFile("Other/goggame-3.info", in: folder, contents: info("other.exe"))
        #expect(InstalledGame.fromGOG(near: [game, other], in: folder, changedSince: nil) == nil)
    }

    @Test func knowsWhatAnInstallerJustWrote() throws {
        let folder = try temporaryFolder()
        try makeFile("Games/old/old_x64.exe", in: folder)
        Thread.sleep(forTimeInterval: 0.05)
        let started = Date()
        let new = try makeFile("Games/zzz/new.exe", in: folder)
        // Setting an old modification date takes the creation date with it.
        try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSince1970: 1_000_000_000)], ofItemAtPath: new.path)
        #expect(ExecutableScanner.scan(folder, changedSince: started).first?.url.lastPathComponent == "new.exe")
    }
}

extension LibraryTests {
    @Suite(.serialized)
    @MainActor
    struct InstallTests {
        let fake: FakeWine
        var library: GameLibrary { fake.library }

        init() throws { fake = try FakeWine() }

        private func archive(_ files: [String]) async throws -> URL {
            let folder = try temporaryFolder()
            for file in files { try makeFile("content/\(file)", in: folder) }
            let archive = folder.appendingPathComponent("Star Quest.zip")
            _ = try await ProcessRunner.output(URL(fileURLWithPath: "/usr/bin/tar"), ["--format", "zip", "-cf", archive.path, "-C", folder.path + "/content"] + files)
            return archive
        }

        private func install(_ setup: URL, name: String = "Star Quest") async -> Game? {
            let id = library.installGame(setup: setup, name: name).id
            _ = await fake.wait { library.state(of: id) == .idle }
            return library.game(id)
        }

        @Test func dropsOfferSetupFilesAndAddGames() throws {
            let navigation = AppNavigation()
            let folder = try temporaryFolder()
            navigation.open([try makeFile("setup_quest.exe", in: folder)], into: library)
            #expect(navigation.addGameMode == .installer && navigation.setupFile?.lastPathComponent == "setup_quest.exe")
            #expect(library.games.isEmpty)
            navigation.open([try makeFile("Quest/quest.exe", in: folder)], into: library)
            #expect(library.games.map(\.name) == ["Quest"])
        }

        @Test func startsWhatGOGsInstallerSays() async throws {
            let setup = try makeFile("setup_quest.exe", in: try temporaryFolder())
            let game = try #require(await install(setup))
            #expect(game.executableURL?.lastPathComponent == "quest.exe")
            #expect(game.arguments == "-windowed")
            #expect(game.workingDirectory?.hasSuffix("/bin") == true)
            #expect(library.candidates[game.id] == nil)
        }

        @Test func unpacksAGame() async throws {
            let game = try #require(await install(try await archive(["Star Quest/quest.exe", "Star Quest/unins000.exe", "Star Quest/data.pak"])))
            #expect(game.executablePath.hasSuffix("/drive_c/Games/Star Quest/Star Quest/quest.exe"))
            let several = try #require(await install(try await archive(["a.exe", "b.exe"])))
            #expect(several.executablePath.isEmpty)
            #expect(library.candidates[several.id]?.count == 2)
        }

        @Test func runsAnInstallerFromAnArchive() async throws {
            let game = try #require(await install(try await archive(["Star Quest/setup_quest.exe", "Star Quest/data-1.bin"])))
            #expect(game.executableURL?.lastPathComponent == "quest.exe")
            // What it was unpacked to isn't needed any more.
            #expect(!game.driveC.appendingPathComponent("Games/Star Quest").exists)
        }

        @Test func aDamagedArchiveLeavesNothingBehind() async throws {
            let game = try #require(await install(try makeFile("Star Quest.zip", in: try temporaryFolder(), contents: Data("not a zip".utf8))))
            #expect(library.alert?.title == "Couldn't open Star Quest.zip")
            #expect(!game.driveC.appendingPathComponent("Games/Star Quest").exists)
        }

        @Test func getsSteam() async throws {
            let setup = try makeFile("SteamSetup.exe", in: try temporaryFolder())
            library.downloadSteamSetup = { setup }
            #expect(library.canGetSteam)
            let id = try #require(library.getSteam())
            // Pressing it twice doesn't install it twice.
            #expect(!library.canGetSteam && library.getSteam() == nil)
            #expect(await fake.wait { library.state(of: id).isRunning })
            let steam = try #require(library.game(id))
            #expect(steam.isSteamLauncher && steam.name == "Steam")
            #expect(fake.calls(steam).contains { $0.hasSuffix("SteamSetup.exe /S") })
            #expect(!setup.exists && !library.canGetSteam)
            library.stop(id)
            #expect(await fake.wait { library.state(of: id) == .idle })
        }

        @Test func aFailedSteamInstallCanBeTriedAgain() async throws {
            library.downloadSteamSetup = { throw URLError(.notConnectedToInternet) }
            library.getSteam()
            #expect(await fake.wait { library.canGetSteam })
            #expect(library.games.isEmpty && library.alert?.title == "Couldn't install Steam")

            let broken = try makeFile("BrokenSteamSetup.exe", in: try temporaryFolder())
            library.downloadSteamSetup = { broken }
            library.getSteam()
            #expect(await fake.wait { library.canGetSteam })
            #expect(library.games.isEmpty)
        }

        @Test func stoppingGetSteamTakesItsEntryAway() async throws {
            let setup = try makeFile("SteamSetup.exe", in: try temporaryFolder())
            library.downloadSteamSetup = { setup }
            let id = try #require(library.getSteam())
            #expect(await fake.wait { !library.preparations.isEmpty })
            library.stop(id)
            #expect(await fake.wait { library.canGetSteam })
            #expect(library.games.isEmpty)
        }
    }
}
