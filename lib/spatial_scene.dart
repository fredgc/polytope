// Copyright 2026 Google LLC
//
// Licensed under the Apache License, Version 2.0 (the "License");
// you may not use this file except in compliance with the License.
// You may obtain a copy of the License at
//
//      http://www.apache.org/licenses/LICENSE-2.0
//
// Unless required by applicable law or agreed to in writing, software
// distributed under the License is distributed on an "AS IS" BASIS,
// WITHOUT WARRANTIES OR CONDITIONS OF ANY KIND, either express or implied.
// See the License for the specific language governing permissions and
// limitations under the License.

import 'dart:math' as math;
import 'dart:typed_data';
import 'package:flutter/material.dart';

import 'color.dart';
import 'polytope.dart';
import 'scene.dart';
import 'slice.dart';
import 'transform.dart';
import 'vector.dart';

/// A 3D sphere instance for rendering in XR.
class SphereInstance {
  final double x;
  final double y;
  final double z;
  final double radius;
  final Color color;

  const SphereInstance({
    required this.x,
    required this.y,
    required this.z,
    required this.radius,
    required this.color,
  });

  /// Writes 8 floats into [buffer] starting at [offset]:
  /// `[x, y, z, radius, r, g, b, a]`.
  void writeToBuffer(Float32List buffer, int offset) {
    buffer[offset] = x;
    buffer[offset + 1] = y;
    buffer[offset + 2] = z;
    buffer[offset + 3] = radius;
    buffer[offset + 4] = color.red / 255.0;
    buffer[offset + 5] = color.green / 255.0;
    buffer[offset + 6] = color.blue / 255.0;
    buffer[offset + 7] = color.opacity;
  }
}

/// A 3D cylinder (tube) instance for rendering in XR.
class CylinderInstance {
  final double x1;
  final double y1;
  final double z1;
  final double x2;
  final double y2;
  final double z2;
  final double radius;
  final Color color;

  const CylinderInstance({
    required this.x1,
    required this.y1,
    required this.z1,
    required this.x2,
    required this.y2,
    required this.z2,
    required this.radius,
    required this.color,
  });

  /// Writes 12 floats into [buffer] starting at [offset]:
  /// `[x1, y1, z1, x2, y2, z2, radius, r, g, b, a, 0.0]`.
  void writeToBuffer(Float32List buffer, int offset) {
    buffer[offset] = x1;
    buffer[offset + 1] = y1;
    buffer[offset + 2] = z1;
    buffer[offset + 3] = x2;
    buffer[offset + 4] = y2;
    buffer[offset + 5] = z2;
    buffer[offset + 6] = radius;
    buffer[offset + 7] = color.red / 255.0;
    buffer[offset + 8] = color.green / 255.0;
    buffer[offset + 9] = color.blue / 255.0;
    buffer[offset + 10] = color.opacity;
    buffer[offset + 11] = 0.0;
  }
}

/// Spatial 3D representation of a polytope and its slice, ready for XR rendering.
class SpatialScene {
  /// Overall scale factor for world space (in meters, e.g. 0.35m radius).
  double worldScale = 0.35;

  /// Base radii in meters at default thickness/size setting (2.0).
  static const double baseVertexRadius = 0.012;
  static const double baseEdgeRadius = 0.007;

  /// Active radii in meters (updated from Settings in [updateFromScene]).
  double vertexRadius = baseVertexRadius;
  double edgeRadius = baseEdgeRadius;
  double sliceVertexRadius = baseVertexRadius;
  double sliceEdgeRadius = baseEdgeRadius;

  final List<SphereInstance> spheres = [];
  final List<CylinderInstance> cylinders = [];

  Float32List _sphereBuffer = Float32List(0);
  Float32List _cylinderBuffer = Float32List(0);

  Float32List get sphereBuffer => _sphereBuffer;
  Float32List get cylinderBuffer => _cylinderBuffer;

  int get sphereCount => spheres.length;
  int get cylinderCount => cylinders.length;

  /// Returns a thickness scale factor in [0.2, 1.0] based on [edgeCount].
  /// Keeps the 3D simplex (6 edges) at 1.0, reduces the 4D cube (32 edges)
  /// to ~0.43, and clamps dense polytopes (600-cell with 720 edges, 120-cell
  /// with 1200 edges) at 0.2.
  static double edgeThicknessScale(int edgeCount) {
    if (edgeCount <= 6) return 1.0;
    return math.sqrt(6.0 / edgeCount).clamp(0.2, 1.0);
  }

  /// Updates spatial geometry from the 2D [scene].
  void updateFromScene(Scene scene) {
    final double densityScale = edgeThicknessScale(scene.polytope.edges.length);
    final double polyEdgeScale = Scene.poly_edge_thickness.value / 2.0;
    final double sliceEdgeScale = Slice.slice_edge_thickness.value / 2.0;
    final double vertexScale = Scene.vertex_radius.value / 2.0;
    edgeRadius = baseEdgeRadius * polyEdgeScale * densityScale;
    sliceEdgeRadius = baseEdgeRadius * sliceEdgeScale * densityScale;
    vertexRadius = baseVertexRadius * vertexScale * densityScale;
    sliceVertexRadius = baseVertexRadius * vertexScale * densityScale;

    update(
      scene.polytope,
      scene.slice,
      scene.transform,
      polyColor: Scene.poly_color.value,
      sliceColor: Slice.slice_color.value,
      colorByX4: Scene.color_by_x4.value,
      sliceColorByX4: Slice.slice_color_by_x4.value,
    );
  }

  /// Updates spatial geometry directly from polytope and slice parameters.
  void update(
    Polytope polytope,
    Slice? slice,
    CoordinateTransform transform, {
    Color polyColor = Colors.white,
    Color sliceColor = Colors.yellow,
    bool colorByX4 = false,
    bool sliceColorByX4 = false,
  }) {
    spheres.clear();
    cylinders.clear();

    // 1. Add polytope vertices (shaded spheres).
    for (Vertex v in polytope.vertices) {
      Point p = v.vertex;
      spheres.add(SphereInstance(
        x: p.wx * worldScale,
        y: p.wy * worldScale,
        z: p.wz * worldScale,
        radius: vertexRadius,
        color: colorByX4 ? Scene.x4Color(p.wx4) : polyColor,
      ));
    }

    // 2. Add polytope edges (shaded cylinders / tubes).
    for (Polytope edge in polytope.edges) {
      if (edge.cells.length == 2) {
        Vertex v1 = edge.cells.elementAt(0) as Vertex;
        Vertex v2 = edge.cells.elementAt(1) as Vertex;
        Point p1 = v1.vertex;
        Point p2 = v2.vertex;
        cylinders.add(CylinderInstance(
          x1: p1.wx * worldScale,
          y1: p1.wy * worldScale,
          z1: p1.wz * worldScale,
          x2: p2.wx * worldScale,
          y2: p2.wy * worldScale,
          z2: p2.wz * worldScale,
          radius: edgeRadius,
          color: colorByX4 ? Scene.x4Color((p1.wx4 + p2.wx4) * 0.5) : polyColor,
        ));
      }
    }

    // 3. Add slice elements if active.
    if (slice != null) {
      for (Intersection item in slice.intersections) {
        if (!item.visible) continue;

        if (item is SingularDot) {
          Point p = item.pt.vertex;
          spheres.add(SphereInstance(
            x: p.wx * worldScale,
            y: p.wy * worldScale,
            z: p.wz * worldScale,
            radius: sliceVertexRadius,
            color: sliceColorByX4 ? Scene.x4Color(p.wx4) : sliceColor,
          ));
        } else if (item is SlideDot) {
          spheres.add(SphereInstance(
            x: item.wx * worldScale,
            y: item.wy * worldScale,
            z: item.wz * worldScale,
            radius: sliceVertexRadius,
            color: sliceColorByX4 ? Scene.x4Color(item.wx4) : sliceColor,
          ));
        } else if (item is SingularEdge) {
          Point p1 = item.a.pt.vertex;
          Point p2 = item.b.pt.vertex;
          cylinders.add(CylinderInstance(
            x1: p1.wx * worldScale,
            y1: p1.wy * worldScale,
            z1: p1.wz * worldScale,
            x2: p2.wx * worldScale,
            y2: p2.wy * worldScale,
            z2: p2.wz * worldScale,
            radius: sliceEdgeRadius,
            color: sliceColorByX4
                ? Scene.x4Color((p1.wx4 + p2.wx4) * 0.5)
                : sliceColor,
          ));
        } else if (item is SlideEdge) {
          cylinders.add(CylinderInstance(
            x1: item.a.wx * worldScale,
            y1: item.a.wy * worldScale,
            z1: item.a.wz * worldScale,
            x2: item.b.wx * worldScale,
            y2: item.b.wy * worldScale,
            z2: item.b.wz * worldScale,
            radius: sliceEdgeRadius,
            color: sliceColorByX4
                ? Scene.x4Color((item.a.wx4 + item.b.wx4) * 0.5)
                : sliceColor,
          ));
        }
      }
    }

    // 4. Pack into contiguous Float32List buffers for GPU upload.
    _packBuffers();
  }

  /// Replaces the scene with custom sphere and cylinder instances (e.g. XR
  /// hand pointers) and packs GPU buffers.
  void setCustomInstances(
    List<SphereInstance> customSpheres,
    List<CylinderInstance> customCylinders,
  ) {
    spheres
      ..clear()
      ..addAll(customSpheres);
    cylinders
      ..clear()
      ..addAll(customCylinders);
    _packBuffers();
  }

  void _packBuffers() {
    int sphereFloats = spheres.length * 8;
    if (_sphereBuffer.length != sphereFloats) {
      _sphereBuffer = Float32List(sphereFloats);
    }
    for (int i = 0; i < spheres.length; i++) {
      spheres[i].writeToBuffer(_sphereBuffer, i * 8);
    }

    int cylinderFloats = cylinders.length * 12;
    if (_cylinderBuffer.length != cylinderFloats) {
      _cylinderBuffer = Float32List(cylinderFloats);
    }
    for (int i = 0; i < cylinders.length; i++) {
      cylinders[i].writeToBuffer(_cylinderBuffer, i * 12);
    }
  }
}
