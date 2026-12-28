import SwiftUI

/// The Steam games that aren't installed, to install one or to go for its Mac version.
struct NotInstalledView: View {
    @Environment(GameLibrary.self) private var library
    @Environment(AppNavigation.self) private var navigation

    static let title = "Not Installed"
    static let symbol = "icloud.and.arrow.down.fill"
    static let tint = Color.teal

    var body: some View {
        let all = library.notInstalled
        let query = navigation.searchText.trimmingCharacters(in: .whitespaces)
        let games = query.isEmpty ? all : all.filter { $0.name.localizedCaseInsensitiveContains(query) }

        ScrollView {
            LazyVStack(alignment: .leading, spacing: 2) {
                if games.isEmpty {
                    emptyState(isSearching: !all.isEmpty)
                        .frame(maxWidth: .infinity, minHeight: 420)
                } else {
                    Text("Games in your Steam library. To install one, notwindows opens Steam, which asks where to put it.")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .padding(.bottom, 10)
                    ForEach(games) { OwnedGameRow(game: $0) }
                }
            }
            .padding(20)
        }
        .navigationTitle(Self.title)
        .navigationSubtitle(games.isEmpty ? "" : "\(games.count) game\(games.count == 1 ? "" : "s")")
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
                if let status = status(isWaiting: isWaiting) {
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
        .contextMenu {
            Button("Install", systemImage: "square.and.arrow.down") { library.install(game) }
                .disabled(isWaiting || game.isInstalling)
            if game.hasMacVersion {
                Button("Open in Steam for Mac", systemImage: "macwindow") { SteamForMac.show(game.id) }
            }
            Button("Open in the Steam Store", systemImage: "arrow.up.right") { NSWorkspace.shared.open(SteamForMac.storePage(game.id)) }
        }
        .task(id: game.id) {
            let (id, prefix) = (game.id, game.prefix)
            let data = await Task.detached(priority: .utility) {
                CoverArt.inSteamCache(appID: id, prefix: prefix).flatMap { CoverArt.prepared($0, maxPixels: 160) }
            }.value
            if !Task.isCancelled { cover = data.flatMap(NSImage.init(data:)) }
        }
    }

    private func status(isWaiting: Bool) -> String? {
        if isWaiting { return "Waiting for Steam…" }
        if game.isInstalling { return "Installing in Steam" }
        return game.hasMacVersion ? "Has a Mac version, which doesn't need Wine" : nil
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
