import Foundation
import CoreGraphics


public struct LayoutRequest: Sendable {
    public var id: String
    public var desired: CGSize
    public var previous: CGRect?
    public var group: String?
    public var affinity: String?
    public var focused: Bool
    public var growing: Bool
    public var maximumArea: CGFloat?

    public init(id: String, desired: CGSize, previous: CGRect? = nil, group: String? = nil, affinity: String? = nil, focused: Bool = false, growing: Bool = false, maximumArea: CGFloat? = nil) {
        self.id = id
        self.desired = desired
        self.previous = previous
        self.group = group
        self.affinity = affinity
        self.focused = focused
        self.growing = growing
        self.maximumArea = maximumArea
    }
}

public struct GrowthLayout: Sendable {
    public let frames: [String: CGRect]
    public let retiredID: String?
}

public enum PanelLayout {
    private static let minimumWidth: CGFloat = 225
    private static let minimumHeight: CGFloat = 130
    private static let maximumWidth: CGFloat = 680
    private static let maximumHeight: CGFloat = 420
    private static let maximumScreenFraction: CGFloat = 0.48

    private static func displayAreas(_ screens: [CGRect]) -> [CGRect] {
        screens.map { $0.insetBy(dx: 6, dy: 6) }.filter { $0.width > 0 && $0.height > 0 }
    }

    private static func sizeLimit(in area: CGRect) -> CGSize {
        CGSize(width: min(maximumWidth, area.width * maximumScreenFraction),
               height: min(maximumHeight, area.height * maximumScreenFraction))
    }

    private static func boundedSize(_ size: CGSize, in area: CGRect) -> CGSize {
        let limit = sizeLimit(in: area)
        return CGSize(width: min(size.width, limit.width), height: min(size.height, limit.height))
    }

    public static func size(for activity: Activity) -> CGSize {
        let lines = (activity.body + (activity.output.isEmpty ? "" : "\n" + activity.output)).split(separator: "\n", omittingEmptySubsequences: false)
        let columns = lines.prefix(180).map { line in
            min(line.reduce(0) { $0 + ($1 == "\t" ? 4 : 1) }, 82)
        }.max() ?? 30
        let isFile = activity.kind == .file
        let width = min(390.0, max(280.0, Double(columns) * 6.4 + (isFile ? 65 : 48)))
        let height = min(205.0, max(142.0, Double(min(lines.count, 10)) * 13 + 75))
        return CGSize(width: width * 1.15, height: height * 1.15)
    }

    /// Long source or actual command output can use up to three ordinary panels' area.
    public static func expandedSize(for activity: Activity, manuallyExpanded: Bool = false) -> CGSize {
        let base = size(for: activity)
        let content = activity.kind == .file ? activity.body : activity.output
        let lines = content.split(separator: "\n", omittingEmptySubsequences: false).filter { line in
            activity.kind == .file || !(line.hasPrefix("Script running with cell ID") || line.hasPrefix("Process running with session ID") || line.hasPrefix("Wall time") || line == "Output:")
        }
        let longest = lines.suffix(180).map { line in
            line.reduce(0) { $0 + ($1 == "\t" ? 4 : 1) }
        }.max() ?? 0
        let contentWidth = CGFloat(longest) * 7.4 + (activity.kind == .file ? 68 : 30)
        let contentHeight = CGFloat(min(lines.count, 40)) * 18 + 62
        let width = min(base.width * 3, max(base.width * (manuallyExpanded ? 1.4 : 1), contentWidth))
        let height = min(base.height * 3, max(base.height * (manuallyExpanded ? 1.45 : 1), contentHeight))
        let cap = 3 * base.width * base.height
        let scale = min(1, sqrt(cap / (width * height)))
        return CGSize(width: max(base.width, width * scale), height: max(base.height, height * scale))
    }

    /// Make space for real growth only when retiring one completed panel actually improves the layout.
    public static func arrangeForGrowth(_ requests: [LayoutRequest], screens: [CGRect], occupied: [CGRect], completedIDs: [String]) -> GrowthLayout {
        let original = arrange(requests, screens: screens, occupied: occupied)
        let areas = displayAreas(screens)
        let growing = requests.filter(\.growing)
        let targets = growing.filter { request in
            guard let previous = request.previous, let maximum = request.maximumArea else { return true }
            return previous.width * previous.height < maximum * 0.99
        }
        let deficit = growthDeficit(targets, frames: original, areas: areas)
        guard deficit > 0.04 else { return GrowthLayout(frames: original, retiredID: nil) }
        for id in completedIDs where !growing.contains(where: { $0.id == id }) {
            let candidate = arrange(requests.filter { $0.id != id }, screens: screens, occupied: occupied)
            guard deficit - growthDeficit(targets, frames: candidate, areas: areas) > 0.04 else { continue }
            let keepsGrowth = growing.allSatisfy { request in
                guard let before = original[request.id], let after = candidate[request.id] else { return false }
                return after.width >= before.width - 4 && after.height >= before.height - 4
            }
            let improvesGeometry = targets.contains { request in
                guard let before = original[request.id], let after = candidate[request.id] else { return false }
                return after.width > before.width + 8 || after.height > before.height + 8
            }
            if keepsGrowth && improvesGeometry { return GrowthLayout(frames: candidate, retiredID: id) }
        }
        return GrowthLayout(frames: original, retiredID: nil)
    }

    private static func growthDeficit(_ requests: [LayoutRequest], frames: [String: CGRect], areas: [CGRect]) -> CGFloat {
        requests.reduce(0) { sum, request in
            guard let frame = frames[request.id], let area = areas.first(where: { $0.contains(CGPoint(x: frame.midX, y: frame.midY)) }) else { return sum + 2 }
            let achievable = boundedSize(request.desired, in: area)
            return sum + max(0, 1 - frame.width / max(1, achievable.width)) + max(0, 1 - frame.height / max(1, achievable.height))
        }
    }

    public static func arrange(_ requests: [LayoutRequest], screens: [CGRect], occupied: [CGRect]) -> [String: CGRect] {
        guard !screens.isEmpty, !requests.isEmpty else { return [:] }
        let areas = displayAreas(screens)
        guard !areas.isEmpty else { return [:] }
        let gap: CGFloat = 9
        let countScale = max(0.70, 1.0 - CGFloat(requests.count - 1) * 0.06)
        var result: [String: CGRect] = [:]
        var remaining = requests.filter(\.focused) + requests.filter { $0.growing && !$0.focused } + requests.filter { !$0.growing && !$0.focused }

        // The display order is authoritative. Compact all panels on a display before spilling over.
        for (index, area) in areas.enumerated() where !remaining.isEmpty {
            let desiredArea = remaining.filter { !$0.focused && !$0.growing }.reduce(CGFloat(0)) {
                let desired = boundedSize($1.desired, in: area)
                return $0 + (desired.width + gap) * (desired.height + gap)
            }
            let areaScale = sqrt(area.width * area.height * 0.36 / max(1, desiredArea))
            let scale = min(countScale, areaScale)
            var best: [String: CGRect] = [:]
            let hasGrowth = remaining.contains { $0.growing || $0.focused }
            let factors: [(normal: CGFloat, growth: CGFloat)] = hasGrowth
                ? [(1, 1), (0.85, 1), (0.70, 1), (0, 1), (0.85, 0.85), (0.70, 0.70), (0.55, 0.55), (0, 0)]
                : [(1, 1), (0.85, 0.85), (0.70, 0.70), (0, 0)]
            for factor in factors {
                let sizes = Dictionary(uniqueKeysWithValues: remaining.map { request in
                    (request.id, compactSize(request, scale: scale, factor: request.focused || request.growing ? factor.growth : factor.normal, area: area))
                })
                let packed = pack(remaining, sizes: sizes, area: area, occupied: occupied, gap: gap)
                if packed.count > best.count { best = packed }
                if best.count == remaining.count { break }

                // A column arrangement recovers space when the obstacle-aware search fragments it.
                let columns = packColumns(remaining, sizes: sizes, area: area, gap: gap)
                if columns.count > best.count { best = columns }
                if best.count == remaining.count { break }
            }
            if index == areas.count - 1, best.count < remaining.count {
                best = compressedLayout(remaining, area: area, gap: gap)
            }
            result.merge(best) { _, frame in frame }
            remaining.removeAll { best[$0.id] != nil }
        }
        return result
    }

    private static func compactSize(_ request: LayoutRequest, scale: CGFloat, factor: CGFloat, area: CGRect) -> CGSize {
        let desired = boundedSize(request.desired, in: area)
        let width = min(desired.width, request.focused ? 320 : minimumWidth)
        let height = min(desired.height, request.focused ? 185 : minimumHeight)
        let prioritizesGrowth = request.focused || request.growing
        let multiplier = (prioritizesGrowth ? 1 : scale) * factor
        return CGSize(width: max(width, desired.width * multiplier), height: max(height, desired.height * multiplier))
    }

    private static func pack(_ requests: [LayoutRequest], sizes: [String: CGSize], area: CGRect, occupied: [CGRect], gap: CGFloat) -> [String: CGRect] {
        var result: [String: CGRect] = [:]
        let byID = Dictionary(uniqueKeysWithValues: requests.map { ($0.id, $0) })
        let occupiedHere = occupied.filter { $0.intersects(area) }
        for request in requests {
            guard let size = sizes[request.id], size.width <= area.width, size.height <= area.height else { continue }
            let width = size.width, height = size.height
            let groupFrames = result.filter { id, _ in request.group != nil && byID[id]?.group == request.group }.map(\.value)
            let affinityFrames = result.filter { id, _ in request.affinity != nil && byID[id]?.affinity == request.affinity }.map(\.value)
            var bestFrame: CGRect?
            var bestScore = CGFloat.infinity
            let placed = Array(result.values)
            let nearby = occupiedHere + placed
            var xs = [area.minX, area.maxX - width, area.midX - width / 2]
            var ys = [area.minY, area.maxY - height, area.midY - height / 2]
            for rect in nearby {
                xs += [rect.minX - width - gap, rect.maxX + gap]
                ys += [rect.minY - height - gap, rect.maxY + gap]
            }
            if let previous = request.previous { xs.append(previous.minX); ys.append(previous.minY) }
            for x in Set(xs.map { min(max($0, area.minX), area.maxX - width) }).sorted(by: >) {
                for y in Set(ys.map { min(max($0, area.minY), area.maxY - height) }).sorted(by: >) {
                    let frame = CGRect(x: x, y: y, width: width, height: height)
                    if placed.contains(where: { $0.insetBy(dx: -gap / 2, dy: -gap / 2).intersects(frame) }) { continue }
                    let overlap = occupiedHere.reduce(CGFloat(0)) { $0 + intersectionArea($1, frame) }
                    let movement = request.previous.map { abs($0.minX - x) + abs($0.minY - y) } ?? 0
                    let edgeClearance = min(abs(area.maxX - frame.maxX), abs(area.minX - frame.minX),
                                            abs(area.maxY - frame.maxY), abs(area.minY - frame.minY))
                    let preference = edgeClearance * 0.9 + abs(area.maxX - frame.maxX) * 0.045 + abs(area.maxY - frame.maxY) * 0.02
                    let groupDistance = groupFrames.map { distanceBetween($0, frame) }.min() ?? 0
                    let affinityDistance = affinityFrames.map { distanceBetween($0, frame) }.min() ?? 0
                    let score = overlap / max(1, width * height) * 10_000 + movement * 0.12 + preference + groupDistance * 0.65 + affinityDistance * 0.24
                    if score < bestScore { bestScore = score; bestFrame = frame }
                }
            }
            if let bestFrame { result[request.id] = bestFrame }
        }
        return result
    }

    private static func packColumns(_ requests: [LayoutRequest], sizes: [String: CGSize], area: CGRect, gap: CGFloat) -> [String: CGRect] {
        var result: [String: CGRect] = [:]
        var right = area.maxX
        var top = area.maxY
        var columnWidth: CGFloat = 0
        for request in requests {
            guard let size = sizes[request.id], size.width <= area.width, size.height <= area.height else { continue }
            if top - size.height < area.minY {
                right -= columnWidth + gap
                top = area.maxY
                columnWidth = 0
            }
            guard right - size.width >= area.minX else { continue }
            result[request.id] = CGRect(x: right - size.width, y: top - size.height, width: size.width, height: size.height)
            top -= size.height + gap
            columnWidth = max(columnWidth, size.width)
        }
        return result
    }

    private static func distanceBetween(_ left: CGRect, _ right: CGRect) -> CGFloat {
        let x = max(0, max(left.minX - right.maxX, right.minX - left.maxX))
        let y = max(0, max(left.minY - right.maxY, right.minY - left.maxY))
        return hypot(x, y)
    }

    private static func intersectionArea(_ left: CGRect, _ right: CGRect) -> CGFloat {
        let intersection = left.intersection(right)
        return intersection.isNull ? 0 : intersection.width * intersection.height
    }

    // Extremely small work areas still represent every remaining task without overlapping.
    private static func compressedLayout(_ requests: [LayoutRequest], area: CGRect, gap: CGFloat) -> [String: CGRect] {
        var result: [String: CGRect] = [:]
        let count = requests.count
        let columns = max(1, min(count, Int(ceil(sqrt(CGFloat(count) * area.width / area.height * minimumHeight / minimumWidth)))))
        let rows = Int(ceil(Double(count) / Double(columns)))
        let actualGap = min(gap, area.width / CGFloat(columns + 1) / 5, area.height / CGFloat(rows + 1) / 5)
        let limit = sizeLimit(in: area)
        let width = min(minimumWidth, limit.width, (area.width - actualGap * CGFloat(columns - 1)) / CGFloat(columns))
        let height = min(minimumHeight, limit.height, (area.height - actualGap * CGFloat(rows - 1)) / CGFloat(rows))
        for (index, request) in requests.enumerated() {
            let col = index % columns, row = index / columns
            result[request.id] = CGRect(x: area.maxX - CGFloat(col + 1) * width - CGFloat(col) * actualGap,
                                       y: area.maxY - CGFloat(row + 1) * height - CGFloat(row) * actualGap,
                                       width: width, height: height)
        }
        return result
    }
}
