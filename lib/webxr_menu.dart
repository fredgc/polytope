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

import 'dart:js_interop';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:web/web.dart' as web;

import 'regular.dart';
import 'scene.dart';
import 'slider.dart';

enum MenuAction { none, exitXR, stopSpin, resetView }

enum _SubMenu { main, dimension, polytope, orient }

class _MenuButton {
  final String id;
  final String label;
  final double x;
  final double y;
  final double w;
  final double h;
  final bool active;
  final bool danger;
  final bool enabled;
  final bool isSlider;

  const _MenuButton({
    required this.id,
    required this.label,
    required this.x,
    required this.y,
    required this.w,
    required this.h,
    this.active = false,
    this.danger = false,
    this.enabled = true,
    this.isSlider = false,
  });

  bool contains(double px, double py) =>
      px >= x && px <= x + w && py >= y && py <= y + h;
}

class MenuHit {
  final double t;
  final double x;
  final double y;
  final double z;
  final double canvasX;
  final double canvasY;
  final String? buttonId;

  const MenuHit({
    required this.t,
    required this.x,
    required this.y,
    required this.z,
    required this.canvasX,
    required this.canvasY,
    required this.buttonId,
  });
}

/// Floating 3D WebXR menu rendered to an offscreen 2D canvas and mapped onto
/// a tilted quad below the polytope. Supports hand-ray hover, pinch click,
/// dimension/polytope/orientation sub-menus, and animated/draggable slice slider.
class WebXRMenu {
  static const int canvasWidth = 820;
  static const int canvasHeight = 360;

  // Slider geometry in canvas coordinates (set in _rebuildMainButtons).
  double _sliderTrackLeft = 0.0;
  double _sliderTrackRight = 0.0;

  // Panel pose in world space (meters): below the polytope, tilted up 28 deg.
  final double centerX;
  final double centerY;
  final double centerZ;
  final double width;
  final double height;
  final double tiltRadians;

  late final web.HTMLCanvasElement canvas;
  late final web.CanvasRenderingContext2D _ctx;
  late final Float32List modelMatrix;

  // Basis vectors of the tilted quad in world space:
  // right = (1, 0, 0), up = (0, cos(tilt), -sin(tilt)),
  // normal = (0, sin(tilt), cos(tilt)).
  late final double _upY;
  late final double _upZ;
  late final double _normY;
  late final double _normZ;

  List<_MenuButton> _buttons = const [];
  String? _hoveredId;
  bool _draggingSlider = false;
  _SubMenu _subMenu = _SubMenu.main;

  // Slice animation: 0 = paused, 1 = 1x (slow), 2 = 2x, 3 = 3x.
  static const List<double> _sliceSpeeds = [0.0, 0.036, 0.072, 0.144];
  int _sliceSpeedLevel = 0;
  double _slicePlayDir = 1.0;
  double _stickyPauseRemaining = 0.0;
  double? _nextStickyVal;
  bool _needsNextSticky = true;

  // Active control mode for right-hand single-pinch drags.
  CameraMovement _handMode = CameraMovement.rotate3;
  CameraMovement get handMode => _handMode;

  // Classic two-hand mode: left hand rotates R4, right hand rotates R3.
  // When false, single-hand left pinch is ignored to prevent accidental R4 spin.
  bool _twoHandMode = false;
  bool get twoHandMode => _twoHandMode;

  // When true, WebXR draws edges as fast gl.LINES instead of cylinders/spheres.
  bool _wireframe = false;
  bool get wireframe => _wireframe;

  bool get slicePlaying => _sliceSpeedLevel > 0;

  String _lastStateKey = '';
  bool needsUpload = true;

  WebXRMenu({
    this.centerX = 0.0,
    this.centerY = -0.38,
    this.centerZ = -0.82,
    this.width = 0.64,
    this.height = 0.28,
    double tiltDegrees = 28.0,
  }) : tiltRadians = tiltDegrees * math.pi / 180.0 {
    canvas = web.document.createElement('canvas') as web.HTMLCanvasElement
      ..width = canvasWidth
      ..height = canvasHeight;
    _ctx = canvas.getContext('2d')! as web.CanvasRenderingContext2D;

    final c = math.cos(tiltRadians);
    final s = math.sin(tiltRadians);
    _upY = c;
    _upZ = -s;
    _normY = s;
    _normZ = c;

    // Column-major 4x4: T * Rx(-tilt) * S(width, height, 1)
    modelMatrix = Float32List.fromList([
      width,
      0.0,
      0.0,
      0.0,
      0.0,
      height * c,
      -height * s,
      0.0,
      0.0,
      s,
      c,
      0.0,
      centerX,
      centerY,
      centerZ,
      1.0,
    ]);
  }

  /// Intersects a world-space ray with the menu quad.
  MenuHit? hitTest(
    double ox,
    double oy,
    double oz,
    double dx,
    double dy,
    double dz,
  ) {
    final denom = dy * _normY + dz * _normZ;
    if (denom.abs() < 1e-5) return null;

    final t = ((centerY - oy) * _normY + (centerZ - oz) * _normZ) / denom;
    if (t < 0.05 || t > 3.5) return null;

    final hx = ox + dx * t;
    final hy = oy + dy * t;
    final hz = oz + dz * t;

    final rx = hx - centerX;
    final ry = hy - centerY;
    final rz = hz - centerZ;

    final localX = rx;
    final localY = ry * _upY + rz * _upZ;

    final u = (localX / width) + 0.5;
    final v = 0.5 - (localY / height);
    if (u < 0.0 || u > 1.0 || v < 0.0 || v > 1.0) return null;

    final px = u * canvasWidth;
    final py = v * canvasHeight;
    String? hitId;
    for (final b in _buttons) {
      if (b.enabled && b.contains(px, py)) {
        hitId = b.id;
        break;
      }
    }
    return MenuHit(
      t: t,
      x: hx,
      y: hy,
      z: hz,
      canvasX: px,
      canvasY: py,
      buttonId: hitId,
    );
  }

  /// Intersects a ray with the infinite menu plane and returns canvas X.
  double? planeCanvasX(
    double ox,
    double oy,
    double oz,
    double dx,
    double dy,
    double dz,
  ) {
    final denom = dy * _normY + dz * _normZ;
    if (denom.abs() < 1e-5) return null;
    final t = ((centerY - oy) * _normY + (centerZ - oz) * _normZ) / denom;
    if (t < 0.05 || t > 3.5) return null;
    final hx = ox + dx * t;
    final u = ((hx - centerX) / width) + 0.5;
    return u * canvasWidth;
  }

  /// Maps a canvas X coordinate onto the slice slider range and updates scene.
  void setSliderFromCanvasX(double px, Scene? scene) {
    if (scene == null || scene.slice == null) return;
    final span = _sliderTrackRight - _sliderTrackLeft;
    if (span <= 0) return;

    _stopSlicePlay();
    final frac = ((px - _sliderTrackLeft) / span).clamp(0.0, 1.0);
    final slider = scene.slice!.slider;
    double val = slider.min + frac * (slider.max - slider.min);

    // Light snap to sticky vertex transition stops when very close.
    final snapTol = (slider.max - slider.min) * 0.015;
    for (final stop in slider.sticky) {
      if ((val - stop).abs() <= snapTol) {
        val = stop;
        break;
      }
    }

    if ((slider.value - val).abs() > 1e-5) {
      slider.value = val;
      scene.updateScene();
    }
  }

  void _stopSlicePlay() {
    _sliceSpeedLevel = 0;
    _stickyPauseRemaining = 0.0;
    _nextStickyVal = null;
    _needsNextSticky = true;
  }

  double get _stickyPauseDuration {
    final configured = MySlider.sticky_delay.value;
    if (configured <= 0.0) return 0.0;
    return math.max(configured, 0.75);
  }

  /// Finds the next sticky stop strictly ahead of [slider.value] in
  /// [_slicePlayDir], ignoring floating-point duplicates within [eps].
  double? _findNextSticky(MySlider slider) {
    if (_stickyPauseDuration <= 0.0 || slider.sticky.isEmpty) return null;
    final range = slider.max - slider.min;
    final eps = range * 1e-4;
    if (_slicePlayDir > 0) {
      double? best;
      for (final s in slider.sticky) {
        if (s > slider.value + eps && (best == null || s < best)) {
          best = s;
        }
      }
      return best;
    } else {
      double? best;
      for (final s in slider.sticky) {
        if (s < slider.value - eps && (best == null || s > best)) {
          best = s;
        }
      }
      return best;
    }
  }

  /// Advances the slice animation when playing (sweeps back and forth,
  /// pausing briefly at each sticky transition point before continuing).
  bool tickSliceAnimation(Scene? scene, double dt) {
    if (_sliceSpeedLevel == 0 || scene == null || scene.slice == null) {
      if (scene == null || !scene.slice_active) {
        _stopSlicePlay();
      }
      return false;
    }

    final slider = scene.slice!.slider;
    final range = slider.max - slider.min;
    if (range <= 0) return false;

    if (_stickyPauseRemaining > 0.0) {
      _stickyPauseRemaining -= dt;
      if (_stickyPauseRemaining > 0.0) {
        return false;
      }
      dt = -_stickyPauseRemaining;
      _stickyPauseRemaining = 0.0;
      _needsNextSticky = true;
      if (dt <= 0.0) return false;
    }

    if (_needsNextSticky) {
      _nextStickyVal = _findNextSticky(slider);
      _needsNextSticky = false;
    }

    final speedFrac = _sliceSpeeds[_sliceSpeedLevel];
    double next = slider.value + _slicePlayDir * range * speedFrac * dt;
    final pauseSec = _stickyPauseDuration;

    // Check if this step reached the next sticky transition point.
    if (_nextStickyVal != null &&
        (_slicePlayDir > 0
            ? next >= _nextStickyVal!
            : next <= _nextStickyVal!)) {
      slider.setRawValue(_nextStickyVal!.clamp(slider.min, slider.max));
      _nextStickyVal = null;
      _needsNextSticky = true;
      _stickyPauseRemaining = pauseSec;
      if (slider.value >= slider.max - range * 1e-4) {
        slider.setRawValue(slider.max);
        _slicePlayDir = -1.0;
      } else if (slider.value <= slider.min + range * 1e-4) {
        slider.setRawValue(slider.min);
        _slicePlayDir = 1.0;
      }
      scene.updateScene();
      return true;
    }

    if (next >= slider.max) {
      next = slider.max;
      _slicePlayDir = -1.0;
      _nextStickyVal = null;
      _needsNextSticky = true;
      _stickyPauseRemaining = pauseSec;
    } else if (next <= slider.min) {
      next = slider.min;
      _slicePlayDir = 1.0;
      _nextStickyVal = null;
      _needsNextSticky = true;
      _stickyPauseRemaining = pauseSec;
    }

    slider.setRawValue(next);
    scene.updateScene();
    return true;
  }

  /// Updates hover state and redraws the canvas if anything changed.
  void update(
    Scene? scene,
    String? hoveredButtonId, {
    bool draggingSlider = false,
  }) {
    final dim = scene?.polytope.dim ?? 4;
    final polyType = scene?.type ?? Regular.simplex;
    final sliceOn = scene?.slice_active ?? false;
    if (!sliceOn) _stopSlicePlay();
    final slider = scene?.slice?.slider;
    final sliceVal =
        sliceOn && slider != null ? slider.value.toStringAsFixed(2) : '';

    final key =
        '$_subMenu|$dim|${polyType.name}|$sliceOn|$_sliceSpeedLevel|$sliceVal|${_handMode.name}|$_twoHandMode|$_wireframe|$hoveredButtonId|$draggingSlider';
    if (key == _lastStateKey) return;
    _lastStateKey = key;
    _hoveredId = hoveredButtonId;
    _draggingSlider = draggingSlider;

    switch (_subMenu) {
      case _SubMenu.main:
        _rebuildMainButtons(dim, polyType.name, sliceOn);
        _drawMainMenu(scene, sliceOn, sliceVal);
      case _SubMenu.dimension:
        _rebuildDimMenuButtons(dim);
        _drawSubMenu('Select Dimension');
      case _SubMenu.polytope:
        _rebuildPolyMenuButtons(polyType);
        _drawSubMenu('Select Polytope ($dim-D)');
      case _SubMenu.orient:
        _rebuildOrientMenuButtons(dim);
        _drawSubMenu('Rotate / Align ($dim-D)');
    }
    needsUpload = true;
  }

  /// Executes a button press and returns any side-effect action for XR loop.
  MenuAction trigger(String buttonId, Scene? scene) {
    if (buttonId == 'exit') {
      return MenuAction.exitXR;
    }
    if (buttonId == 'menu_dim') {
      _subMenu = _SubMenu.dimension;
      return MenuAction.none;
    }
    if (buttonId == 'menu_poly') {
      _subMenu = _SubMenu.polytope;
      return MenuAction.none;
    }
    if (buttonId == 'menu_orient') {
      _subMenu = _SubMenu.orient;
      return MenuAction.none;
    }
    if (buttonId == 'toggle_wireframe') {
      _wireframe = !_wireframe;
      return MenuAction.none;
    }
    if (buttonId == 'menu_back') {
      _subMenu = _SubMenu.main;
      return MenuAction.none;
    }
    if (buttonId == 'stop_spin') {
      _subMenu = _SubMenu.main;
      return MenuAction.stopSpin;
    }
    if (buttonId == 'reset_view') {
      if (scene != null) {
        scene.transform.resetRotation();
        scene.updateScene();
      }
      _subMenu = _SubMenu.main;
      return MenuAction.resetView;
    }
    if (scene == null) return MenuAction.none;

    if (buttonId.startsWith('poly_set_')) {
      final idx = int.tryParse(buttonId.substring(9));
      if (idx != null && idx >= 0 && idx < Regular.values.length) {
        scene.setPolytope(Regular.values[idx]);
        _stopSlicePlay();
      }
      _subMenu = _SubMenu.main;
    } else if (buttonId.startsWith('dim_')) {
      final d = int.tryParse(buttonId.substring(4));
      if (d != null && d != scene.polytope.dim) {
        scene.setDim(d);
        if (_handMode.dim >= d) {
          _handMode = CameraMovement.rotate3;
        }
        _stopSlicePlay();
      }
      _subMenu = _SubMenu.main;
    } else if (buttonId == 'mode_two_hand') {
      _twoHandMode = true;
      return MenuAction.stopSpin;
    } else if (buttonId.startsWith('mode_')) {
      final idx = int.tryParse(buttonId.substring(5));
      if (idx != null && idx >= 0 && idx < CameraMovement.values.length) {
        final mode = CameraMovement.values[idx];
        if (mode.dim < scene.polytope.dim) {
          _twoHandMode = false;
          _handMode = mode;
        }
      }
      return MenuAction.stopSpin;
    } else if (buttonId.startsWith('snap_')) {
      final idx = int.tryParse(buttonId.substring(5));
      if (idx != null && idx >= 0 && idx < RotationSnap.values.length) {
        final snap = RotationSnap.values[idx];
        if (snap.dim < scene.polytope.dim) {
          snap.snap(scene);
        }
      }
      _subMenu = _SubMenu.main;
      return MenuAction.stopSpin;
    } else if (buttonId == 'slice_toggle') {
      final nextOn = !scene.slice_active;
      scene.changeSlice(nextOn);
      if (!nextOn) _stopSlicePlay();
    } else if (buttonId == 'slice_play') {
      if (!scene.slice_active) {
        scene.changeSlice(true);
      }
      _sliceSpeedLevel = (_sliceSpeedLevel + 1) % _sliceSpeeds.length;
      if (_sliceSpeedLevel == 0) {
        _stickyPauseRemaining = 0.0;
        _nextStickyVal = null;
      } else {
        _needsNextSticky = true;
      }
    }
    return MenuAction.none;
  }

  void _rebuildMainButtons(int dim, String polyName, bool sliceOn) {
    const double pad = 18.0;
    const double gap = 14.0;
    const double stripGap = 8.0;

    // Row 0 (modifier strip): R3 | R4 | R5 | Zolly | Move | Scale | 2H
    const double row0Y = 18.0;
    const double row0H = 66.0;
    final stripSpecs = <(String id, String label, bool active, bool enabled)>[
      (
        'mode_${CameraMovement.rotate3.index}',
        'R3',
        !_twoHandMode && _handMode == CameraMovement.rotate3,
        true,
      ),
      (
        'mode_${CameraMovement.rotate4.index}',
        'R4',
        !_twoHandMode && _handMode == CameraMovement.rotate4,
        dim >= 4,
      ),
      (
        'mode_${CameraMovement.rotate5.index}',
        'R5',
        !_twoHandMode && _handMode == CameraMovement.rotate5,
        dim >= 5,
      ),
      (
        'mode_${CameraMovement.zolly.index}',
        'Zolly',
        !_twoHandMode && _handMode == CameraMovement.zolly,
        true,
      ),
      (
        'mode_${CameraMovement.translate.index}',
        'Move',
        !_twoHandMode && _handMode == CameraMovement.translate,
        true,
      ),
      (
        'mode_${CameraMovement.scale.index}',
        'Scale',
        !_twoHandMode && _handMode == CameraMovement.scale,
        true,
      ),
      ('mode_two_hand', '2H', _twoHandMode, true),
    ];
    final stripW =
        (canvasWidth - pad * 2 - stripGap * (stripSpecs.length - 1)) /
            stripSpecs.length;

    // Row 1: Dim Menu | Polytope Menu | Rotate/Align Menu
    const double row1Y = row0Y + row0H + 18.0;
    const double row1H = 104.0;
    const double dimMenuW = 175.0;
    const double orientMenuW = 215.0;
    final polyMenuW = canvasWidth - pad * 2 - dimMenuW - orientMenuW - gap * 2;

    // Row 2: Slice Toggle | Play/Pause | [Slice Slider] | Exit XR
    const double row2Y = row1Y + row1H + 20.0;
    const double row2H = 104.0;
    const double sliceToggleW = 165.0;
    const double playW = 78.0;
    const double exitW = 148.0;
    final sliderX = pad + sliceToggleW + gap + playW + gap;
    final sliderW =
        canvasWidth - pad * 2 - sliceToggleW - playW - exitW - gap * 3;
    _sliderTrackLeft = sliderX + 22.0;
    _sliderTrackRight = sliderX + sliderW - 22.0;

    _buttons = [
      for (int i = 0; i < stripSpecs.length; i++)
        _MenuButton(
          id: stripSpecs[i].$1,
          label: stripSpecs[i].$2,
          x: pad + i * (stripW + stripGap),
          y: row0Y,
          w: stripW,
          h: row0H,
          active: stripSpecs[i].$3,
          enabled: stripSpecs[i].$4,
        ),
      _MenuButton(
        id: 'menu_dim',
        label: 'Dim: ${dim}D ▾',
        x: pad,
        y: row1Y,
        w: dimMenuW,
        h: row1H,
      ),
      _MenuButton(
        id: 'menu_poly',
        label: '$polyName ▾',
        x: pad + dimMenuW + gap,
        y: row1Y,
        w: polyMenuW,
        h: row1H,
      ),
      _MenuButton(
        id: 'menu_orient',
        label: 'Rotate ▾',
        x: canvasWidth - pad - orientMenuW,
        y: row1Y,
        w: orientMenuW,
        h: row1H,
      ),
      _MenuButton(
        id: 'slice_toggle',
        label: sliceOn ? 'Slice: ON' : 'Slice: OFF',
        x: pad,
        y: row2Y,
        w: sliceToggleW,
        h: row2H,
        active: sliceOn,
      ),
      _MenuButton(
        id: 'slice_play',
        label: _sliceSpeedLevel == 0 ? '▶' : '$_sliceSpeedLevel×',
        x: pad + sliceToggleW + gap,
        y: row2Y,
        w: playW,
        h: row2H,
        active: slicePlaying,
        enabled: sliceOn,
      ),
      _MenuButton(
        id: 'slice_slider',
        label: '',
        x: sliderX,
        y: row2Y,
        w: sliderW,
        h: row2H,
        enabled: sliceOn,
        isSlider: true,
      ),
      _MenuButton(
        id: 'exit',
        label: 'Exit XR',
        x: canvasWidth - pad - exitW,
        y: row2Y,
        w: exitW,
        h: row2H,
        danger: true,
      ),
    ];
  }

  void _rebuildDimMenuButtons(int currentDim) {
    const double pad = 18.0;
    const double gap = 14.0;
    const double topY = 74.0;
    const double rowH = 120.0;
    final dims = [
      for (int d = Regular.min_dim; d <= Regular.max_dim; d++) d,
    ];
    final dimW =
        (canvasWidth - pad * 2 - gap * (dims.length - 1)) / dims.length;

    final list = <_MenuButton>[
      for (int i = 0; i < dims.length; i++)
        _MenuButton(
          id: 'dim_${dims[i]}',
          label: '${dims[i]}D',
          x: pad + i * (dimW + gap),
          y: topY,
          w: dimW,
          h: rowH,
          active: dims[i] == currentDim,
        ),
    ];
    _addSubMenuFooter(list);
    _buttons = list;
  }

  void _rebuildPolyMenuButtons(Regular current) {
    const double pad = 18.0;
    const double gap = 12.0;
    const double topY = 58.0;
    const double rowH = 78.0;
    const int cols = 4;
    final cellW = (canvasWidth - pad * 2 - gap * (cols - 1)) / cols;

    final list = <_MenuButton>[];
    for (int i = 0; i < Regular.values.length; i++) {
      final row = i ~/ cols;
      final col = i % cols;
      final poly = Regular.values[i];
      list.add(_MenuButton(
        id: 'poly_set_$i',
        label: poly.name,
        x: pad + col * (cellW + gap),
        y: topY + row * (rowH + gap),
        w: cellW,
        h: rowH,
        active: poly == current,
      ));
    }
    _addSubMenuFooter(list);
    _buttons = list;
  }

  void _rebuildOrientMenuButtons(int currentDim) {
    const double pad = 18.0;
    const double gap = 12.0;
    const double topY = 58.0;
    const double rowH = 78.0;

    // Row 1: RotationSnap.values (Vertex first, Edge first, Face first, 3-Cell first)
    final snaps = RotationSnap.values;
    final snapW =
        (canvasWidth - pad * 2 - gap * (snaps.length - 1)) / snaps.length;
    final list = <_MenuButton>[
      for (int i = 0; i < snaps.length; i++)
        _MenuButton(
          id: 'snap_$i',
          label: snaps[i].name,
          x: pad + i * (snapW + gap),
          y: topY,
          w: snapW,
          h: rowH,
          enabled: snaps[i].dim < currentDim,
        ),
    ];

    // Row 2: Stop Spin | Reset View | Lines: ON/OFF
    const double row2Y = topY + rowH + gap;
    final thirdW = (canvasWidth - pad * 2 - gap * 2) / 3;
    list.add(_MenuButton(
      id: 'stop_spin',
      label: 'Stop Spin',
      x: pad,
      y: row2Y,
      w: thirdW,
      h: rowH,
    ));
    list.add(_MenuButton(
      id: 'reset_view',
      label: 'Reset View',
      x: pad + thirdW + gap,
      y: row2Y,
      w: thirdW,
      h: rowH,
    ));
    list.add(_MenuButton(
      id: 'toggle_wireframe',
      label: _wireframe ? 'Lines: ON' : 'Lines: OFF',
      x: pad + (thirdW + gap) * 2,
      y: row2Y,
      w: thirdW,
      h: rowH,
      active: _wireframe,
    ));

    _addSubMenuFooter(list);
    _buttons = list;
  }

  void _addSubMenuFooter(List<_MenuButton> list) {
    const double pad = 18.0;
    const double gap = 12.0;
    const double bottomH = 58.0;
    const double bottomY = canvasHeight - pad - bottomH;
    const double exitW = 160.0;

    list.add(_MenuButton(
      id: 'menu_back',
      label: '◀ Back',
      x: pad,
      y: bottomY,
      w: canvasWidth - pad * 2 - exitW - gap,
      h: bottomH,
    ));
    list.add(_MenuButton(
      id: 'exit',
      label: 'Exit XR',
      x: canvasWidth - pad - exitW,
      y: bottomY,
      w: exitW,
      h: bottomH,
      danger: true,
    ));
  }

  void _drawBackground(web.CanvasRenderingContext2D ctx) {
    ctx.clearRect(0, 0, canvasWidth, canvasHeight);
    _roundRect(ctx, 4, 4, canvasWidth - 8, canvasHeight - 8, 22);
    ctx.fillStyle = 'rgba(14, 18, 28, 0.90)'.toJS;
    ctx.fill();
    ctx.lineWidth = 3;
    ctx.strokeStyle = 'rgba(120, 170, 255, 0.65)'.toJS;
    ctx.stroke();
  }

  void _drawButton(web.CanvasRenderingContext2D ctx, _MenuButton b,
      {double fontSize = 27.0}) {
    final isHovered = b.id == _hoveredId;
    _roundRect(ctx, b.x, b.y, b.w, b.h, 14);

    String fill;
    if (!b.enabled) {
      fill = 'rgba(40, 46, 60, 0.45)';
    } else if (b.danger) {
      fill = isHovered ? 'rgba(235, 65, 65, 0.98)' : 'rgba(185, 42, 42, 0.9)';
    } else if (b.active) {
      fill =
          isHovered ? 'rgba(70, 165, 255, 0.98)' : 'rgba(45, 130, 230, 0.92)';
    } else {
      fill = isHovered ? 'rgba(90, 115, 160, 0.95)' : 'rgba(50, 62, 86, 0.85)';
    }
    ctx.fillStyle = fill.toJS;
    ctx.fill();

    ctx.lineWidth = isHovered ? 3.5 : 1.5;
    ctx.strokeStyle =
        (isHovered ? 'rgba(255, 255, 255, 0.95)' : 'rgba(180, 200, 235, 0.4)')
            .toJS;
    ctx.stroke();

    ctx.fillStyle = (b.enabled ? '#FFFFFF' : 'rgba(180, 190, 210, 0.45)').toJS;
    ctx.font = 'bold ${fontSize.toInt()}px sans-serif';
    ctx.textAlign = 'center';
    ctx.textBaseline = 'middle';
    ctx.fillText(b.label, b.x + b.w * 0.5, b.y + b.h * 0.5);
  }

  void _drawSubMenu(String title) {
    final ctx = _ctx;
    _drawBackground(ctx);

    ctx.fillStyle = '#EAF2FF'.toJS;
    ctx.font = 'bold 26px sans-serif';
    ctx.textAlign = 'center';
    ctx.textBaseline = 'middle';
    ctx.fillText(title, canvasWidth * 0.5, 32.0);

    for (final b in _buttons) {
      _drawButton(ctx, b,
          fontSize: _subMenu == _SubMenu.dimension ? 34.0 : 23.0);
    }
  }

  void _drawMainMenu(
    Scene? scene,
    bool sliceOn,
    String sliceVal,
  ) {
    final ctx = _ctx;
    _drawBackground(ctx);

    for (final b in _buttons) {
      if (b.isSlider) {
        _drawSlider(ctx, b, scene, sliceOn, sliceVal);
      } else {
        _drawButton(
          ctx,
          b,
          fontSize: b.id == 'menu_poly' ? 30.0 : 26.0,
        );
      }
    }

    // Subtle footer hint
    ctx.fillStyle = 'rgba(190, 210, 240, 0.78)'.toJS;
    ctx.font = '19px sans-serif';
    ctx.textAlign = 'center';
    ctx.textBaseline = 'middle';
    ctx.fillText(
      'Right pinch: 3D spin  •  Left pinch: 4D spin  •  Both: scale & move',
      canvasWidth * 0.5,
      canvasHeight - 24.0,
    );
  }

  void _drawSlider(
    web.CanvasRenderingContext2D ctx,
    _MenuButton b,
    Scene? scene,
    bool sliceOn,
    String sliceVal,
  ) {
    final isHovered = b.id == _hoveredId || _draggingSlider;
    _roundRect(ctx, b.x, b.y, b.w, b.h, 14);
    ctx.fillStyle = (sliceOn
            ? (isHovered ? 'rgba(55, 72, 102, 0.92)' : 'rgba(35, 45, 65, 0.85)')
            : 'rgba(30, 35, 48, 0.45)')
        .toJS;
    ctx.fill();
    ctx.lineWidth = isHovered && sliceOn ? 3.0 : 1.5;
    ctx.strokeStyle = (isHovered && sliceOn
            ? 'rgba(255, 255, 255, 0.9)'
            : 'rgba(160, 185, 225, 0.35)')
        .toJS;
    ctx.stroke();

    final cy = b.y + b.h * 0.58;
    final trackW = _sliderTrackRight - _sliderTrackLeft;

    // Track background
    _roundRect(ctx, _sliderTrackLeft, cy - 6, trackW, 12, 6);
    ctx.fillStyle =
        (sliceOn ? 'rgba(130, 150, 190, 0.45)' : 'rgba(100, 110, 130, 0.25)')
            .toJS;
    ctx.fill();

    final slider = scene?.slice?.slider;
    if (!sliceOn || slider == null || slider.max <= slider.min) {
      ctx.fillStyle = 'rgba(180, 190, 210, 0.45)'.toJS;
      ctx.font = '22px sans-serif';
      ctx.textAlign = 'center';
      ctx.textBaseline = 'middle';
      ctx.fillText('Slice Slider', b.x + b.w * 0.5, b.y + b.h * 0.5);
      return;
    }

    // Numeric value at top of slider box
    ctx.fillStyle = 'rgba(215, 232, 255, 0.9)'.toJS;
    ctx.font = 'bold 20px sans-serif';
    ctx.textAlign = 'center';
    ctx.textBaseline = 'middle';
    ctx.fillText(sliceVal, b.x + b.w * 0.5, b.y + 22.0);

    final range = slider.max - slider.min;
    final frac = ((slider.value - slider.min) / range).clamp(0.0, 1.0);
    final thumbX = _sliderTrackLeft + frac * trackW;

    // Filled track
    _roundRect(ctx, _sliderTrackLeft, cy - 6, frac * trackW, 12, 6);
    ctx.fillStyle = (_draggingSlider ? '#64FFDA' : '#40C4FF').toJS;
    ctx.fill();

    // Sticky vertex transition ticks
    ctx.fillStyle = 'rgba(255, 235, 130, 0.85)'.toJS;
    for (final stop in slider.sticky) {
      final sf = ((stop - slider.min) / range).clamp(0.0, 1.0);
      final sx = _sliderTrackLeft + sf * trackW;
      ctx.fillRect(sx - 1.5, cy - 16, 3, 32);
    }

    // Thumb circle
    ctx.beginPath();
    ctx.arc(thumbX, cy, _draggingSlider ? 20 : 17, 0, math.pi * 2);
    ctx.fillStyle = (_draggingSlider ? '#FFFFFF' : '#E1F5FE').toJS;
    ctx.fill();
    ctx.lineWidth = 3.5;
    ctx.strokeStyle = (_draggingSlider ? '#00BFA5' : '#0288D1').toJS;
    ctx.stroke();
  }

  void _roundRect(
    web.CanvasRenderingContext2D ctx,
    double x,
    double y,
    double w,
    double h,
    double r,
  ) {
    ctx.beginPath();
    ctx.moveTo(x + r, y);
    ctx.lineTo(x + w - r, y);
    ctx.quadraticCurveTo(x + w, y, x + w, y + r);
    ctx.lineTo(x + w, y + h - r);
    ctx.quadraticCurveTo(x + w, y + h, x + w - r, y + h);
    ctx.lineTo(x + r, y + h);
    ctx.quadraticCurveTo(x, y + h, x, y + h - r);
    ctx.lineTo(x, y + r);
    ctx.quadraticCurveTo(x, y, x + r, y);
    ctx.closePath();
  }
}
