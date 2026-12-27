import Foundation

/// The library that takes Windows programs out of the Dock when their last window is gone. Wine leaves their icons there,
/// so Steam, whose loading window and main window belong to different programs, would have two.
enum DockIcons {
    /// Nil when the app was built without it.
    static let library: URL? = Bundle.main.url(forResource: "dockicons", withExtension: "dylib").flatMap { try? install($0, in: Paths.tools) }

    /// Copies the library out of the app. Wine programs go on starting others after notwindows has quit or been replaced,
    /// and macOS stops a program from starting when a library it should load is missing.
    static func install(_ source: URL, in folder: URL) throws -> URL {
        let target = folder.appendingPathComponent(source.lastPathComponent)
        if !FileManager.default.contentsEqual(atPath: source.path, andPath: target.path) {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            // In one step, because a program can be starting right now.
            try Data(contentsOf: source).write(to: target, options: .atomic)
        }
        return target
    }
}
