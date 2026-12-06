// By Dennis Müller

/// Defines the complete, user-facing catalog of demo examples.
enum DemoCatalog {
  static let sections: [DemoCatalogSection] = [
    DemoCatalogSection(
      id: "canvases",
      title: "Canvases",
      summary: "Core canvas and region rendering demos.",
      examples: [
        DemoCatalogExample(
          destination: .tiledCanvas,
          title: "Tiled Canvas",
          summary: "Seamless repeatable background",
          systemImage: "square.grid.3x3.fill",
        ),
        DemoCatalogExample(
          destination: .finiteCanvas,
          title: "Finite Canvas",
          summary: "Pinned symbols and organic fill",
          systemImage: "rectangle.and.pencil.and.ellipsis",
        ),
        DemoCatalogExample(
          destination: .mosaicCanvas,
          title: "Mosaic Canvas (Live)",
          summary: "Native mosaics using standard Tessera canvas",
          systemImage: "rectangle.stack.fill",
        ),
        DemoCatalogExample(
          destination: .mosaicSnapshot,
          title: "Mosaic Snapshot",
          summary: "Native mosaics with snapshot reuse",
          systemImage: "square.grid.3x3.square",
        ),
        DemoCatalogExample(
          destination: .gridPlacement,
          title: "Grid Placement",
          summary: "Interleaved lattice via symbol phases",
          systemImage: "square.grid.2x2",
        ),
        DemoCatalogExample(
          destination: .fixedCellGrid,
          title: "Fixed Cell Grid",
          summary: "Square cells with clipped edges",
          systemImage: "squareshape.split.3x3",
        ),
        DemoCatalogExample(
          destination: .gridColumnMajor,
          title: "Grid Column Major",
          summary: "Top-to-bottom symbol assignment order",
          systemImage: "arrow.down.to.line.compact",
        ),
        DemoCatalogExample(
          destination: .gridSubgrids,
          title: "Grid Subgrids",
          summary: "Dedicated symbol pools in sub-areas",
          systemImage: "square.grid.3x3",
        ),
        DemoCatalogExample(
          destination: .denseOrganic,
          title: "Dense Organic",
          summary: "Candidate-scored organic fill",
          systemImage: "circle.grid.cross",
        ),
        DemoCatalogExample(
          destination: .denseOrganicRegion,
          title: "Dense Organic Region",
          summary: "Dense fill clipped to an outline",
          systemImage: "seal.fill",
        ),
        DemoCatalogExample(
          destination: .blueNoiseOrganic,
          title: "Blue-Noise Organic",
          summary: "Even Poisson-disk packing with relaxation",
          systemImage: "aqi.medium",
        ),
        DemoCatalogExample(
          destination: .choiceSymbols,
          title: "Choice Symbols",
          summary: "One symbol resolves weighted variants",
          systemImage: "dice",
        ),
        DemoCatalogExample(
          destination: .choiceIndexSequence,
          title: "Choice Index Sequence",
          summary: "Explicit child index placement order",
          systemImage: "list.number",
        ),
        DemoCatalogExample(
          destination: .polygonRegion,
          title: "Polygon Region",
          summary: "Fill an arbitrary outline",
          systemImage: "scribble.variable",
        ),
        DemoCatalogExample(
          destination: .alphaMaskRegion,
          title: "Alpha Mask Region",
          summary: "Fill the shape of a view",
          systemImage: "circle.hexagonpath.fill",
        ),
      ],
    ),
    DemoCatalogSection(
      id: "lattices-and-symmetry",
      title: "Lattices & Symmetry",
      summary: "Generalized lattices, all 17 wallpaper symmetry groups, quadtree Truchet, matrices, and multi-layer stacks.",
      examples: [
        DemoCatalogExample(
          destination: .wallpaperSymmetryExplorer,
          title: "Wallpaper Symmetries",
          summary: "All 17 crystallographic groups from one motif",
          systemImage: "snowflake",
        ),
        DemoCatalogExample(
          destination: .latticeGeometries,
          title: "Lattice Geometries",
          summary: "Hexagonal, triangular, diamond, brick, herringbone, basketweave",
          systemImage: "hexagon.fill",
        ),
        DemoCatalogExample(
          destination: .multiScaleTruchet,
          title: "Multi-Scale Truchet",
          summary: "Quadtree subdivision with discrete 90° turns",
          systemImage: "square.split.2x2",
        ),
        DemoCatalogExample(
          destination: .matrixWeaving,
          title: "Matrix & Mirror Weaves",
          summary: "2D pattern matrices and column-mirror chevrons",
          systemImage: "checkerboard.rectangle",
        ),
        DemoCatalogExample(
          destination: .multiLayerPattern,
          title: "Multi-Layer Patterns",
          summary: "Hero + filler avoidance and layered argyle plaid",
          systemImage: "square.3.layers.3d",
        ),
      ],
    ),
    DemoCatalogSection(
      id: "spatial-steering",
      title: "Spatial Steering",
      summary: "Gradient and radial steering controls for spacing, scale, and rotation.",
      examples: [
        DemoCatalogExample(
          destination: .organicSpacingGradient,
          title: "Organic Spacing Gradient",
          summary: "Dense top, spacious bottom",
          systemImage: "arrow.down.to.line.compact",
        ),
        DemoCatalogExample(
          destination: .organicScaleGradient,
          title: "Organic Scale Gradient",
          summary: "Small left, large right",
          systemImage: "arrow.left.and.right.righttriangle.left.righttriangle.right",
        ),
        DemoCatalogExample(
          destination: .gridScaleGradient,
          title: "Grid Scale Gradient",
          summary: "Diagonal size steering",
          systemImage: "arrow.down.right.and.arrow.up.left",
        ),
        DemoCatalogExample(
          destination: .organicRadialScale,
          title: "Organic Radial Scale",
          summary: "Center small, edges large",
          systemImage: "circle.lefthalf.filled",
        ),
        DemoCatalogExample(
          destination: .organicRotationGradient,
          title: "Organic Rotation Gradient",
          summary: "Top-to-bottom rotation offset",
          systemImage: "arrow.clockwise.circle",
        ),
        DemoCatalogExample(
          destination: .gridRadialRotation,
          title: "Grid Radial Rotation",
          summary: "Center calm, edges rotated",
          systemImage: "scope",
        ),
        DemoCatalogExample(
          destination: .gridRotationGradient,
          title: "Grid Rotation Gradient",
          summary: "Left-to-right rotation multiplier",
          systemImage: "arrow.left.and.right.circle",
        ),
        DemoCatalogExample(
          destination: .seamlessWaveField,
          title: "Seamless Wave Field",
          summary: "Periodic op-art scale and opacity waves",
          systemImage: "waveform.path",
        ),
        DemoCatalogExample(
          destination: .seamlessNoiseFlow,
          title: "Seamless Noise Flow",
          summary: "4D-torus seamless noise with field-aligned rotation",
          systemImage: "wind",
        ),
      ],
    ),
    DemoCatalogSection(
      id: "tools",
      title: "Tools",
      summary: "Utility screens that help inspect and tune symbols.",
      examples: [
        DemoCatalogExample(
          destination: .collisionShapeEditor,
          title: "Collision Shape Editor",
          summary: "Edit symbol collision geometry",
          systemImage: "viewfinder",
        ),
      ],
    ),
  ]
}
