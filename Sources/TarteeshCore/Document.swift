import Foundation

// MARK: - Vector model

public struct RGBA: Codable, Hashable, Sendable {
    public var r: Double, g: Double, b: Double, a: Double
    public init(_ r: Double, _ g: Double, _ b: Double, _ a: Double = 1) { self.r = r; self.g = g; self.b = b; self.a = a }
    public static let black = RGBA(0, 0, 0)
    public static let white = RGBA(1, 1, 1)
    public var hex: String {
        func h(_ v: Double) -> String {
            let s = String(Int((max(0, min(1, v)) * 255).rounded()), radix: 16, uppercase: true)
            return s.count == 1 ? "0" + s : s
        }
        return "#" + h(r) + h(g) + h(b)
    }
}

/// How the engine read an anchor point.
public enum NodeKind: String, Codable, CaseIterable, Sendable {
    /// Handles in line and of equal length.
    case symmetric
    /// Handles in line, lengths differ.
    case smooth
    /// An intentional corner. The handles are independent.
    case corner
    /// A stroke ending or a point where the edge doubles back.
    case cusp

    public var isSmooth: Bool { self == .symmetric || self == .smooth }
}

public struct Node: Codable, Hashable, Sendable {
    public var point: Vec2
    public var handleIn: Vec2
    public var handleOut: Vec2
    public var kind: NodeKind
    /// Set on anchors that were added to mark an extremum. Absent in projects saved before the feature existed.
    public var inserted: Bool?
    /// Set on the anchors that shape a rounded tip or stroke end. Absent in projects saved before the feature existed.
    public var tip: Bool?
    public init(point: Vec2, handleIn: Vec2, handleOut: Vec2, kind: NodeKind) {
        self.point = point; self.handleIn = handleIn; self.handleOut = handleOut; self.kind = kind
    }
    public var hasHandleIn: Bool { (handleIn - point).lengthSquared > 1e-6 }
    public var hasHandleOut: Bool { (handleOut - point).lengthSquared > 1e-6 }
}

/// A closed path made of cubic segments.
public struct BezierPath: Codable, Hashable, Sendable {
    public var nodes: [Node]
    public var isCounter: Bool
    public init(nodes: [Node], isCounter: Bool = false) { self.nodes = nodes; self.isCounter = isCounter }

    public var segmentCount: Int { nodes.count }
    public func segment(_ i: Int) -> Cubic {
        let a = nodes[i], b = nodes[(i + 1) % nodes.count]
        return Cubic(a.point, a.handleOut, b.handleIn, b.point)
    }
    public func isLine(_ i: Int) -> Bool {
        let a = nodes[i], b = nodes[(i + 1) % nodes.count]
        return !a.hasHandleOut && !b.hasHandleIn
    }
    public func flattened(tolerance: Double = 0.05) -> [Vec2] {
        guard let first = nodes.first else { return [] }
        var out = [first.point]
        for i in 0..<nodes.count {
            if isLine(i) { out.append(nodes[(i + 1) % nodes.count].point) } else { segment(i).appendFlattened(to: &out, tolerance: tolerance) }
        }
        out.removeLast()
        return out
    }
    public var signedArea: Double { (0..<nodes.count).reduce(0) { $0 + segment($1).areaTerm } }
    public var bounds: Box {
        var b = Box.empty
        for i in 0..<nodes.count {
            let s = segment(i)
            for k in 0...8 { b.add(s.point(Double(k) / 8)) }
        }
        return b
    }
}

public enum ElementKind: String, Codable, Sendable { case letterform, dot, mark }

/// One piece of ink: an outer edge together with the counters inside it.
public struct Element: Codable, Hashable, Identifiable, Sendable {
    public var id: Int
    public var paths: [BezierPath]
    public var fill: RGBA
    public var kind: ElementKind
    public var bounds: Box
    public init(id: Int, paths: [BezierPath], fill: RGBA, kind: ElementKind) {
        self.id = id; self.paths = paths; self.fill = fill; self.kind = kind
        self.bounds = paths.first?.bounds ?? .empty
    }
    public mutating func updateBounds() {
        var b = Box.empty
        for p in paths { b.add(p.bounds) }
        bounds = b
    }
    public var nodeCount: Int { paths.reduce(0) { $0 + $1.nodes.count } }
}

public struct Artwork: Codable, Hashable, Sendable {
    /// Size in source pixels. All geometry uses the same units, y pointing down.
    public var width: Double
    public var height: Double
    public var dpi: Double
    public var elements: [Element]
    /// `nil` is a transparent background.
    public var background: RGBA?
    public init(width: Double, height: Double, dpi: Double, elements: [Element] = [], background: RGBA? = nil) {
        self.width = width; self.height = height; self.dpi = dpi; self.elements = elements; self.background = background
    }
    public var nodeCount: Int { elements.reduce(0) { $0 + $1.nodeCount } }
    public var pathCount: Int { elements.reduce(0) { $0 + $1.paths.count } }
    public func index(of id: Int) -> Int? { elements.firstIndex { $0.id == id } }
}

// MARK: - Settings

public enum Preset: String, Codable, CaseIterable, Identifiable, Sendable {
    case subtle, professional, precision
    public var id: String { rawValue }
    public var title: String { rawValue.capitalized }
    public var summary: String {
        switch self {
        case .subtle: return "Stays closest to the scan. Clears pixel steps and small ripples, with a few more nodes."
        case .professional: return "Redraws letters in clean single sweeps with lightly rounded tips, and nodes on the extrema. Bumps go and worn ends are completed."
        case .precision: return "The fewest nodes and the smoothest curves. Small irregularities are reshaped, so protect details by hand."
        }
    }
    public var settings: RefineSettings {
        var s = RefineSettings()
        switch self {
        case .subtle:
            s.curveSmoothness = 0.25; s.anchorReduction = 0.25; s.shapePreservation = 0.85
            s.cornerSensitivity = 0.60; s.handleOptimization = 0.35; s.detailPreservation = 0.80
            s.cornerRounding = 0.20; s.strokeStraightness = 0.10
        case .professional:
            s.curveSmoothness = 0.55; s.anchorReduction = 0.55; s.shapePreservation = 0.65
            s.cornerSensitivity = 0.50; s.handleOptimization = 0.60; s.detailPreservation = 0.55
            s.cornerRounding = 0.25; s.strokeStraightness = 0.30
        case .precision:
            s.curveSmoothness = 0.80; s.anchorReduction = 0.75; s.shapePreservation = 0.45
            s.cornerSensitivity = 0.45; s.handleOptimization = 0.80; s.detailPreservation = 0.35
            s.cornerRounding = 0.30; s.strokeStraightness = 0.50
        }
        return s
    }
}

public extension Preset {
    /// The preset these settings came from. Stroke thickness and extremum nodes are choices of their own, so they are ignored.
    static func matching(_ s: RefineSettings) -> Preset? { allCases.first { $0.applied(to: s) == s } }
    /// This preset, keeping the settings that presets do not cover.
    func applied(to s: RefineSettings) -> RefineSettings {
        var r = settings
        r.strokeThickness = s.strokeThickness; r.addExtrema = s.addExtrema
        return r
    }
}

/// Controls for contour refinement and curve fitting. All sliders run 0...1 unless noted.
public struct RefineSettings: Codable, Hashable, Sendable {
    /// How long a ripple along the edge may be and still count as roughness.
    public var curveSmoothness = 0.55
    /// How far the fitted curve may sit from the refined edge, traded for fewer anchors.
    public var anchorReduction = 0.55
    /// Hard limit on how far any point of the edge may move. 1 is the tightest.
    public var shapePreservation = 0.65
    /// How readily a turn in the edge is kept as a corner.
    public var cornerSensitivity = 0.50
    /// How strongly handles are balanced for even flow through smooth anchors.
    public var handleOptimization = 0.60
    /// How readily small features are treated as intentional.
    public var detailPreservation = 0.55
    /// Change in stroke thickness, in source pixels. 0 leaves strokes as written.
    public var strokeThickness = 0.0
    /// Rounds the tips of strokes and dots. 0.25 is the light rounding of a cut nib, 0 leaves them pointed.
    public var cornerRounding = 0.25
    /// Steadies long strokes that waver from a clean line or a single sweep.
    public var strokeStraightness = 0.30
    /// Puts an anchor with level or upright handles at every leftmost, rightmost, topmost and bottommost point of the curves.
    public var addExtrema = true
    /// Rounding of tips, where 1 is the usual light one.
    var tipRounding: Double { cornerRounding <= 0.25 ? cornerRounding / 0.25 : 1 + (cornerRounding - 0.25) * 2.4 }
    public init() {}

    // Projects saved before a control existed open with that control at rest.
    private enum Key: String, CodingKey {
        case curveSmoothness, anchorReduction, shapePreservation, cornerSensitivity, handleOptimization, detailPreservation, strokeThickness, cornerRounding, strokeStraightness, addExtrema
    }
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: Key.self)
        func v(_ k: Key, _ rest: Double) throws -> Double { try c.decodeIfPresent(Double.self, forKey: k) ?? rest }
        curveSmoothness = try v(.curveSmoothness, 0.55); anchorReduction = try v(.anchorReduction, 0.55)
        shapePreservation = try v(.shapePreservation, 0.65); cornerSensitivity = try v(.cornerSensitivity, 0.5)
        handleOptimization = try v(.handleOptimization, 0.6); detailPreservation = try v(.detailPreservation, 0.55)
        strokeThickness = try v(.strokeThickness, 0); cornerRounding = try v(.cornerRounding, 0); strokeStraightness = try v(.strokeStraightness, 0)
        addExtrema = try c.decodeIfPresent(Bool.self, forKey: .addExtrema) ?? false
    }
    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: Key.self)
        try c.encode(curveSmoothness, forKey: .curveSmoothness); try c.encode(anchorReduction, forKey: .anchorReduction)
        try c.encode(shapePreservation, forKey: .shapePreservation); try c.encode(cornerSensitivity, forKey: .cornerSensitivity)
        try c.encode(handleOptimization, forKey: .handleOptimization); try c.encode(detailPreservation, forKey: .detailPreservation)
        try c.encode(strokeThickness, forKey: .strokeThickness); try c.encode(cornerRounding, forKey: .cornerRounding)
        try c.encode(strokeStraightness, forKey: .strokeStraightness); try c.encode(addExtrema, forKey: .addExtrema)
    }
}

public enum InkPolarity: String, Codable, CaseIterable, Identifiable, Sendable {
    case automatic, dark, light
    public var id: String { rawValue }
}

/// Controls for finding the ink in a scan.
public struct ScanSettings: Codable, Hashable, Sendable {
    public var polarity = InkPolarity.automatic
    /// Ink level at which the edge is drawn: 0 is paper, 1 is full ink.
    public var threshold = 0.5
    /// Evens out shading and yellowed paper.
    public var evenLighting = true
    /// Edge-preserving clean-up of paper grain, 0...1.
    public var denoise = 0.0
    /// Size below which isolated specks and pinholes are dropped, 0...1.
    public var noiseRemoval = 0.4
    public init() {}
}

/// A brushed area where the user asks for more or less refinement than the sliders give.
public struct DetailStroke: Codable, Hashable, Sendable {
    public var center: Vec2
    public var radius: Double
    /// -1 protects the original edge, +1 refines it further.
    public var strength: Double
    public init(center: Vec2, radius: Double, strength: Double) { self.center = center; self.radius = radius; self.strength = strength }
}
