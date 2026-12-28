import Foundation

/// Files that hold a game which isn't installed yet: installers, .zip archives and disc images.
enum SetupFile {
    static func isArchive(_ url: URL) -> Bool { url.pathExtension.lowercased() == "zip" }
    static func isDisc(_ url: URL) -> Bool { url.pathExtension.lowercased() == "iso" }

    /// Whether the file is something to install from rather than the game itself. When nothing says so, it's the game.
    static func isSetup(_ url: URL) -> Bool {
        if isArchive(url) || isDisc(url) { return true }
        // What is in a prefix has been installed already.
        return GameLibrary.containingPrefix(of: url) == nil && isInstaller(url)
    }

    /// Whether a program is an installer, by its name or else by what the tool that made it left in it.
    static func isInstaller(_ url: URL) -> Bool {
        let type = url.pathExtension.lowercased()
        if type == "msi" { return true }
        guard type == "exe" else { return false }
        if mentionsSetup(url.deletingPathExtension().lastPathComponent) { return true }
        guard let file = PEFile(url: url) else { return false }
        if file.sections.contains(where: { $0.name == ".wixburn" }) { return true }
        if ["FileDescription", "Comments"].contains(where: { file.versionString($0).map(mentionsSetup) ?? false }) { return true }
        let manifest = file.resourceTypeDirectory(24).flatMap { file.firstResourceLeaf($0) }
        return manifest?.range(of: Data("Nullsoft.NSIS".utf8)) != nil
    }

    private static func mentionsSetup(_ text: String) -> Bool {
        let words = text.replacingOccurrences(of: #"([a-z])([A-Z])"#, with: "$1 $2", options: .regularExpression)
            .lowercased().split { !$0.isLetter }
        return words.contains { ["setup", "install", "installer"].contains($0) || ($0.hasSuffix("setup") || $0.hasSuffix("installer")) && !$0.hasPrefix("unins") }
    }

    // MARK: Archives

    enum Problem: LocalizedError {
        case unsafePath(String)
        case noVolume
        case noInstaller

        var errorDescription: String? {
            switch self {
            case .unsafePath(let path): "The archive has a file that would end up outside of its folder: \(path)"
            case .noVolume: "macOS couldn't read the disc image."
            case .noInstaller: "The disc image has no installer notwindows recognises. Open it in Finder and drop its installer on notwindows."
            }
        }
    }

    /// Whether a path in an archive stays in the folder it's unpacked into.
    static func isSafe(_ path: String) -> Bool {
        !path.hasPrefix("/") && !path.hasPrefix("\\") && path.dropFirst().first != ":"
            && !path.split(whereSeparator: { $0 == "/" || $0 == "\\" }).contains("..")
    }

    /// Unpacks an archive into `folder`, which goes away again if that fails.
    static func unpack(_ archive: URL, into folder: URL) async throws {
        if let path = try await Downloader.members(in: archive).first(where: { !isSafe($0) }) { throw Problem.unsafePath(path) }
        do {
            try await Downloader.extract(archive, into: folder)
        } catch {
            try? FileManager.default.removeItem(at: folder)
            throw error
        }
    }

    // MARK: Disc images

    /// A disc image that is open for reading.
    struct Disc {
        let volume: URL
        /// Whether it was opened here, so it's closed again afterwards.
        let isOurs: Bool

        func eject() async {
            guard isOurs else { return }
            let hdiutil = URL(fileURLWithPath: "/usr/bin/hdiutil")
            for arguments in [["detach", volume.path], ["detach", volume.path, "-force"]] {
                if (try? await ProcessRunner.run(hdiutil, arguments)) == 0 { return }
                // A program that was just stopped can hold on to it for a moment.
                try? await Task.sleep(for: .seconds(1))
            }
        }
    }

    static func openDisc(_ image: URL) async throws -> Disc {
        let before = Set(volumes())
        let output = try await ProcessRunner.output(URL(fileURLWithPath: "/usr/bin/hdiutil"),
                                                    ["attach", "-readonly", "-nobrowse", "-noautoopen", "-plist", image.path], includesStandardError: false)
        let plist = try PropertyListSerialization.propertyList(from: Data(output.utf8), format: nil) as? [String: Any]
        let paths = (plist?["system-entities"] as? [[String: Any]] ?? []).compactMap { $0["mount-point"] as? String }
        guard let path = paths.first else { throw Problem.noVolume }
        return Disc(volume: URL(fileURLWithPath: path, isDirectory: true), isOurs: !before.contains(path))
    }

    private static func volumes() -> [String] {
        (FileManager.default.mountedVolumeURLs(includingResourceValuesForKeys: nil) ?? []).map(\.path)
    }

    /// The installer Windows would start for a disc, or else the only one at the top of `folder`.
    static func installer(in folder: URL) -> URL? {
        if let autorun = Game.resolve("autorun.inf", in: folder), let data = try? Data(contentsOf: autorun) {
            for line in String(decoding: data, as: UTF8.self).split(whereSeparator: \.isNewline) {
                let parts = line.split(separator: "=", maxSplits: 1).map { $0.trimmingCharacters(in: .whitespaces) }
                guard parts.count == 2, parts[0].lowercased() == "open", let program = CommandLineSplitter.split(parts[1]).first,
                      let url = Game.resolve(program, in: folder), url.exists, url.isInside(folder) else { continue }
                return url
            }
        }
        let files = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? []
        let installers = files.filter(isInstaller)
        return installers.first { ["setup.exe", "install.exe"].contains($0.lastPathComponent.lowercased()) } ?? (installers.count == 1 ? installers[0] : nil)
    }
}

/// What to start for a game that was just installed.
struct InstalledGame: Equatable {
    var executable: URL
    var arguments = ""
    var workingDirectory: URL?

    /// Reads the goggame-<id>.info files GOG's installers put in a game's folder, looking from the programs that were
    /// found up to `root`. Nil when there are none, or when they name several games.
    static func fromGOG(near programs: [URL], in root: URL, changedSince: Date?) -> InstalledGame? {
        let top = root.standardizedFileURL.path
        var folders = Set<URL>()
        for program in programs {
            var folder = program.standardizedFileURL.deletingLastPathComponent()
            while folder.path.hasPrefix(top + "/"), folders.insert(folder).inserted { folder.deleteLastPathComponent() }
        }
        var games: [InstalledGame] = []
        for folder in folders {
            for name in (try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []
            where name.hasPrefix("goggame-") && name.hasSuffix(".info") {
                let file = folder.appendingPathComponent(name)
                if let changedSince, let changed = file.changeDate, changed < changedSince { continue }
                guard let data = try? Data(contentsOf: file), let game = parseGOG(data, folder: folder), !games.contains(game) else { continue }
                games.append(game)
            }
        }
        return games.count == 1 ? games[0] : nil
    }

    static func parseGOG(_ data: Data, folder: URL) -> InstalledGame? {
        struct Info: Decodable {
            struct Task: Decodable {
                var isPrimary: Bool?
                var type: String?
                var path: String?
                var arguments: String?
                var workingDir: String?
            }
            var playTasks: [Task]?
        }
        guard let info = try? JSONDecoder().decode(Info.self, from: data),
              let task = info.playTasks?.first(where: { $0.isPrimary == true && $0.type ?? "FileTask" == "FileTask" }),
              let path = task.path, let executable = Game.resolve(path, in: folder), executable.exists, executable.isInside(folder) else { return nil }
        let directory = task.workingDir.flatMap { $0.isEmpty ? nil : Game.resolve($0, in: folder) }.flatMap { $0.isDirectoryURL ? $0 : nil }
        return InstalledGame(executable: executable, arguments: task.arguments ?? "", workingDirectory: directory)
    }
}

extension URL {
    /// When the file was put where it is or last changed. Unlike the creation date, it can't be set back, which macOS
    /// does along with the modification date for installers that keep the dates their files had.
    var changeDate: Date? { try? resourceValues(forKeys: [.attributeModificationDateKey]).attributeModificationDate }
}
