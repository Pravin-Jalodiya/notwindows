import AppKit

/// A game of the account signed in to a Windows Steam that isn't installed there.
struct SteamOwnedGame: Identifiable, Hashable {
    /// Its Steam app ID.
    let id: Int
    let name: String
    let launcherID: UUID
    let prefix: URL
    let hasMacVersion: Bool
    /// Whether Steam has started on it already.
    var isInstalling = false
}

/// The games a Windows Steam client keeps a picture and details of, which are those in its library. This only reads
/// files the client wrote, so it needs no sign-in and asks nobody.
struct SteamAccount: Equatable {
    /// Every game, installed or not, by name.
    var games: [SteamOwnedGame] = []
    /// The apps with a Mac version that runs on this Mac.
    var macVersions: Set<Int> = []

    static func read(launcherID: UUID, prefix: URL, knownAppIDs: Set<Int>) -> SteamAccount {
        let apps = SteamAppInfo.apps(pictured(in: prefix).union(knownAppIDs), inPrefix: prefix)
        var account = SteamAccount()
        for (id, app) in apps {
            let hasMacVersion = hasMacVersion(app)
            if hasMacVersion { account.macVersions.insert(id) }
            guard isWindowsGame(app), let name = app["common"]?["name"]?.string, !name.isEmpty else { continue }
            account.games.append(SteamOwnedGame(id: id, name: name, launcherID: launcherID, prefix: prefix, hasMacVersion: hasMacVersion,
                                                isInstalling: knownAppIDs.contains(id)))
        }
        account.games.sort { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
        return account
    }

    /// The apps in Steam's picture cache, which has a folder for each, or in older clients files that start with the ID.
    private static func pictured(in prefix: URL) -> Set<Int> {
        guard let cache = SteamLibraryScanner.steamRoot(in: prefix)?.appendingPathComponent("appcache/librarycache", isDirectory: true) else { return [] }
        let names = (try? FileManager.default.contentsOfDirectory(atPath: cache.path)) ?? []
        return Set(names.compactMap { Int($0.prefix { $0 != "_" }) })
    }

    /// Whether the app is a released game for Windows, rather than a tool, a demo, a soundtrack or an expansion.
    static func isWindowsGame(_ app: VDF.Value) -> Bool {
        let common = app["common"]
        guard common?["type"]?.string?.lowercased() == "game" else { return false }
        let systems = common?["oslist"]?.string?.lowercased() ?? ""
        let release = common?["ReleaseState"]?.string?.lowercased() ?? "released"
        return (systems.isEmpty || systems.contains("windows")) && release == "released"
    }

    /// macOS hasn't run 32-bit programs since 2019, and Steam says which Mac versions are newer than that.
    static func hasMacVersion(_ app: VDF.Value) -> Bool {
        guard app["common"]?["oslist"]?.string?.lowercased().contains("macos") == true else { return false }
        let kinds = (app["common"]?["osextended"]?.string ?? "").lowercased().split(separator: ",")
        return kinds.contains("macos64") || kinds.contains("macosapplesilicon")
    }
}

/// The Mac's own Steam, for games that don't need Wine.
enum SteamForMac {
    /// Shows the game there, or in Steam's store when Steam for Mac isn't installed.
    @MainActor
    static func show(_ appID: Int) {
        // The app is named, because on this Mac steam:// links can be set to open in the Windows one, through notwindows.
        if let app = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.valvesoftware.steam") {
            NSWorkspace.shared.open([URL(string: "steam://nav/games/details/\(appID)")!], withApplicationAt: app, configuration: NSWorkspace.OpenConfiguration())
        } else {
            NSWorkspace.shared.open(storePage(appID))
        }
    }

    static func storePage(_ appID: Int) -> URL { URL(string: "https://store.steampowered.com/app/\(appID)")! }
}

extension GameLibrary {
    /// The games of the library's Steam accounts that aren't installed, by name. One that several have is listed once.
    var notInstalled: [SteamOwnedGame] {
        let installed = Set(games.filter { $0.isSteamGame && $0.libraryStatus != .uninstalled }.compactMap(\.steamAppID))
        var seen = installed
        let accounts = games.filter(\.isSteamLauncher).compactMap { steamAccounts[$0.id] }
        let owned = accounts.flatMap(\.games).filter { seen.insert($0.id).inserted }
        return accounts.count > 1 ? owned.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending } : owned
    }

    func hasMacVersion(_ game: Game) -> Bool {
        guard let launcherID = game.launcherID, let appID = game.steamAppID else { return false }
        return steamAccounts[launcherID]?.macVersions.contains(appID) ?? false
    }

    /// Has Steam install a game, starting it first if needed. Steam asks where to put it, and the game joins the library
    /// once it's there.
    func install(_ owned: SteamOwnedGame) {
        guard steamInstallTasks[owned.id] == nil, let launcher = game(owned.launcherID) else { return }
        steamInstallTasks[owned.id] = Task {
            defer { steamInstallTasks[owned.id] = nil }
            guard await waitForSteam(launcher, toDo: .install, with: owned.name, isWanted: { !Task.isCancelled }) else { return }
            do {
                guard try openInSteam("steam://install/\(owned.id)", launcher: launcher) else { return }
            } catch { return report("Couldn't install \(owned.name)", error) }
            show(Toast(symbol: "square.and.arrow.down", title: "Continue in Steam", detail: "Steam asks where to install \(owned.name).", tint: .blue))
            await bringSteamToFront(launcher)
        }
    }

    func cancelInstall(_ owned: SteamOwnedGame) { steamInstallTasks[owned.id]?.cancel() }
}
