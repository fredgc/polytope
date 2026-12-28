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

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import 'l10n/l10n_extension.dart';
import 'regular.dart';
import 'scene.dart';
import 'spatial_scene.dart';
import 'transform.dart';
import 'xr_support.dart';

XRSupport getXRSupport() {
  return AndroidXRSupport();
}

class AndroidXRSupport extends XRSupport {
  static const MethodChannel channel = MethodChannel('org.gchouse.polytope/xr');

  bool hasArCore = false;
  bool hasOpenXr = false;
  bool hasAndroidXr = false;

  @override
  bool get isXrHeadset => hasOpenXr;

  @override
  Future<void> checkSupport() async {
    channel.setMethodCallHandler(_handleNativeCall);
    try {
      final result =
          await channel.invokeMapMethod<String, dynamic>('checkXrSupport');
      hasArCore = result?['arCore'] == true;
      hasOpenXr = result?['openXr'] == true;
      hasAndroidXr = result?['androidXr'] == true;
    } on MissingPluginException {
      hasArCore = false;
      hasOpenXr = false;
      hasAndroidXr = false;
    } on PlatformException {
      hasArCore = false;
      hasOpenXr = false;
      hasAndroidXr = false;
    }
    supported = hasOpenXr || hasAndroidXr || hasArCore;
  }

  double _sliceFrac(Scene? currentScene) {
    final slider = currentScene?.slice?.slider;
    if (slider == null) return 0.5;
    final span = slider.max - slider.min;
    if (span <= 0) return 0.5;
    return ((slider.value - slider.min) / span).clamp(0.0, 1.0);
  }

  bool _nativeActionRunning = false;
  String? _queuedNativeAction;

  Future<dynamic> _handleNativeCall(MethodCall call) async {
    if (call.method != 'onXrAction') return null;
    final action = call.arguments as String?;
    if (action == null) return null;

    // Coalesce high-frequency continuous actions so heavy polytopes (120-cell)
    // never build up a backlog on the main thread. Discrete actions (setPoly,
    // setDim, toggleSlice, snap) always preempt queued slice updates.
    final isContinuous = action.startsWith('setSlice:') ||
        action.startsWith('dragR4:') ||
        action.startsWith('dragR5:') ||
        action.startsWith('dragZolly:');
    if (_nativeActionRunning) {
      if (isContinuous) {
        if (_queuedNativeAction == null ||
            _queuedNativeAction!.startsWith('setSlice:') ||
            _queuedNativeAction!.startsWith('drag')) {
          _queuedNativeAction = action;
        }
      } else {
        _queuedNativeAction = action;
      }
      return null;
    }

    _nativeActionRunning = true;
    String? current = action;
    try {
      while (current != null) {
        _queuedNativeAction = null;
        await _executeNativeAction(current);
        current = _queuedNativeAction;
      }
    } finally {
      _nativeActionRunning = false;
    }
    return null;
  }

  Future<void> _executeNativeAction(String action) async {
    final currentScene = scene;
    if (currentScene == null) return;

    if (action.startsWith('setDim:')) {
      final d = int.tryParse(action.substring(7));
      if (d != null && d >= Regular.min_dim && d <= Regular.max_dim) {
        currentScene.setDim(d);
      }
    } else if (action.startsWith('setPoly:')) {
      final idx = int.tryParse(action.substring(8));
      if (idx != null && idx >= 0 && idx < Regular.values.length) {
        currentScene.setPolytope(Regular.values[idx]);
        if (currentScene.slice_active) {
          currentScene.changeSlice(false);
        }
      }
    } else if (action == 'toggleSlice') {
      currentScene.changeSlice(!currentScene.slice_active);
    } else if (action.startsWith('setSlice:')) {
      final frac = double.tryParse(action.substring(9));
      if (frac != null) {
        if (!currentScene.slice_active) {
          currentScene.changeSlice(true);
        }
        final s = currentScene.slice?.slider;
        if (s != null) {
          final span = s.max - s.min;
          s.value = s.min + frac.clamp(0.0, 1.0) * span;
          currentScene.updateScene();
        }
      }
    } else if (action.startsWith('dragR4:')) {
      final parts = action.split(':');
      if (parts.length == 3 && currentScene.polytope.dim >= 4) {
        final dx = double.tryParse(parts[1]) ?? 0.0;
        final dy = double.tryParse(parts[2]) ?? 0.0;
        currentScene.transform.rotatePair(3, dx, dy);
      }
    } else if (action.startsWith('dragR5:')) {
      final parts = action.split(':');
      if (parts.length == 3 && currentScene.polytope.dim >= 5) {
        final dx = double.tryParse(parts[1]) ?? 0.0;
        final dy = double.tryParse(parts[2]) ?? 0.0;
        currentScene.transform.rotatePair(4, dx, dy);
      }
    } else if (action.startsWith('dragZolly:')) {
      final dy = double.tryParse(action.substring(10)) ?? 0.0;
      if (currentScene.polytope.dim >= 4) {
        currentScene.transform.zollyBy(3, dy * 120.0);
      }
    } else if (action.startsWith('snap:')) {
      final idx = int.tryParse(action.substring(5));
      if (idx != null && idx >= 0 && idx < RotationSnap.values.length) {
        final snap = RotationSnap.values[idx];
        if (snap.dim < currentScene.polytope.dim) {
          snap.snap(currentScene);
        }
      }
    } else {
      return;
    }

    final stopwatch =
        action.startsWith('setSlice:') ? (Stopwatch()..start()) : null;
    currentScene.transform.apply(currentScene.points);
    final spatial = SpatialScene();
    spatial.updateFromScene(currentScene);
    await channel.invokeMethod('updateGeometry', {
      'spheres': spatial.sphereBuffer,
      'cylinders': spatial.cylinderBuffer,
    });
    if (stopwatch != null) {
      stopwatch.stop();
      channel.invokeMethod('updateSliceComputeMs', {
        'computeMs': stopwatch.elapsedMilliseconds.toDouble(),
      }).ignore();
    } else if (!action.startsWith('drag')) {
      await channel.invokeMethod('updateXrState', {
        'dim': currentScene.polytope.dim,
        'polyIndex': Regular.values.indexOf(currentScene.type),
        'sliceActive': currentScene.slice_active,
        'sliceFrac': _sliceFrac(currentScene),
      });
    }
  }

  @override
  Future<bool> switchToXR({bool opaque = false}) async {
    if (!supported) {
      isActive = false;
      return false;
    }
    if (hasOpenXr) {
      final currentScene = scene;
      final spatial = SpatialScene();
      if (currentScene != null) {
        currentScene.transform.apply(currentScene.points);
        spatial.updateFromScene(currentScene);
      }
      try {
        await channel.invokeMethod('launchOpenXr', {
          'spheres': spatial.sphereBuffer,
          'cylinders': spatial.cylinderBuffer,
          'sliceActive': currentScene?.slice_active ?? false,
          'dim': currentScene?.polytope.dim ?? 4,
          'polyIndex': currentScene != null
              ? Regular.values.indexOf(currentScene.type)
              : 0,
          'sliceFrac': _sliceFrac(currentScene),
          'opaque': opaque,
        });
        // Full Space OpenXR runs in its own Activity; keep 2D Flutter UI ready
        // when the user exits Full Space.
        isActive = false;
        return true;
      } catch (_) {
        // Fall back to the embedded GLES3 panel view if launch fails.
      }
    }
    isActive = true;
    return true;
  }

  @override
  Widget buildScene(BuildContext context) {
    return AndroidXRWidget(this);
  }
}

class AndroidXRWidget extends StatefulWidget {
  final AndroidXRSupport support;

  const AndroidXRWidget(this.support, {super.key});

  @override
  State<AndroidXRWidget> createState() => _AndroidXRWidgetState();
}

class _AndroidXRWidgetState extends State<AndroidXRWidget> {
  final SpatialScene _spatialScene = SpatialScene();
  int? _textureId;
  String? _error;
  bool _starting = false;
  bool _syncInFlight = false;
  bool _syncQueued = false;

  // Orbit camera state (used when dragging in Rotate R3 mode or pinch zooming).
  double _yaw = 0.0;
  double _pitch = 0.25;
  double _distance = 1.15;
  double _scaleStartDistance = 1.15;
  Offset? _lastFocalPoint;

  Size _lastPixelSize = Size.zero;

  Scene? get _scene => widget.support.scene;

  @override
  void initState() {
    super.initState();
    _scene?.repaint_counter.addListener(_onSceneRepaint);
    _startSession(1280, 720);
  }

  @override
  void dispose() {
    _scene?.repaint_counter.removeListener(_onSceneRepaint);
    AndroidXRSupport.channel.invokeMethod('stopSession').ignore();
    super.dispose();
  }

  Future<void> _startSession(int width, int height) async {
    if (_starting) return;
    _starting = true;
    try {
      final id = await AndroidXRSupport.channel.invokeMethod<int>(
        'startSession',
        {'width': width, 'height': height},
      );
      if (!mounted) return;
      setState(() {
        _textureId = id;
        _error = null;
      });
      await _pushCamera();
      _scheduleSync();
    } on PlatformException catch (e) {
      if (!mounted) return;
      setState(() {
        _error = e.message ?? 'Failed to start XR renderer.';
      });
    } on MissingPluginException {
      if (!mounted) return;
      setState(() {
        _error = 'XR renderer channel not available.';
      });
    } finally {
      _starting = false;
    }
  }

  void _onSceneRepaint() {
    _scheduleSync();
  }

  void _scheduleSync() {
    if (_textureId == null) return;
    if (_syncInFlight) {
      _syncQueued = true;
      return;
    }
    _syncInFlight = true;
    unawaited(_pushGeometry());
  }

  Future<void> _pushGeometry() async {
    final scene = _scene;
    if (scene == null || _textureId == null) {
      _syncInFlight = false;
      return;
    }
    try {
      // Ensure world coordinates (wx, wy, wz, wx4) are current.
      scene.transform.apply(scene.points);
      _spatialScene.updateFromScene(scene);
      await AndroidXRSupport.channel.invokeMethod('updateGeometry', {
        'spheres': _spatialScene.sphereBuffer,
        'cylinders': _spatialScene.cylinderBuffer,
      });
    } catch (_) {
      // Ignore transient errors during teardown.
    } finally {
      _syncInFlight = false;
      if (_syncQueued && mounted) {
        _syncQueued = false;
        _scheduleSync();
      }
    }
  }

  Future<void> _pushCamera() async {
    if (_textureId == null) return;
    try {
      await AndroidXRSupport.channel.invokeMethod('updateCamera', {
        'yaw': _yaw,
        'pitch': _pitch,
        'distance': _distance,
      });
    } catch (_) {}
  }

  void _resetView() {
    _yaw = 0.0;
    _pitch = 0.25;
    _distance = 1.15;
    _pushCamera();
  }

  void _onScaleStart(ScaleStartDetails details) {
    _scaleStartDistance = _distance;
    _lastFocalPoint = details.localFocalPoint;
  }

  void _onScaleUpdate(ScaleUpdateDetails details) {
    final scene = _scene;
    if (scene == null) return;

    if (details.pointerCount >= 2) {
      _distance = (_scaleStartDistance / details.scale).clamp(0.25, 6.0);
      _pushCamera();
      _lastFocalPoint = details.localFocalPoint;
      return;
    }

    final last = _lastFocalPoint;
    _lastFocalPoint = details.localFocalPoint;
    if (last == null) return;

    final dx = details.localFocalPoint.dx - last.dx;
    final dy = details.localFocalPoint.dy - last.dy;
    final speed = 0.008;

    switch (scene.movement) {
      case CameraMovement.rotate3:
        _yaw -= dx * speed;
        _pitch = (_pitch + dy * speed).clamp(-1.45, 1.45);
        _pushCamera();
        break;
      case CameraMovement.rotate4:
        scene.transform.rotatePair(3, dx * speed, dy * speed);
        scene.repaint_counter.value++;
        break;
      case CameraMovement.rotate5:
        if (scene.polytope.dim >= 5) {
          scene.transform.rotatePair(4, dx * speed, dy * speed);
          scene.repaint_counter.value++;
        }
        break;
      case CameraMovement.zolly:
        scene.transform.zollyBy(3, dy * 2.0);
        scene.repaint_counter.value++;
        break;
      default:
        _yaw -= dx * speed;
        _pitch = (_pitch + dy * speed).clamp(-1.45, 1.45);
        _pushCamera();
        break;
    }
  }

  void _onScaleEnd(ScaleEndDetails details) {
    _lastFocalPoint = null;
  }

  String _modeLabel(CameraMovement m) {
    switch (m) {
      case CameraMovement.rotate3:
        return 'R3';
      case CameraMovement.rotate4:
        return 'R4';
      case CameraMovement.rotate5:
        return 'R5';
      case CameraMovement.zolly:
        return 'Zolly';
      case CameraMovement.translate:
        return 'Move';
      case CameraMovement.scale:
        return 'Scale';
    }
  }

  @override
  Widget build(BuildContext context) {
    final scene = _scene;
    if (scene == null) {
      return const Center(child: Text('No scene available.'));
    }

    return LayoutBuilder(
      builder: (context, constraints) {
        final dpr = MediaQuery.devicePixelRatioOf(context);
        final w = (constraints.maxWidth * dpr).round().clamp(1, 4096);
        final h = (constraints.maxHeight * dpr).round().clamp(1, 4096);
        final nextSize = Size(w.toDouble(), h.toDouble());
        if (_textureId != null && nextSize != _lastPixelSize) {
          _lastPixelSize = nextSize;
          AndroidXRSupport.channel.invokeMethod(
              'resizeSession', {'width': w, 'height': h}).ignore();
        }

        return Stack(
          fit: StackFit.expand,
          children: [
            // Full-bleed GLES3 instanced viewport.
            GestureDetector(
              behavior: HitTestBehavior.opaque,
              onScaleStart: _onScaleStart,
              onScaleUpdate: _onScaleUpdate,
              onScaleEnd: _onScaleEnd,
              child: _textureId != null
                  ? Texture(textureId: _textureId!)
                  : ColoredBox(
                      color: const Color(0xFF0A0D14),
                      child: Center(
                        child: _error != null
                            ? Text(
                                _error!,
                                style: const TextStyle(color: Colors.redAccent),
                              )
                            : const CircularProgressIndicator(),
                      ),
                    ),
            ),

            // Top translucent control bar.
            Positioned(
              top: 8,
              left: 8,
              right: 8,
              child: Material(
                color: Colors.black54,
                borderRadius: BorderRadius.circular(12),
                child: SingleChildScrollView(
                  scrollDirection: Axis.horizontal,
                  padding: const EdgeInsets.symmetric(horizontal: 6),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      IconButton(
                        icon: const Icon(Icons.arrow_back, color: Colors.white),
                        tooltip: 'Exit XR',
                        onPressed: () {
                          widget.support.isActive = false;
                          widget.support.onExitXR?.call();
                        },
                      ),
                      DropdownButton<Regular>(
                        value: scene.type,
                        dropdownColor: Colors.grey[900],
                        style: const TextStyle(color: Colors.white),
                        underline: const SizedBox.shrink(),
                        items: Regular.values
                            .map((p) => DropdownMenuItem(
                                  value: p,
                                  child: Text(p.localizedName(context)),
                                ))
                            .toList(),
                        onChanged: (Regular? next) {
                          if (next != null && next != scene.type) {
                            setState(() {
                              scene.setPolytope(next);
                              _scheduleSync();
                            });
                          }
                        },
                      ),
                      const SizedBox(width: 8),
                      DropdownButton<int>(
                        value: scene.polytope.dim,
                        dropdownColor: Colors.grey[900],
                        style: const TextStyle(color: Colors.white),
                        underline: const SizedBox.shrink(),
                        items: [
                          for (var i = Regular.min_dim;
                              i <= Regular.max_dim;
                              i++)
                            DropdownMenuItem(
                              value: i,
                              child: Text('${i}D'),
                            ),
                        ],
                        onChanged: (int? dim) {
                          if (dim != null && dim != scene.polytope.dim) {
                            setState(() {
                              scene.setDim(dim);
                              _scheduleSync();
                            });
                          }
                        },
                      ),
                      const SizedBox(width: 8),
                      DropdownButton<CameraMovement>(
                        value: scene.movement,
                        dropdownColor: Colors.grey[900],
                        style: const TextStyle(color: Colors.white),
                        underline: const SizedBox.shrink(),
                        items: CameraMovement.values
                            .map((m) => DropdownMenuItem(
                                  value: m,
                                  child: Text(_modeLabel(m)),
                                ))
                            .toList(),
                        onChanged: (CameraMovement? m) {
                          if (m != null) {
                            setState(() {
                              scene.movement = m;
                            });
                          }
                        },
                      ),
                      IconButton(
                        icon: const Icon(Icons.center_focus_strong,
                            color: Colors.white),
                        tooltip: 'Reset view',
                        onPressed: _resetView,
                      ),
                    ],
                  ),
                ),
              ),
            ),

            // Bottom translucent slice control bar.
            Positioned(
              bottom: 8,
              left: 8,
              right: 8,
              child: Material(
                color: Colors.black54,
                borderRadius: BorderRadius.circular(12),
                child: Padding(
                  padding:
                      const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Row(
                        children: [
                          Text(
                            context.l10n.sliceLabel,
                            style: const TextStyle(color: Colors.white),
                          ),
                          Checkbox(
                            value: scene.slice_active,
                            onChanged: (bool? v) {
                              if (v == null) return;
                              setState(() {
                                scene.changeSlice(v);
                                _scheduleSync();
                              });
                            },
                          ),
                          const Spacer(),
                          Text(
                            '${_spatialScene.sphereCount}v / ${_spatialScene.cylinderCount}e',
                            style: const TextStyle(
                              color: Colors.white70,
                              fontSize: 12,
                            ),
                          ),
                        ],
                      ),
                      if (scene.slice != null)
                        scene.slice!.slider.build(context),
                    ],
                  ),
                ),
              ),
            ),
          ],
        );
      },
    );
  }
}
