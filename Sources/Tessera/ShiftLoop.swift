// By Dennis Müller

import CoreGraphics
import Foundation
import TesseraCore
import TesseraPlacementEngines

public extension Pattern {
  /// Whether a layer uses `LatticeGeometry.star`, which can rearrange itself in a seamless loop.
  var canShift: Bool {
    placement.shift != nil || additionalLayers.contains { $0.placement.shift != nil }
  }

  /// How many seconds a `TesseraShiftLoop` of the pattern takes at a calm pace, or `nil` without a star layout.
  var shiftDuration: Double? {
    TesseraShiftLoop.steps(for: ([placement] + additionalLayers.map(\.placement)).compactMap(\.star))
      .map { Double($0) / TesseraShiftLoop.stepsPerSecond }
  }

  /// The pattern with every star layout moved on by `amount`. A whole number changes nothing.
  func shifted(by amount: Double) -> Self {
    var copy = self
    copy.placement.shift? += amount
    for index in copy.additionalLayers.indices { copy.additionalLayers[index].placement.shift? += amount }
    return copy
  }

  /// The pattern with one star layout at `shift`.
  internal func shifting(_ target: TesseraShiftLoop.Target, to shift: Double) -> Self {
    var copy = self
    switch target {
    case .base: copy.placement.shift = shift
    case let .layer(id):
      for index in copy.additionalLayers.indices where copy.additionalLayers[index].id == id {
        copy.additionalLayers[index].placement.shift = shift
      }
    }
    return copy
  }
}

extension TesseraPlacement {
  var star: LatticeStar? {
    guard case let .lattice(lattice) = self, case let .star(star, _) = lattice.geometry else { return nil }

    return star
  }

  var shift: Double? {
    get {
      guard case let .lattice(lattice) = self, case let .star(_, shift) = lattice.geometry else { return nil }

      return shift
    }
    set {
      guard let newValue, case var .lattice(lattice) = self, case let .star(star, _) = lattice.geometry else { return }

      lattice.geometry = .star(star, shift: newValue)
      self = .lattice(lattice)
    }
  }
}

/// A star layout that keeps rearranging itself and ends exactly where it began.
///
/// Shapes that trade places circle around each other, and a spot that gets another shape closes before it opens again.
/// Layers without a star layout stay still.
public struct TesseraShiftLoop: Sendable {
  /// The star layout a control rearranges.
  public enum Target: Hashable, Sendable {
    case base
    case layer(UUID)
  }

  /// One spot on its way through the layout.
  fileprivate struct Route: Sendable {
    struct Stop: Sendable {
      var position: CGPoint
      var angle, scale, opacity, morph, color: Double
      /// Half the way to the closest neighbor.
      var room: Double
      /// Which of `looks` the spot shows.
      var look: Int
      /// Decides the color of the tile behind the shape.
      var number: Int
      /// The way to the next stop.
      var dx = 0.0, dy = 0.0, turn = 0.0
    }

    var start: Int
    /// Every shape the spot shows along the way.
    var looks: [SnapshotPlacementDescriptor] = []
    var stops: [Stop] = []
    /// The spot never disappears. After its last stop it's back at the first one.
    var repeats = false
  }

  fileprivate static let stepsPerSecond = 16.0
  /// How long a shape takes from one spot to the next, in steps.
  private static let reach = 7.0

  /// How many seconds the loop takes at a calm pace.
  public var duration: Double { Double(steps) / Self.stepsPerSecond }
  /// The size of every snapshot.
  public var size: CGSize { still.size }

  /// Layouts in which shapes move on more often take longer.
  fileprivate static func steps(for stars: [LatticeStar]) -> Int? {
    stars.isEmpty ? nil : Int(stepsPerSecond) * (stars.allSatisfy { $0 == .eight } ? 12 : 20)
  }

  private let still: TesseraSnapshot
  private let steps: Int
  /// Follows a control instead of playing on its own.
  private let isScrubbed: Bool
  private var baseRoutes: [Route]?
  private var layerRoutes: [UUID: [Route]] = [:]

  /// Prepares the loop, or returns `nil` when no layer of `pattern` has a star layout.
  ///
  /// It begins with the pattern as it is. With `scrubbing`, only that layer moves and the time is its own `shift`, so a
  /// control can move back and forth through the loop. With `varyingRepeats`, every repeat of a tile gets its own
  /// arrangement, like in `TesseraRenderer.varyingRepeats(in:covering:)` for a picture of that size.
  public init?(
    pattern: Pattern, mode: Mode, seed: Seed = .automatic, region: Region = .rectangle,
    regionRendering: RegionRendering = .clipped, pinnedSymbols: [PinnedSymbol] = [], scrubbing target: Target? = nil,
    varyingRepeats area: CGSize? = nil,
  ) async throws {
    try await self.init(pattern: pattern, mode: mode, seed: seed, region: region, regionRendering: regionRendering,
                        pinnedSymbols: pinnedSymbols, scrubbing: target, varyingRepeats: area, fitMeasurements: nil)
  }

  /// Prepare a preview with the canvas’s Fit measurements. Omit them for export.
  public init?(
    pattern: Pattern, mode: Mode, seed: Seed = .automatic, region: Region = .rectangle,
    regionRendering: RegionRendering = .clipped, pinnedSymbols: [PinnedSymbol] = [], scrubbing target: Target? = nil,
    varyingRepeats area: CGSize? = nil, fitMeasurements: TesseraRenderer.FitMeasurements.Use?,
  ) async throws {
    let layers = [(Target.base, pattern.placement)] + pattern.additionalLayers
      .map { (Target.layer($0.id), $0.placement) }
    let stars = layers.filter { target == nil || target == $0.0 }.compactMap(\.1.star)
    guard let playing = Self.steps(for: stars) else { return nil }

    // Every whole percent of a control is a layout of its own.
    let steps = target == nil ? playing : 200
    self.steps = steps
    isScrubbed = target != nil

    let seed = Seed.fixed(TesseraRenderer(pattern).resolveSeed(seed))
    @Sendable func arrange(_ pattern: Pattern) async throws -> TesseraSnapshot {
      let renderer = TesseraRenderer(pattern)
      let snapshot = try await renderer.makeSnapshot(
        mode: mode, seed: seed, region: region, regionRendering: regionRendering, pinnedSymbols: pinnedSymbols,
        fitMeasurements: fitMeasurements,
      )
      guard let area else { return snapshot }

      return try await renderer.varyingRepeats(in: snapshot, covering: area) ?? snapshot
    }
    var still = try await arrange(pattern)
    still.renderModel.fit?.holdStyle()
    self.still = still
    var plain = pattern
    plain.fit = nil
    let isBaseShifting = pattern.placement.shift != nil && (target == nil || target == .base)
    let shifting = Set(pattern.additionalLayers.filter {
      $0.placement.shift != nil && (target == nil || target == .layer($0.id))
    }.map(\.id))
    // Layers at rest take no part, unless a moving one follows them. A scattered layer alone can take longer than
    // everything else.
    let moving = pattern.additionalLayers.filter { layer in
      if case .attachToAnchors = layer.interaction { true } else { shifting.contains(layer.id) }
    }
    if moving.allSatisfy({ $0.interaction == .independent }) {
      plain.additionalLayers = moving
      if !isBaseShifting { plain.symbols = [] }
    }
    let base = plain
    // A snapshot also owns the draw list and resolved artwork. Keep only the
    // placements that will actually move across the lifetime of the loop.
    let tracks: [Target] = (isBaseShifting ? [.base] : []) + still.renderModel.additionalLayers.compactMap { layer in
      layer.isAttachedToShapes || shifting.contains(layer.id) ? .layer(layer.id) : nil
    }
    // Varying repeats can change the tile itself, so only a fixed region can share the first frame's masks.
    let fixed = area == nil ? MosaicPlacementPlanner.FixedRegion(still, pattern: base, pins: pinnedSymbols) : nil
    let frames = try await Self.buildSteps(steps) { step in
      let amount = Double(step) / Double(steps)
      let shifted = target.map { base.shifting($0, to: amount) } ?? base.shifted(by: amount)
      let layout: MosaicPlacementPlanner.Layout
      if let fixed {
        layout = try await fixed.layout(for: shifted)
      } else {
        let model = try await arrange(shifted).renderModel
        layout = (model.basePlacements, model.additionalLayers)
      }
      return tracks.map { track in
        switch track {
        case .base: layout.base
        case let .layer(id): layout.layers.first { $0.id == id }?.placements ?? []
        }
      }
    }
    let visit = target == nil ? Int(Self.reach * 3.5) : 0
    for (index, track) in tracks.enumerated() {
      let routes = try await Self.routes(
        through: frames.map { $0[index] }, size: still.size, wraps: still.wrapsPlacements, shortestVisit: visit,
      )
      switch track {
      case .base: baseRoutes = routes
      case let .layer(id): layerRoutes[id] = routes
      }
    }
  }

  /// The pattern at `time`, from `0` to `1`. Both ends are the same.
  ///
  /// Shapes on their way between two spots come to rest as `settled` goes to `1`, where the layout is the one the
  /// pattern itself has at that shift.
  public func snapshot(at time: Double, settled: Double = 0) -> TesseraSnapshot {
    let reach = Self.reach + (0.5 - Self.reach) * max(0, min(1, settled))
    let time = (time - time.rounded(.down)) * Double(steps)
    var copy = still
    if let baseRoutes {
      copy.renderModel.baseDrawing = drawing(copy.renderModel.baseDrawing, along: baseRoutes, at: time, reach: reach)
    }
    for index in copy.renderModel.additionalLayers.indices {
      guard let routes = layerRoutes[copy.renderModel.additionalLayers[index].id] else { continue }

      copy.renderModel.additionalLayers[index].drawing = drawing(
        copy.renderModel.additionalLayers[index].drawing, along: routes, at: time, reach: reach,
      )
    }
    copy.updateFit()
    return copy
  }

  private func drawing(
    _ drawing: SnapshotLayerDrawing, along routes: [Route], at time: Double, reach: Double,
  ) -> SnapshotLayerDrawing {
    let steps = Double(steps)
    var spots: [(placement: SnapshotPlacementDescriptor, room: Double)] = []
    spots.reserveCapacity(routes.count)
    for route in routes {
      // A route can be longer than the loop. Then several shapes are on it, one loop apart.
      let length = Double(route.stops.count)
      var now = time - Double(route.start)
      if route.repeats {
        for lap in 0..<max(1, route.stops.count / self.steps) {
          let time = now + Double(lap) * steps
          guard let initial = spot(on: route, at: time, reach: reach) else { continue }

          let offset = lead(at: initial.placement.position)
          if offset == 0 {
            spots.append(initial)
          } else if let adjusted = spot(on: route, at: time + offset, reach: reach) {
            spots.append(adjusted)
          }
        }
      } else {
        guard let first = route.stops.first else { continue }

        now += lead(at: first.position)
        now -= ((now + 0.5) / steps).rounded(.down) * steps
        while now < length - 0.5 {
          if let spot = spot(on: route, at: now, reach: reach) { spots.append(spot) }
          now += steps
        }
      }
    }
    // Shapes that come closer than they are at rest give each other room.
    var placements = spots.map(\.placement)
    let width = Double(still.size.width), height = Double(still.size.height)
    let diameter = 2 * (spots.lazy.map(\.room).max() ?? 0)
    Self.neighbors(
      count: spots.count, size: still.size, wraps: still.wrapsPlacements, within: diameter,
      position: { spots[$0].placement.position },
    ) { index, other in
      var dx = Double(spots[other].placement.position.x - spots[index].placement.position.x)
      var dy = Double(spots[other].placement.position.y - spots[index].placement.position.y)
      if still.wrapsPlacements { (dx, dy) = (dx.remainder(dividingBy: width), dy.remainder(dividingBy: height)) }
      let room = spots[index].room + spots[other].room
      guard dx * dx + dy * dy < room * room else { return }

      let scale = max(0.02, hypot(dx, dy) / room)
      placements[index].scale = min(placements[index].scale, spots[index].placement.scale * scale)
      placements[other].scale = min(placements[other].scale, spots[other].placement.scale * scale)
    }
    placements
      .sort { ($0.zIndex, $0.sourceOrder, $0.occurrenceIndex) < ($1.zIndex, $1.sourceOrder, $1.occurrenceIndex) }
    return SnapshotLayerDrawing(
      symbols: drawing.sourceSymbols, placements: placements, pins: drawing.pinnedSymbols,
      copiesPerSet: drawing.copiesPerSet,
    )
  }

  /// How far ahead a spot is. Changes travel through the pattern in waves this way, where the layout alone would often
  /// rearrange a large area at once.
  private func lead(at position: CGPoint) -> Double {
    isScrubbed ? 0 : 12 * sin(2 * .pi * Double(position.x / still.size.width + position.y / still.size.height))
  }

  /// A smooth average of the stops around `time`, which turns jumps into glides.
  private func spot(
    on route: Route, at time: Double, reach: Double,
  ) -> (placement: SnapshotPlacementDescriptor, room: Double)? {
    let count = route.stops.count
    func stop(_ step: Int) -> Route.Stop? {
      if route.repeats { return route.stops[((step % count) + count) % count] }
      return route.stops.indices.contains(step) ? route.stops[step] : nil
    }
    var steps = Int((time - reach).rounded(.up))...Int((time + reach).rounded(.down))
    if !route.repeats { steps = steps.clamped(to: 0...(count - 1)) }
    guard let first = stop(steps.lowerBound), let current = stop(Int(time.rounded())) else { return nil }

    var position = first.position, turned = first.angle
    var total = 0.0, share = 0.0, unchanged = 0.0, room = 0.0, angle = 0.0, scale = 0.0, opacity = 0.0, morph = 0.0,
        color = 0.0
    for step in steps {
      guard let stop = stop(step) else { continue }

      let weight = (1 + cos(.pi * (Double(step) - time) / reach)) / (2 * reach)
      total += weight
      room += weight * stop.room
      if stop.look == current.look {
        share += weight
        if stop.number == current.number { unchanged += weight }
        angle += weight * turned
        scale += weight * stop.scale
        opacity += weight * stop.opacity
        morph += weight * stop.morph
        color += weight * stop.color
      }
      turned += stop.turn
      guard step < steps.upperBound else { break }

      // From 0 to 1 while the spot moves on to its next stop, in a half circle.
      let x = max(-1, min(1, (time - Double(step) - 0.5) / reach))
      let progress = max(0, min(1, (1 + x) / 2 + sin(.pi * x) / (2 * .pi)))
      let bend = (progress * (1 - progress)).squareRoot()
      position.x += stop.dx * progress - stop.dy * bend
      position.y += stop.dy * progress + stop.dx * bend
    }
    // Closed right when the spot changes its shape, and fully open once every stop around has the same.
    let open = max(0, min(1, 1.5 * (2 * share - 1)))
    let size = max(0.02, open * open * (3 - 2 * open))
    var placement = route.looks[current.look]
    // A shape that cycles through colors of its own keeps the same one in a video. Only tiles can fade to another.
    if isScrubbed { placement.occurrenceIndex = current.number } else { placement.tileNumber = current.number }
    if unchanged < 1, let other = steps.lazy.compactMap({ stop($0) }).first(where: {
      $0.look != current.look || $0.number != current.number
    }) {
      let next = route.looks[other.look]
      placement.neighborInTime = .init(
        symbolId: next.renderSymbolId, sourceOrder: next.sourceOrder,
        occurrenceIndex: other.number, tint: next.tint,
        share: min(0.5, 1 - unchanged),
      )
    }
    placement.position = still.wrapsPlacements
      ? ShapePlacementWrapping.wrappedPosition(position, in: still.size) : position
    // Exactly halfway between two settled stops, both cosine weights
    // vanish. The spot is closed here and keeps the nearest stop's ink.
    func mean(_ sum: Double, or value: Double) -> Double { share > 0 ? sum / share : value }
    placement.rotationRadians = mean(angle, or: current.angle)
    placement.scale = mean(scale, or: current.scale) * size
    placement.opacity = mean(opacity, or: current.opacity)
    placement.morphProgress = mean(morph, or: current.morph)
    placement.colorProgress = mean(color, or: current.color)
    return (placement, total > 0 ? room / total * open : 0)
  }

  /// Layout and matching are each independent across steps. Keep at most
  /// one step per processor in flight and restore chronological order.
  private static func buildSteps<Value: Sendable>(
    _ count: Int, _ build: @escaping @Sendable (Int) async throws -> Value,
  ) async throws -> [Value] {
    try await withThrowingTaskGroup(of: (Int, Value).self) { group in
      let capacity = max(1, ProcessInfo.processInfo.activeProcessorCount)
      var results = [Value?](repeating: nil, count: count)
      for step in 0..<count {
        if step >= capacity, let (index, value) = try await group.next() {
          results[index] = value
        }
        try Task.checkCancellation()
        group.addTask {
          try Task.checkCancellation()
          return try await (step, build(step))
        }
      }
      for try await (index, value) in group { results[index] = value }
      try Task.checkCancellation()
      return results.compactMap(\.self)
    }
  }

  /// Visit each potentially overlapping pair once. The same index can
  /// then match points in the next frame, including across a tile seam.
  @discardableResult
  private static func neighbors(
    count: Int, size: CGSize, wraps: Bool, within radius: Double, position: (Int) -> CGPoint,
    visit: (Int, Int) -> Void,
  ) -> MultiCellSpatialGrid {
    var grid = MultiCellSpatialGrid(
      tileSize: size, preferredCellSize: radius, edgeBehavior: wraps ? .seamlessWrapping : .finite,
      expectedColliderCapacity: count,
    )
    for index in 0..<count {
      let point = position(index)
      grid.forEachNeighbor(around: point, radius: radius) { visit(index, $0) }
      grid.insert(colliderIndex: index, position: point, paddedRadius: 0)
    }
    return grid
  }

  /// Follows every spot from step to step. Most stay where they are, and the others go to a free place close by, first
  /// among spots with the same shape.
  private static func routes(
    through frames: [[SnapshotPlacementDescriptor]], size: CGSize, wraps: Bool, shortestVisit: Int,
  ) async throws -> [Route] {
    let shapes = Double(frames.reduce(0) { $0 + $1.count }) / Double(max(1, frames.count))
    let spacing = Double(size.width * size.height / max(1, shapes)).squareRoot()
    let width = Double(size.width), height = Double(size.height)
    @Sendable func way(_ a: SnapshotPlacementDescriptor, _ b: SnapshotPlacementDescriptor) -> (x: Double, y: Double) {
      let dx = Double(b.position.x - a.position.x), dy = Double(b.position.y - a.position.y)
      return wraps ? (dx.remainder(dividingBy: width), dy.remainder(dividingBy: height)) : (dx, dy)
    }
    @Sendable func turn(_ a: SnapshotPlacementDescriptor, _ b: SnapshotPlacementDescriptor) -> Double {
      (b.rotationRadians - a.rotationRadians).remainder(dividingBy: 2 * .pi)
    }
    let matches = try await buildSteps(frames.count) { step in
      let source = frames[step], target = frames[(step + 1) % frames.count]
      var nearest = Array(repeating: spacing * spacing, count: source.count)
      var distinct = true
      var grid = neighbors(
        count: source.count, size: size, wraps: wraps, within: spacing, position: { source[$0].position },
      ) { index, other in
        let delta = way(source[index], source[other])
        let distance = delta.x * delta.x + delta.y * delta.y
        guard distance > 0 else {
          distinct = false
          return
        }

        nearest[index] = min(nearest[index], distance)
        nearest[other] = min(nearest[other], distance)
      }

      func cost(_ a: Int, _ b: Int) -> Double {
        let way = way(source[a], target[b]), turn = turn(source[a], target[b])
        return way.x * way.x + way.y * way.y + turn * turn * spacing * spacing * 0.02
      }

      // A spot can stay with its own shape if its move, including the turn penalty,
      // costs less than travelling a third of the way to its closest neighbor.
      // Every other source would pay more just to reach that target. When all
      // spots agree, sorting pairs and looking for shorter swaps cannot change it.
      let rooms = nearest.map { $0.squareRoot() / 2 }
      if distinct, source.count == target.count, source.indices.allSatisfy({ index in
        source[index].renderSymbolId == target[index].renderSymbolId && 9 * cost(index, index) < nearest[index]
      }) {
        return (rooms: rooms, next: source.indices.map { Optional($0) })
      }

      var links = [Int?](repeating: nil, count: source.count), isTaken = [Bool](repeating: false, count: target.count)
      for keepsShape in [true, false] {
        var pairs: [(cost: Double, source: Int, target: Int)] = []
        // The turn penalty is nonnegative. Only this radius can pass
        // the cost test. Sorting below retains the original tie order.
        let limit = spacing * spacing * 2.6
        for other in target.indices where !isTaken[other] {
          grid.forEachNeighbor(around: target[other].position, radius: limit.squareRoot()) { index in
            guard links[index] == nil,
                  (source[index].renderSymbolId == target[other].renderSymbolId) == keepsShape else { return }

            let cost = cost(index, other)
            if cost < limit { pairs.append((cost, index, other)) }
          }
        }
        pairs.sort { ($0.cost, $0.source, $0.target) < ($1.cost, $1.source, $1.target) }
        for pair in pairs where links[pair.source] == nil && isTaken[pair.target] == false {
          links[pair.source] = pair.target
          isTaken[pair.target] = true
        }
        // The closest pair can leave a long way for the others. Trade while that makes it shorter for everyone.
        let moving = pairs.filter { links[$0.source] == $0.target && $0.cost > 1 }.map(\.source)
        for (position, a) in moving.enumerated() {
          for b in moving[(position + 1)...] where source[a].renderSymbolId == source[b].renderSymbolId {
            guard let toA = links[a], let toB = links[b], target[toA].renderSymbolId == target[toB].renderSymbolId,
                  cost(a, toB) + cost(b, toA) < cost(a, toA) + cost(b, toB) - 1 else { continue }

            (links[a], links[b]) = (toB, toA)
          }
        }
      }
      return (rooms: rooms, next: links)
    }
    var isFirst = frames.map { Array(repeating: true, count: $0.count) }
    for step in frames.indices {
      for case let link? in matches[step].next { isFirst[(step + 1) % frames.count][link] = false }
    }

    var routes: [Route] = [], isUsed = frames.map { Array(repeating: false, count: $0.count) }
    func follow(_ start: Int, _ first: Int) {
      var step = start, index: Int? = first
      var route = Route(start: start)
      while let current = index, isUsed[step][current] == false {
        isUsed[step][current] = true
        let shape = frames[step][current]
        let look = route.looks.firstIndex { $0.renderSymbolId == shape.renderSymbolId } ?? route.looks.count
        if look == route.looks.count { route.looks.append(shape) }
        var stop = Route.Stop(
          position: shape.position, angle: shape.rotationRadians, scale: shape.scale, opacity: shape.opacity,
          morph: shape.morphProgress, color: shape.colorProgress, room: matches[step].rooms[current], look: look,
          number: shape.occurrenceIndex,
        )
        index = matches[step].next[current]
        step = (step + 1) % frames.count
        if let index {
          (stop.dx, stop.dy) = way(shape, frames[step][index])
          stop.turn = turn(shape, frames[step][index])
        }
        route.stops.append(stop)
      }
      route.repeats = index != nil
      route.skipShortVisits(under: shortestVisit)
      if shortestVisit > 0 { route.holdColors(loop: frames.count) }
      routes.append(route)
    }
    // Spots that appear along the way come first. Everything left goes around in circles.
    for step in frames.indices {
      try Task.checkCancellation()
      for index in frames[step].indices where isFirst[step][index] { follow(step, index) }
    }
    for index in frames.first?.indices ?? 0..<0 where isUsed[0][index] == false { follow(0, index) }
    return routes
  }
}

private extension TesseraShiftLoop.Route {
  /// Starts every spot in the color the pattern has there and keeps it. A shape that ends the loop in the place of one
  /// with another color takes it on during its longest move.
  mutating func holdColors(loop steps: Int) {
    let count = stops.count, shapes = stops.map(\.look), numbers = stops.map(\.number)
    let origin = repeats ? shapes.indices.first { shapes[$0] != shapes[($0 + count - 1) % count] } ?? 0 : 0
    var visits: [[Int]] = []
    for step in 0..<count {
      let index = (origin + step) % count
      if let last = visits.last?.last, shapes[last] == shapes[index] {
        visits[visits.count - 1].append(index)
      } else {
        visits.append([index])
      }
    }
    func move(_ index: Int) -> Double { stops[index].dx * stops[index].dx + stops[index].dy * stops[index].dy }
    for visit in visits {
      // The places in the visit where a loop begins.
      let begins = visit.indices.filter { (start + visit[$0]) % steps == 0 }
      // Without any other shape on the route, the last stop leads back to the first one.
      let ends = begins.dropFirst() + (repeats && visits.count == 1 ? [count] : [])
      var changes = zip(begins, ends).map { from, to in
        (at: (from..<to).max { move(visit[$0]) < move(visit[$1]) }!, number: numbers[visit[to % visit.count]])
      }[...]
      var number = numbers[visit[begins.first ?? visit.count / 2]]
      for (place, index) in visit.enumerated() {
        stops[index].number = number
        if let change = changes.first, change.at == place {
          number = change.number
          changes.removeFirst()
        }
      }
    }
  }

  /// Keeps the shape before when another one would only show up for a moment.
  mutating func skipShortVisits(under length: Int) {
    let count = stops.count
    // Start where the shape changes, so a visit across the seam of the loop stays in one piece.
    guard let seam = stops.indices.first(where: { stops[$0].look != stops[($0 + count - 1) % count].look })
    else { return }

    var visits: [(start: Int, length: Int)] = []
    let origin = repeats ? seam : 0
    for step in 0..<count {
      if step > 0, stops[(origin + step) % count].look == stops[(origin + step - 1) % count].look {
        visits[visits.count - 1].length += 1
      } else {
        visits.append((step, 1))
      }
    }
    guard let longest = visits.indices.max(by: { visits[$0].length < visits[$1].length }) else { return }

    // Going on from the longest visit always has a shape to keep.
    func cover(_ visit: Int, with source: Int) {
      let kept = stops[source]
      for step in visits[visit].start..<(visits[visit].start + visits[visit].length) {
        let index = (origin + step) % count
        (stops[index].look, stops[index].scale) = (kept.look, kept.scale)
      }
    }
    for visit in visits.indices where visit > longest && visits[visit].length < length {
      cover(visit, with: (origin + visits[visit].start - 1) % count)
    }
    for visit in visits.indices.reversed() where visit < longest && visits[visit].length < length {
      cover(visit, with: (origin + visits[visit].start + visits[visit].length) % count)
    }
  }
}
