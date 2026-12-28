import SwiftUI

/// The Steam games that aren't installed, to install one or to go for its Mac version.
struct NotInstalledView: View {
    @Environment(GameLibrary.self) private var library
    @Environment(AppNavigation.self) private var navigation
    @AppStorage("libraryLayout") private var layout = LibraryLayout.grid

    static let title = "Not Installed"
    static let symbol = "icloud.and.arrow.down.fill"
    static let tint = Color.teal

    var body: some View {
        let all = library.notInstalled
        let query = navigation.searchText.trimmingCharacters(in: .whitespaces)
        let games = query.isEmpty ? all : all.filter { $0.name.localizedCaseInsensitiveContains(query) }

        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                if games.isEmpty {
                    emptyState(isSearching: !all.isEmpty)
                        .frame(maxWidth: .infinity, minHeight: 420)
                } else {
                    Text("Games in your Steam library. To install one, notwindows opens Steam, which asks where to put it.")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                    if layout == .list {
                        LazyVStack(spacing: 2) { ForEach(games) { OwnedGameRow(game: $0) } }
                    } else {
                        LazyVGrid(columns: LibraryGridView.columns, spacing: LibraryGridView.rowSpacing) { ForEach(games) { OwnedGameCard(game: $0) } }
                    }
                }
            }
            .padding(20)
        }
        .navigationTitle(Self.title)
        .navigationSubtitle(games.isEmpty ? "" : "\(games.count) game\(games.count == 1 ? "" : "s")")
        .toolbar { ToolbarItem { LibraryLayoutPicker(layout: $layout) } }
    }

    @ViewBuilder
    private func emptyState(isSearching: Bool) -> some View {
        if isSearching {
            ContentUnavailableView.search(text: navigation.searchText)
        } else {
            ContentUnavailableView {
                Label { Text("Everything Is Installed") } icon: { SymbolTile(symbol: Self.symbol, tint: Self.tint, size: 64) }
            } description: {
                Text("Steam games you haven't installed show up here.")
            }
        }
    }
}

private extension SteamOwnedGame {
    /// What's happening with it, or what to know before installing it.
    func status(isWaiting: Bool) -> String? {
        if isWaiting { return "Waiting for Steam…" }
        if isInstalling { return "Installing in Steam" }
        return hasMacVersion ? "Has a Mac version, which doesn't need Wine" : nil
    }

    func loadCover(maxPixels: Int) -> NSImage? {
        CoverArt.inSteamCache(appID: id, prefix: prefix).flatMap { CoverArt.prepared($0, maxPixels: maxPixels) }.flatMap(NSImage.init(data:))
    }
}

private struct OwnedGameMenu: View {
    @Environment(GameLibrary.self) private var library
    let game: SteamOwnedGame

    var body: some View {
        Button("Install", systemImage: "square.and.arrow.down") { library.install(game) }
            .disabled(library.steamInstallTasks[game.id] != nil || game.isInstalling)
        if game.hasMacVersion {
            Button("Open in Steam for Mac", systemImage: "macwindow") { SteamForMac.show(game.id) }
        }
        Button("Open in the Steam Store", systemImage: "arrow.up.right") { NSWorkspace.shared.open(SteamForMac.storePage(game.id)) }
    }
}

/// The same tile as an installed game's, with Install in place of Play.
private struct OwnedGameCard: View {
    @Environment(GameLibrary.self) private var library
    let game: SteamOwnedGame
    @State private var artwork: Artwork?
    @State private var isHovering = false

    var body: some View {
        let isWaiting = library.steamInstallTasks[game.id] != nil
        let status = game.status(isWaiting: isWaiting)
        VStack(alignment: .leading, spacing: 10) {
            GameTile(cover: artwork?.cover, backdrop: artwork?.backdrop, palette: artwork?.palette,
                     isHovering: isHovering, showsAction: isWaiting || (isHovering && !game.isInstalling)) {
                Image(systemName: "gamecontroller.fill").font(.system(size: 44)).foregroundStyle(.white.opacity(0.5))
            } action: {
                if isWaiting {
                    TileCancelButton { library.cancelInstall(game) }
                } else {
                    Button("Install", systemImage: "square.and.arrow.down") { library.install(game) }
                        .buttonStyle(TileButtonStyle())
                }
            }
            .overlay(alignment: .topLeading) {
                if game.hasMacVersion {
                    Button { SteamForMac.show(game.id) } label: { TileBadge(title: "Mac", symbol: "macwindow") }
                        .buttonStyle(.plain)
                        .help("Opens \(game.name) in Steam for Mac, or in the Steam store. It doesn't need Wine there.")
                }
            }
            .tiltOnHover()
            .shadow(color: (artwork?.palette?.primary ?? .black).opacity(isHovering ? 0.45 : 0.18), radius: isHovering ? 20 : 8, y: isHovering ? 12 : 4)

            VStack(alignment: .leading, spacing: 2) {
                Text(game.name).font(.headline).lineLimit(1)
                if isWaiting || game.isInstalling, let status {
                    Text(status).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                }
            }
            .padding(.horizontal, 2)
        }
        .contentShape(Rectangle())
        .onHover { hovering in withAnimation(.spring(response: 0.35, dampingFraction: 0.7)) { isHovering = hovering } }
        .contextMenu { OwnedGameMenu(game: game) }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(game.name)
        .accessibilityValue(status ?? "")
        .accessibilityActions {
            if isWaiting {
                Button("Cancel") { library.cancelInstall(game) }
            } else if !game.isInstalling {
                Button("Install") { library.install(game) }
            }
            if game.hasMacVersion { Button("Mac Version") { SteamForMac.show(game.id) } }
        }
        .animation(.spring(response: 0.4, dampingFraction: 0.8), value: isWaiting)
        .help(game.name)
        .task(id: game.id) {
            let game = game
            let loaded = await Task.detached(priority: .utility) { () -> Artwork? in
                // Twice the size it's drawn at, for Retina displays.
                guard let cover = game.loadCover(maxPixels: 420) else { return nil }
                return Artwork(cover: cover, palette: cover.palette(), backdrop: cover.backdrop())
            }.value
            if !Task.isCancelled { artwork = loaded }
        }
        // An account can have thousands of games, and it's read again when it scrolls back into view.
        .onDisappear { artwork = nil }
    }
}

private struct OwnedGameRow: View {
    @Environment(GameLibrary.self) private var library
    let game: SteamOwnedGame
    @State private var cover: NSImage?
    @State private var isHovering = false

    private static let coverSize = CGSize(width: 34, height: 51)

    var body: some View {
        let isWaiting = library.steamInstallTasks[game.id] != nil
        HStack(spacing: 12) {
            picture
            VStack(alignment: .leading, spacing: 2) {
                Text(game.name).font(.headline).lineLimit(1)
                if let status = game.status(isWaiting: isWaiting) {
                    Text(status).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                }
            }
            Spacer(minLength: 12)
            if game.hasMacVersion {
                Button("Mac Version") { SteamForMac.show(game.id) }
                    .help("Opens \(game.name) in Steam for Mac, or in the Steam store")
            }
            if isWaiting {
                ProgressView().controlSize(.small)
                Button("Cancel") { library.cancelInstall(game) }
            } else {
                Button("Install") { library.install(game) }
                    .disabled(game.isInstalling)
                    .accessibilityLabel("Install \(game.name)")
            }
        }
        .fixedSize(horizontal: false, vertical: true)
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .background(isHovering ? Color.primary.opacity(0.06) : .clear, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        .contentShape(Rectangle())
        .onHover { isHovering = $0 }
        .contextMenu { OwnedGameMenu(game: game) }
        .task(id: game.id) {
            let game = game
            let loaded = await Task.detached(priority: .utility) { Artwork(cover: game.loadCover(maxPixels: 160)) }.value
            if !Task.isCancelled { cover = loaded.cover }
        }
    }

    private var picture: some View {
        let shape = RoundedRectangle(cornerRadius: 5, style: .continuous)
        return Group {
            if let cover {
                Image(nsImage: cover).resizable().interpolation(.high).aspectRatio(contentMode: .fill)
            } else {
                shape.fill(.quaternary).overlay { Image(systemName: "gamecontroller.fill").font(.caption).foregroundStyle(.secondary) }
            }
        }
        .frame(width: Self.coverSize.width, height: Self.coverSize.height)
        .clipShape(shape)
        .overlay(shape.strokeBorder(.primary.opacity(0.1), lineWidth: 0.5))
        .accessibilityHidden(true)
    }
}
