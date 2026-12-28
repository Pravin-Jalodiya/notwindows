import Foundation

/// One of the renderers that can draw a game, to try it once or to compare it with the others.
enum RendererChoice: Hashable, Identifiable {
    /// For Direct3D 10 to 12.
    case direct3D(Direct3DBackend)
    /// For Direct3D 8 and 9.
    case direct3D9(Direct3D9Backend)

    var id: Self { self }

    /// The name its results are kept under.
    var name: String {
        switch self {
        case .direct3D(let backend): backend.shortTitle
        case .direct3D9(let backend): backend == .d9vk ? "D9VK" : "WineD3D"
        }
    }

    func apply(to settings: inout GameSettings) {
        switch self {
        case .direct3D(let backend): settings.direct3DBackend = backend
        case .direct3D9(let backend): settings.direct3D9Backend = backend
        }
    }

    func isUsed(by settings: GameSettings) -> Bool {
        switch self {
        case .direct3D(let backend): settings.direct3DBackend == backend
        case .direct3D9(let backend): settings.direct3D9Backend == backend
        }
    }

    /// The renderers worth comparing for a game, by the Direct3D version it uses. `measured` is the one that was seen
    /// drawing it, which says more than its program does. Built-in WineD3D is left out where there are faster ones.
    static func fitting(api: GraphicsAPI?, is64Bit: Bool?, measured: String?) -> [RendererChoice] {
        switch (measured, api) {
        case ("D9VK", _), (nil, .d3d9), (nil, .d3d8), ("WineD3D", .d3d9), ("WineD3D", .d3d8):
            return [.direct3D9(.d9vk), .direct3D9(.wined3d)]
        // Only D3DMetal has Direct3D 12.
        case (_, .d3d12): return [.direct3D(.d3dmetal)]
        case ("DXMT", _), ("DXVK", _), ("D3DMetal", _), (nil, .d3d11), (nil, .d3d10), ("WineD3D", .d3d11), ("WineD3D", .d3d10):
            let hasD3DMetal = is64Bit != false && api != .d3d10
            return [.direct3D(.dxmt), .direct3D(.dxvk)] + (hasD3DMetal ? [.direct3D(.d3dmetal)] : [])
        default: return []
        }
    }
}

/// What two or more renderers' results say about which one to use.
struct RendererVerdict: Equatable {
    enum Kind { case faster, smoother, equal }

    let kind: Kind
    let best: PerformanceRecord
    let other: PerformanceRecord

    /// Nil when there's nothing to compare fairly: one result, a frame limit, or a different resolution.
    init?(_ results: [PerformanceRecord], among renderers: [RendererChoice]) {
        let names = Set(renderers.map(\.name))
        var results = results.filter { names.contains($0.renderer) && $0.isComparable && $0.heldTo == nil }
        guard let latest = results.max(by: { $0.start < $1.start }) else { return nil }
        results.removeAll { ($0.isRetina ?? false) != (latest.isRetina ?? false) }
        results.sort { $0.frameRate.average > $1.frameRate.average }
        guard results.count > 1 else { return nil }
        // Closer together than that says more about what was played. The display holding all of them to the same rate
        // looks the same. How well each kept to it decides then.
        let level = results.filter { $0.frameRate.average >= results[0].frameRate.average * 0.95 }
        guard level.count > 1 else {
            (kind, best, other) = (.faster, results[0], results[1])
            return
        }
        let bySlowest = level.sorted { ($0.slowestRate ?? 0) > ($1.slowestRate ?? 0) }
        (best, other) = (bySlowest[0], bySlowest[1])
        if let a = best.slowestRate, let b = other.slowestRate, a * 0.9 >= b { kind = .smoother } else { kind = .equal }
    }

    var text: String {
        func rate(_ value: Double) -> Int { Int(value.rounded()) }
        return switch kind {
        case .faster: "\(best.renderer) was faster: \(rate(best.frameRate.average)) fps instead of \(rate(other.frameRate.average)) with \(other.renderer)."
        case .smoother: "\(best.renderer) was smoother: its slowest 1% ran at \(rate(best.slowestRate ?? 0)) fps instead of \(rate(other.slowestRate ?? 0)) with \(other.renderer)."
        case .equal: "\(best.renderer) and \(other.renderer) ran about equally well."
        }
    }
}

extension PerformanceRecord {
    /// The frame limit that held the renderer back. WineD3D doesn't have one.
    var heldTo: Int? { ["DXMT", "DXVK", "D9VK", "D3DMetal"].contains(renderer) ? frameLimit : nil }
}
