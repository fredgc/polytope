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

enum _SubMenu { main, mode, dimension, polytope, orient }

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
  final bool isCheckbox;
  final bool isSlider;
  final bool isGrabBar;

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
    this.isCheckbox = false,
    this.isSlider = false,
    this.isGrabBar = false,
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
/// a repositionable tilted quad matching the native Android OpenXR panel:
/// - Top tab: grab bar to move the panel in 3D (dynamically faces the user)
/// - Row 1: Mode ▾ | Dim ▾ | Polytope ▾ | Orient ▾ | Exit XR
/// - Row 2: ☑ Slice | − | Wide Draggable Slice Slider | +
class WebXRMenu {
  static const int canvasWidth = 960;
  static const int canvasHeight = 280;

  static const double _pad = 16.0;
  static const double _gap = 12.0;
  static const double _grabH = 38.0;

  // Row 2 slider geometry.
  static const double _sliceCheckW = 140.0;
  static const double _speedBtnW = 68.0;
  static const double _sliderBoxLeft =
      _pad + _sliceCheckW + _gap + _speedBtnW + _gap;
  static const double _sliderBoxRight = canvasWidth - _pad - _speedBtnW - _gap;
  static const double _sliderTrackLeft = _sliderBoxLeft + 26.0;
  static const double _sliderTrackRight = _sliderBoxRight - 26.0;
  static const double _row2Top = 164.0;
  static const double _row2Bottom = 262.0;

  static const List<CameraMovement> _modes = [
    CameraMovement.rotate3,
    CameraMovement.rotate4,
    CameraMovement.rotate5,
    CameraMovement.zolly,
    CameraMovement.translate,
    CameraMovement.scale,
  ];

  static const List<String> _modeLabels = [
    'R3',
    'R4',
    'R5',
    'Zolly',
    'Move',
    'Scale',
  ];

  // Base slice speed matches Android OpenXR (0.08 / 3 per second at 1x).
  static const double _baseSliceSpeed = 0.08 / 3.0;
  static const int _maxSliceSpeedLevel = 3;

  // Panel pose in world space (meters).
  double centerX;
  double centerY;
  double centerZ;
  final double width;
  final double height;
  final double tiltRadians;
  double yawRadians;

  late final web.HTMLCanvasElement canvas;
  late final web.CanvasRenderingContext2D _ctx;
  final Float32List modelMatrix = Float32List(16);

  // Orthonormal world-space basis vectors of the panel quad:
  // M = T(center) * Ry(yaw) * Rx(-tilt) * S(width, height, 1)
  double _rightX = 1.0;
  double _rightY = 0.0;
  double _rightZ = 0.0;
  double _upX = 0.0;
  double _upY = 1.0;
  double _upZ = 0.0;
  double _normX = 0.0;
  double _normY = 0.0;
  double _normZ = 1.0;

  List<_MenuButton> _buttons = const [];
  String? _hoveredId;
  bool _draggingSlider = false;
  bool _draggingPanel = false;
  _SubMenu _subMenu = _SubMenu.main;

  // Slice animation: 0 = paused, 1 = 1x, 2 = 2x, 3 = 3x.
  int _sliceSpeedLevel = 0;
  double _slicePlayDir = 1.0;
  double _stickyPauseRemaining = 0.0;
  double? _nextStickyVal;
  bool _needsNextSticky = true;

  // Active control mode for single-hand pinch drags.
  CameraMovement _handMode = CameraMovement.rotate3;
  CameraMovement get handMode => _handMode;

  // Retained for renderer API compatibility (always false by default).
  final bool _wireframe = false;
  bool get wireframe => _wireframe;

  bool get slicePlaying => _sliceSpeedLevel > 0;

  String _lastStateKey = '';
  bool needsUpload = true;

  WebXRMenu({
    this.centerX = 0.0,
    this.centerY = -0.34,
    this.centerZ = -0.82,
    this.width = 0.68,
    double? height,
    double tiltDegrees = 22.0,
    this.yawRadians = 0.0,
  })  : height = height ?? (0.68 * canvasHeight / canvasWidth),
        tiltRadians = tiltDegrees * math.pi / 180.0 {
    canvas = web.document.createElement('canvas') as web.HTMLCanvasElement
      ..width = canvasWidth
      ..height = canvasHeight;
    _ctx = canvas.getContext('2d')! as web.CanvasRenderingContext2D;
    _updatePoseMatrix();
  }

  /// Repositions the panel and rotates its yaw so it faces the viewer head.
  void setPositionAndFace(
    double x,
    double y,
    double z,
    double headX,
    double headZ,
  ) {
    centerX = x.clamp(-2.0, 2.0);
    centerY = y.clamp(-1.0, 1.2);
    centerZ = z.clamp(-2.8, -0.3);
    yawRadians = math.atan2(headX - centerX, headZ - centerZ);
    _updatePoseMatrix();
  }

  void _updatePoseMatrix() {
    final cy = math.cos(yawRadians);
    final sy = math.sin(yawRadians);
    final ct = math.cos(tiltRadians);
    final st = math.sin(tiltRadians);

    // Ry(yaw) * Rx(-tilt)
    _rightX = cy;
    _rightY = 0.0;
    _rightZ = -sy;

    _upX = -sy * st;
    _upY = ct;
    _upZ = -cy * st;

    _normX = sy * ct;
    _normY = st;
    _normZ = cy * ct;

    // Column-major 4x4: T(center) * Ry(yaw) * Rx(-tilt) * S(width, height, 1)
    modelMatrix[0] = width * _rightX;
    modelMatrix[1] = width * _rightY;
    modelMatrix[2] = width * _rightZ;
    modelMatrix[3] = 0.0;

    modelMatrix[4] = height * _upX;
    modelMatrix[5] = height * _upY;
    modelMatrix[6] = height * _upZ;
    modelMatrix[7] = 0.0;

    modelMatrix[8] = _normX;
    modelMatrix[9] = _normY;
    modelMatrix[10] = _normZ;
    modelMatrix[11] = 0.0;

    modelMatrix[12] = centerX;
    modelMatrix[13] = centerY;
    modelMatrix[14] = centerZ;
    modelMatrix[15] = 1.0;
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
    final denom = dx * _normX + dy * _normY + dz * _normZ;
    if (denom.abs() < 1e-5) return null;

    final t = ((centerX - ox) * _normX +
            (centerY - oy) * _normY +
            (centerZ - oz) * _normZ) /
        denom;
    if (t < 0.05 || t > 3.5) return null;

    final hx = ox + dx * t;
    final hy = oy + dy * t;
    final hz = oz + dz * t;

    final rx = hx - centerX;
    final ry = hy - centerY;
    final rz = hz - centerZ;

    final localX = rx * _rightX + ry * _rightY + rz * _rightZ;
    final localY = rx * _upX + ry * _upY + rz * _upZ;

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
    final denom = dx * _normX + dy * _normY + dz * _normZ;
    if (denom.abs() < 1e-5) return null;
    final t = ((centerX - ox) * _normX +
            (centerY - oy) * _normY +
            (centerZ - oz) * _normZ) /
        denom;
    if (t < 0.05 || t > 3.5) return null;
    final rx = ox + dx * t - centerX;
    final ry = oy + dy * t - centerY;
    final rz = oz + dz * t - centerZ;
    final localX = rx * _rightX + ry * _rightY + rz * _rightZ;
    final u = (localX / width) + 0.5;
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

    final speedFrac = _baseSliceSpeed * _sliceSpeedLevel;
    double next = slider.value + _slicePlayDir * range * speedFrac * dt;
    final pauseSec = _stickyPauseDuration;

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
    bool draggingPanel = false,
  }) {
    final dim = scene?.polytope.dim ?? 4;
    final polyType = scene?.type ?? Regular.simplex;
    final sliceOn = scene?.slice_active ?? false;
    if (!sliceOn) _stopSlicePlay();
    final slider = scene?.slice?.slider;
    final double sliceFrac =
        (sliceOn && slider != null && slider.max > slider.min)
            ? ((slider.value - slider.min) / (slider.max - slider.min))
                .clamp(0.0, 1.0)
            : 0.0;
    final int slicePct = (sliceFrac * 100.0).toInt();

    final key =
        '$_subMenu|$dim|${polyType.name}|$sliceOn|$_sliceSpeedLevel|$slicePct|'
        '${_handMode.name}|$hoveredButtonId|$draggingSlider|$draggingPanel';
    if (key == _lastStateKey) return;
    _lastStateKey = key;
    _hoveredId = hoveredButtonId;
    _draggingSlider = draggingSlider;
    _draggingPanel = draggingPanel;

    _buttons = _buildButtons(dim, polyType, sliceOn);
    _drawPanel(scene, dim, sliceOn, sliceFrac);
    needsUpload = true;
  }

  /// Executes a button press and returns any side-effect action for XR loop.
  MenuAction trigger(String buttonId, Scene? scene) {
    if (buttonId == 'exit') {
      return MenuAction.exitXR;
    }
    if (buttonId == 'open_mode') {
      _subMenu = _SubMenu.mode;
      return MenuAction.none;
    }
    if (buttonId == 'open_dim') {
      _subMenu = _SubMenu.dimension;
      return MenuAction.none;
    }
    if (buttonId == 'open_poly') {
      _subMenu = _SubMenu.polytope;
      return MenuAction.none;
    }
    if (buttonId == 'open_orient') {
      _subMenu = _SubMenu.orient;
      return MenuAction.none;
    }
    if (buttonId == 'back') {
      _subMenu = _SubMenu.main;
      return MenuAction.none;
    }
    if (buttonId == 'stop_spin') {
      _subMenu = _SubMenu.main;
      return MenuAction.stopSpin;
    }
    if (buttonId == 'reset') {
      if (scene != null) {
        scene.transform.resetRotation();
        scene.updateScene();
      }
      _subMenu = _SubMenu.main;
      return MenuAction.resetView;
    }
    if (scene == null) return MenuAction.none;

    if (buttonId.startsWith('poly_')) {
      final idx = int.tryParse(buttonId.substring(5));
      if (idx != null && idx >= 0 && idx < Regular.values.length) {
        scene.changeSlice(false);
        _stopSlicePlay();
        scene.setPolytope(Regular.values[idx]);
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
    } else if (buttonId.startsWith('mode_')) {
      final idx = int.tryParse(buttonId.substring(5));
      if (idx != null && idx >= 0 && idx < _modes.length) {
        final mode = _modes[idx];
        if (mode.dim < scene.polytope.dim) {
          _handMode = mode;
        }
      }
      _subMenu = _SubMenu.main;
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
    } else if (buttonId == 'toggle_slice') {
      final nextOn = !scene.slice_active;
      scene.changeSlice(nextOn);
      if (!nextOn) _stopSlicePlay();
    } else if (buttonId == 'slice_slower') {
      if (_sliceSpeedLevel > 0) {
        _sliceSpeedLevel--;
        if (_sliceSpeedLevel == 0) {
          _stickyPauseRemaining = 0.0;
          _nextStickyVal = null;
        }
      }
    } else if (buttonId == 'slice_faster') {
      if (!scene.slice_active) {
        scene.changeSlice(true);
      }
      if (_sliceSpeedLevel < _maxSliceSpeedLevel) {
        _sliceSpeedLevel++;
        _needsNextSticky = true;
      } else {
        _sliceSpeedLevel = 0;
        _stickyPauseRemaining = 0.0;
        _nextStickyVal = null;
      }
    }
    return MenuAction.none;
  }

  List<_MenuButton> _buildButtons(int dim, Regular polyType, bool sliceOn) {
    final list = <_MenuButton>[
      // Top grab tab is present on every view so the panel can always be moved.
      const _MenuButton(
        id: 'grab_bar',
        label: '',
        x: canvasWidth * 0.25,
        y: 4.0,
        w: canvasWidth * 0.50,
        h: _grabH - 4.0,
        isGrabBar: true,
      ),
    ];

    final modeIndex = math.max(0, _modes.indexOf(_handMode));
    final modeLabel = _modeLabels[modeIndex];

    switch (_subMenu) {
      case _SubMenu.main:
        const double row1Top = _grabH + 10.0;
        const double row1H = 100.0;
        const double exitW = 140.0;
        const double menusTotalW = canvasWidth - _pad * 2 - exitW - _gap * 4;
        const double modeW = menusTotalW * 0.24;
        const double dimW = menusTotalW * 0.20;
        const double polyW = menusTotalW * 0.34;
        const double orientW = menusTotalW - modeW - dimW - polyW;

        final polyName = polyType.name;
        final shortPoly =
            polyName.length > 13 ? polyName.substring(0, 12) : polyName;

        double x = _pad;
        list.add(_MenuButton(
          id: 'open_mode',
          label: 'Mode: $modeLabel ▾',
          x: x,
          y: row1Top,
          w: modeW,
          h: row1H,
          active: modeIndex > 0,
        ));
        x += modeW + _gap;
        list.add(_MenuButton(
          id: 'open_dim',
          label: 'Dim: ${dim}D ▾',
          x: x,
          y: row1Top,
          w: dimW,
          h: row1H,
        ));
        x += dimW + _gap;
        list.add(_MenuButton(
          id: 'open_poly',
          label: '$shortPoly ▾',
          x: x,
          y: row1Top,
          w: polyW,
          h: row1H,
        ));
        x += polyW + _gap;
        list.add(_MenuButton(
          id: 'open_orient',
          label: 'Orient ▾',
          x: x,
          y: row1Top,
          w: orientW,
          h: row1H,
        ));
        x += orientW + _gap;
        list.add(_MenuButton(
          id: 'exit',
          label: 'Exit XR',
          x: x,
          y: row1Top,
          w: canvasWidth - _pad - x,
          h: row1H,
          danger: true,
        ));

        // Row 2: Slice checkbox | − | Wide Slider | +
        const double row2H = _row2Bottom - _row2Top;
        list.add(_MenuButton(
          id: 'toggle_slice',
          label: 'Slice',
          x: _pad,
          y: _row2Top,
          w: _sliceCheckW,
          h: row2H,
          active: sliceOn,
          isCheckbox: true,
        ));
        const double minusLeft = _pad + _sliceCheckW + _gap;
        list.add(const _MenuButton(
          id: 'slice_slower',
          label: '−',
          x: minusLeft,
          y: _row2Top,
          w: _speedBtnW,
          h: row2H,
        ));
        list.add(_MenuButton(
          id: 'slice_slider',
          label: '',
          x: _sliderBoxLeft,
          y: _row2Top,
          w: _sliderBoxRight - _sliderBoxLeft,
          h: row2H,
          active: sliceOn,
          isSlider: true,
        ));
        const double plusLeft = canvasWidth - _pad - _speedBtnW;
        list.add(const _MenuButton(
          id: 'slice_faster',
          label: '+',
          x: plusLeft,
          y: _row2Top,
          w: _speedBtnW,
          h: row2H,
        ));

      case _SubMenu.mode:
        const double top = 86.0;
        const double h = 104.0;
        final btnW = (canvasWidth - _pad * 2 - _gap * (_modes.length - 1)) /
            _modes.length;
        for (int i = 0; i < _modes.length; i++) {
          final mode = _modes[i];
          list.add(_MenuButton(
            id: 'mode_$i',
            label: _modeLabels[i],
            x: _pad + i * (btnW + _gap),
            y: top,
            w: btnW,
            h: h,
            active: _handMode == mode,
            enabled: mode.dim < dim,
          ));
        }
        list.add(const _MenuButton(
          id: 'back',
          label: '← Back',
          x: _pad,
          y: 206.0,
          w: canvasWidth - _pad * 2,
          h: 58.0,
        ));

      case _SubMenu.dimension:
        final dims = [
          for (int d = Regular.min_dim; d <= Regular.max_dim; d++) d,
        ];
        const double top = 86.0;
        const double h = 104.0;
        final btnW =
            (canvasWidth - _pad * 2 - _gap * (dims.length - 1)) / dims.length;
        for (int i = 0; i < dims.length; i++) {
          final d = dims[i];
          list.add(_MenuButton(
            id: 'dim_$d',
            label: '${d}D',
            x: _pad + i * (btnW + _gap),
            y: top,
            w: btnW,
            h: h,
            active: d == dim,
          ));
        }
        list.add(const _MenuButton(
          id: 'back',
          label: '← Back',
          x: _pad,
          y: 206.0,
          w: canvasWidth - _pad * 2,
          h: 58.0,
        ));

      case _SubMenu.polytope:
        const int cols = 4;
        final btnW = (canvasWidth - _pad * 2 - _gap * (cols - 1)) / cols;
        const double btnH = 54.0;
        const double startY = 82.0;
        for (int i = 0; i < Regular.values.length; i++) {
          final col = i % cols;
          final row = i ~/ cols;
          final poly = Regular.values[i];
          final name = poly.name;
          final short = name.length > 13 ? name.substring(0, 12) : name;
          list.add(_MenuButton(
            id: 'poly_$i',
            label: short,
            x: _pad + col * (btnW + _gap),
            y: startY + row * (btnH + 10.0),
            w: btnW,
            h: btnH,
            active: poly == polyType,
          ));
        }
        list.add(const _MenuButton(
          id: 'back',
          label: '← Back',
          x: _pad,
          y: 210.0,
          w: canvasWidth - _pad * 2,
          h: 54.0,
        ));

      case _SubMenu.orient:
        const double top = 86.0;
        const double h = 104.0;
        final snaps = RotationSnap.values;
        final totalCols = snaps.length + 2;
        final btnW =
            (canvasWidth - _pad * 2 - _gap * (totalCols - 1)) / totalCols;
        for (int i = 0; i < snaps.length; i++) {
          final shortSnap = snaps[i].name.replaceAll(' First', '');
          list.add(_MenuButton(
            id: 'snap_$i',
            label: shortSnap,
            x: _pad + i * (btnW + _gap),
            y: top,
            w: btnW,
            h: h,
            enabled: snaps[i].dim < dim,
          ));
        }
        final stopLeft = _pad + snaps.length * (btnW + _gap);
        list.add(_MenuButton(
          id: 'stop_spin',
          label: 'Stop Spin',
          x: stopLeft,
          y: top,
          w: btnW,
          h: h,
        ));
        final resetLeft = _pad + (snaps.length + 1) * (btnW + _gap);
        list.add(_MenuButton(
          id: 'reset',
          label: 'Reset',
          x: resetLeft,
          y: top,
          w: canvasWidth - _pad - resetLeft,
          h: h,
        ));
        list.add(const _MenuButton(
          id: 'back',
          label: '← Back',
          x: _pad,
          y: 206.0,
          w: canvasWidth - _pad * 2,
          h: 58.0,
        ));
    }
    return list;
  }

  void _drawPanel(
    Scene? scene,
    int dim,
    bool sliceOn,
    double sliceFrac,
  ) {
    final ctx = _ctx;
    ctx.clearRect(0, 0, canvasWidth, canvasHeight);

    // Panel background & border
    _roundRect(ctx, 6, 6, canvasWidth - 12, canvasHeight - 12, 26);
    ctx.fillStyle = 'rgba(16, 22, 34, 0.91)'.toJS;
    ctx.fill();
    ctx.lineWidth = 3;
    ctx.strokeStyle = 'rgba(100, 180, 230, 0.82)'.toJS;
    ctx.stroke();

    // Top grab tab handle
    final grabActive = _hoveredId == 'grab_bar' || _draggingPanel;
    _roundRect(ctx, canvasWidth * 0.36, 14, canvasWidth * 0.28, 14, 7);
    ctx.fillStyle =
        (grabActive ? 'rgba(110, 225, 255, 1.0)' : 'rgba(140, 170, 205, 0.75)')
            .toJS;
    ctx.fill();

    // Sub-menu header
    if (_subMenu != _SubMenu.main) {
      final title = switch (_subMenu) {
        _SubMenu.mode => 'Pointer Control Mode',
        _SubMenu.dimension => 'Select Dimension',
        _SubMenu.polytope => 'Select Polytope (${dim}D)',
        _SubMenu.orient => 'Orient / Align (${dim}D)',
        _SubMenu.main => '',
      };
      ctx.fillStyle = 'rgba(200, 230, 255, 0.92)'.toJS;
      ctx.font = 'bold 27px sans-serif';
      ctx.textAlign = 'center';
      ctx.textBaseline = 'middle';
      ctx.fillText(title, canvasWidth * 0.5, 58.0);
    }

    final baseFontSize = switch (_subMenu) {
      _SubMenu.polytope => 23,
      _SubMenu.mode || _SubMenu.orient => 25,
      _ => 26,
    };

    for (final b in _buttons) {
      if (b.isGrabBar) continue;
      final hovered = b.enabled && b.id == _hoveredId;
      if (b.isSlider) {
        _drawSliceSlider(
          ctx,
          b,
          scene,
          sliceOn,
          sliceFrac,
          hovered || _draggingSlider,
        );
        continue;
      }
      _drawButton(ctx, b, hovered, baseFontSize);
    }
  }

  void _drawButton(
    web.CanvasRenderingContext2D ctx,
    _MenuButton b,
    bool hovered,
    int baseFontSize,
  ) {
    _roundRect(ctx, b.x, b.y, b.w, b.h, 16);

    final String fill;
    final String stroke;
    if (!b.enabled) {
      fill = 'rgba(30, 36, 48, 0.55)';
      stroke = 'rgba(100, 115, 135, 0.35)';
    } else if (b.danger && hovered) {
      fill = 'rgba(225, 65, 65, 1.0)';
      stroke = 'rgba(130, 240, 255, 1.0)';
    } else if (b.danger) {
      fill = 'rgba(165, 42, 42, 0.92)';
      stroke = 'rgba(255, 135, 135, 0.86)';
    } else if (hovered) {
      fill = 'rgba(52, 130, 195, 1.0)';
      stroke = 'rgba(130, 240, 255, 1.0)';
    } else if (b.active) {
      fill = 'rgba(36, 108, 168, 0.96)';
      stroke = 'rgba(110, 215, 255, 0.88)';
    } else {
      fill = 'rgba(38, 48, 66, 0.90)';
      stroke = 'rgba(150, 175, 210, 0.57)';
    }
    ctx.fillStyle = fill.toJS;
    ctx.fill();
    ctx.lineWidth = hovered ? 5.0 : 2.0;
    ctx.strokeStyle = stroke.toJS;
    ctx.stroke();

    final cy = b.y + b.h * 0.5;
    if (b.isCheckbox) {
      const double boxSize = 28.0;
      final boxLeft = b.x + 16.0;
      final boxTop = cy - boxSize * 0.5;
      _roundRect(ctx, boxLeft, boxTop, boxSize, boxSize, 6);
      ctx.fillStyle =
          (b.active ? 'rgba(72, 198, 255, 1.0)' : 'rgba(24, 30, 42, 0.70)')
              .toJS;
      ctx.fill();
      ctx.lineWidth = 3.0;
      ctx.strokeStyle =
          (b.active ? '#FFFFFF' : 'rgba(175, 195, 225, 0.78)').toJS;
      ctx.stroke();

      if (b.active) {
        ctx.beginPath();
        ctx.moveTo(boxLeft + 5.0, boxTop + 15.0);
        ctx.lineTo(boxLeft + 12.0, boxTop + 21.0);
        ctx.lineTo(boxLeft + 23.0, boxTop + 7.0);
        ctx.lineWidth = 4.5;
        ctx.lineCap = 'round';
        ctx.lineJoin = 'round';
        ctx.strokeStyle = 'rgba(12, 24, 38, 1.0)'.toJS;
        ctx.stroke();
      }

      ctx.fillStyle =
          (b.enabled ? '#FFFFFF' : 'rgba(190, 200, 215, 0.47)').toJS;
      ctx.font = 'bold ${baseFontSize}px sans-serif';
      ctx.textAlign = 'center';
      ctx.textBaseline = 'middle';
      ctx.fillText(b.label, b.x + b.w * 0.5 + 18.0, cy);
      return;
    }

    final fontSize =
        (b.id == 'slice_slower' || b.id == 'slice_faster') ? 38 : baseFontSize;
    ctx.fillStyle = (b.enabled ? '#FFFFFF' : 'rgba(190, 200, 215, 0.47)').toJS;
    ctx.font = 'bold ${fontSize}px sans-serif';
    ctx.textAlign = 'center';
    ctx.textBaseline = 'middle';
    ctx.fillText(b.label, b.x + b.w * 0.5, cy);
  }

  void _drawSliceSlider(
    web.CanvasRenderingContext2D ctx,
    _MenuButton b,
    Scene? scene,
    bool sliceOn,
    double sliceFrac,
    bool hovered,
  ) {
    _roundRect(ctx, b.x, b.y, b.w, b.h, 16);
    ctx.fillStyle =
        (hovered ? 'rgba(38, 62, 92, 0.92)' : 'rgba(28, 36, 52, 0.80)').toJS;
    ctx.fill();
    ctx.lineWidth = hovered ? 4.0 : 2.0;
    ctx.strokeStyle =
        (hovered ? 'rgba(130, 240, 255, 1.0)' : 'rgba(140, 170, 200, 0.51)')
            .toJS;
    ctx.stroke();

    final pct = (sliceFrac.clamp(0.0, 1.0) * 100.0).toInt();
    final speedText = _sliceSpeedLevel == 0 ? '' : '  ($_sliceSpeedLevel× ▶)';
    ctx.fillStyle =
        (sliceOn ? 'rgba(190, 230, 255, 0.92)' : 'rgba(180, 195, 215, 0.59)')
            .toJS;
    ctx.font = '20px sans-serif';
    ctx.textAlign = 'left';
    ctx.textBaseline = 'alphabetic';
    ctx.fillText(
      sliceOn ? 'Slice: $pct%$speedText' : 'Drag to Slice',
      _sliderTrackLeft,
      b.y + 30.0,
    );

    final trackY = b.y + b.h * 0.5 + 16.0;
    const double trackW = _sliderTrackRight - _sliderTrackLeft;

    _roundRect(ctx, _sliderTrackLeft, trackY - 7.0, trackW, 14.0, 7.0);
    ctx.fillStyle = 'rgba(62, 74, 96, 0.86)'.toJS;
    ctx.fill();

    final clamped = sliceFrac.clamp(0.0, 1.0);
    final thumbX = _sliderTrackLeft + clamped * trackW;
    if (clamped > 0.0) {
      _roundRect(
        ctx,
        _sliderTrackLeft,
        trackY - 7.0,
        clamped * trackW,
        14.0,
        7.0,
      );
      ctx.fillStyle =
          (sliceOn ? 'rgba(72, 198, 255, 1.0)' : 'rgba(110, 140, 170, 0.59)')
              .toJS;
      ctx.fill();
    }

    // Sticky vertex transition ticks when slicing is active.
    final slider = scene?.slice?.slider;
    if (sliceOn && slider != null && slider.max > slider.min) {
      final range = slider.max - slider.min;
      ctx.fillStyle = 'rgba(255, 235, 130, 0.85)'.toJS;
      for (final stop in slider.sticky) {
        final sf = ((stop - slider.min) / range).clamp(0.0, 1.0);
        final sx = _sliderTrackLeft + sf * trackW;
        ctx.fillRect(sx - 1.5, trackY - 14.0, 3.0, 28.0);
      }
    }

    ctx.beginPath();
    ctx.arc(thumbX, trackY, hovered ? 18.0 : 15.0, 0, math.pi * 2);
    ctx.fillStyle = (hovered ? 'rgba(225, 250, 255, 1.0)' : '#FFFFFF').toJS;
    ctx.fill();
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
