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
import 'dart:js_interop';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:web/web.dart' as web;
import 'package:webxr/webxr.dart' as webxr;

import 'scene.dart';
import 'spatial_scene.dart';
import 'webxr_menu.dart';
import 'webxr_renderer.dart';
import 'xr_support.dart';

/// Workaround for package:webxr 0.2.0 declaring updateRenderState() as
/// returning non-nullable JSPromise, when the WebXR spec returns undefined.
extension _XRSessionFix on webxr.XRSession {
  @JS('updateRenderState')
  external void updateRenderStateVoid([webxr.XRRenderStateInit state]);
}

/// Nullable framebuffer getter (framebuffer is null in inline sessions).
extension _XRWebGLLayerFix on webxr.XRWebGLLayer {
  @JS('framebuffer')
  external web.WebGLFramebuffer? get framebufferOrNull;
}

XRSupport getXRSupport() {
  return WebXRSupport();
}

class WebXRSupport extends XRSupport {
  bool vrSupported = false;
  bool arSupported = false;
  bool inlineSupported = false;

  @override
  Future<void> checkSupport() async {
    supported = await supportsXR();
  }

  Future<bool> supportsXR() async {
    final navigator = webxr.Navigator.$(web.window.navigator);
    final xr = navigator.xr;
    if (xr == null) {
      print('RED: WebXR is not supported in this browser.');
      return false;
    }

    try {
      final vr = await xr.isSessionSupported('immersive-vr'.toJS).toDart;
      vrSupported = vr.toDart;

      final ar = await xr.isSessionSupported('immersive-ar'.toJS).toDart;
      arSupported = ar.toDart;

      final inline = await xr.isSessionSupported('inline'.toJS).toDart;
      inlineSupported = inline.toDart;

      return vrSupported || arSupported || inlineSupported;
    } catch (e) {
      print('Error checking WebXR support: $e');
    }
    return false;
  }

  webxr.XRSessionMode get preferredMode {
    if (arSupported) return 'immersive-ar'.toJS;
    if (vrSupported) return 'immersive-vr'.toJS;
    return 'inline'.toJS;
  }

  String get preferredModeName {
    if (arSupported) return 'AR (Passthrough)';
    if (vrSupported) return 'VR (Headset)';
    return 'Inline 3D';
  }

  @override
  Future<bool> switchToXR({bool opaque = false}) async {
    final navigator = webxr.Navigator.$(web.window.navigator);
    final xr = navigator.xr;
    if (xr == null) {
      print('RED: WebXR is not supported in this browser');
      return false;
    }
    isActive = true;
    return true;
  }

  @override
  Widget buildScene(BuildContext context) {
    return WebXRWidget(this);
  }
}

class WebXRWidget extends StatefulWidget {
  final WebXRSupport support;

  const WebXRWidget(this.support, {super.key});

  @override
  State<WebXRWidget> createState() => _WebXRWidgetState();
}

class _WebXRWidgetState extends State<WebXRWidget> {
  String _status = "Ready to start XR session";
  webxr.XRSession? _session;
  bool _starting = false;

  @override
  void initState() {
    super.initState();
    // In WebXR, session start requires a direct user gesture (button tap).
  }

  Future<void> _startXR({
    webxr.XRSessionMode? modeOverride,
    String? modeLabel,
  }) async {
    if (_starting || _session != null) return;
    setState(() {
      _starting = true;
      _status = "Requesting XR session...";
    });

    webxr.XRSession? startedSession;
    try {
      final navigator = webxr.Navigator.$(web.window.navigator);
      final xr = navigator.xr;
      if (xr == null) {
        throw Exception('WebXR not supported');
      }

      final mode = modeOverride ?? widget.support.preferredMode;
      final label = modeLabel ?? widget.support.preferredModeName;
      final isAR = mode.toDart == 'immersive-ar';
      print('WEBXR: 1. requestSession($mode)');
      final session = await xr.requestSession(mode).toDart;
      startedSession = session;
      print('WEBXR: 2. session obtained');

      // Create WebGL2 canvas context for stereoscopic rendering
      final canvas =
          web.document.createElement('canvas') as web.HTMLCanvasElement;
      final gl = canvas.getContext(
        'webgl2',
        {'xrCompatible': true, 'alpha': true}.jsify(),
      ) as web.WebGL2RenderingContext?;

      if (gl == null) {
        throw Exception('WebGL2 context creation failed');
      }
      print('WEBXR: 3. WebGL2 context created');

      final renderer = WebXRRenderer(gl);
      if (!renderer.isInitialized) {
        throw Exception('WebXRRenderer shader initialization failed');
      }
      print('WEBXR: 4. WebXRRenderer initialized');

      final baseLayer = webxr.XRWebGLLayer(session, gl);
      final renderState = webxr.XRRenderStateInit.$(JSObject())
        ..baseLayer = baseLayer;
      session.updateRenderStateVoid(renderState);
      print('WEBXR: 5. updateRenderState done');

      // Obtain reference space (try local first for 6DoF, fall back to viewer)
      web.XRReferenceSpace refSpace;
      try {
        refSpace = await session.requestReferenceSpace('local'.toJS).toDart
            as web.XRReferenceSpace;
        print('WEBXR: 6. local refSpace obtained');
      } catch (_) {
        refSpace = await session.requestReferenceSpace('viewer'.toJS).toDart
            as web.XRReferenceSpace;
        print('WEBXR: 6. viewer refSpace obtained');
      }

      setState(() {
        _session = session;
        _starting = false;
        _status = "XR Session Active ($label)";
      });

      // Track active hand pinches for 3D/4D rotation, two-hand scaling, and
      // floating 3D menu button clicks.
      final spatialScene = SpatialScene();
      final menu = WebXRMenu();
      menu.update(widget.support.scene, null);
      renderer.uploadPanelCanvas(menu.canvas);
      menu.needsUpload = false;

      final Set<String> selectingHands = {};
      final Set<String> menuClickHands = {};
      String? sliderDragHand;
      String? panelDragHand;
      double panelDragDist = 0.8;
      double panelDragOffsetX = 0.0;
      double panelDragOffsetY = 0.0;
      double panelDragOffsetZ = 0.0;
      final Map<String, List<double>> lastHandPos = {};
      final Map<String, String?> handHoveredButton = {};
      final Map<String, double> handHoverCanvasX = {};
      final Map<String, MenuHit> handHoverHit = {};
      double? prevTwoHandDist;
      List<double>? prevTwoHandMid;

      // World-space position of the polytope (meters, offset right of menu).
      double polyX = 0.45;
      double polyY = -0.05;
      double polyZ = -0.80;
      final polyModelMatrix = WebXRRenderer.defaultModelMatrix(
        tz: polyZ,
        ty: polyY,
      );
      polyModelMatrix[12] = polyX;

      // Angular velocity (rad/s) for rotation momentum after release.
      double vel3X = 0.0;
      double vel3Y = 0.0;
      double vel4X = 0.0;
      double vel4Y = 0.0;
      double vel5X = 0.0;
      double vel5Y = 0.0;
      final Map<String, double> dragVelX = {};
      final Map<String, double> dragVelY = {};
      final Map<String, double> dragMoved = {};
      bool wasTwoHandScaling = false;

      void onSelectChange(
          String name, webxr.XRInputSourceEvent event, bool active) {
        try {
          final src = event.inputSource;
          final hand = src.handedness.toString();
          if (active) {
            final hovered = handHoveredButton[hand];
            if (hovered != null) {
              menuClickHands.add(hand);
              if (hovered == 'grab_bar') {
                panelDragHand = hand;
                final hit = handHoverHit[hand];
                if (hit != null) {
                  panelDragDist = hit.t;
                  panelDragOffsetX = menu.centerX - hit.x;
                  panelDragOffsetY = menu.centerY - hit.y;
                  panelDragOffsetZ = menu.centerZ - hit.z;
                }
                print('WEBXR: panel drag start ($hand)');
                return;
              }
              if (hovered == 'slice_slider') {
                sliderDragHand = hand;
                final cx = handHoverCanvasX[hand];
                if (cx != null) {
                  menu.setSliderFromCanvasX(cx, widget.support.scene);
                }
                print('WEBXR: slider drag start ($hand)');
                return;
              }
              print('WEBXR: menu click $hovered ($hand)');
              final action = menu.trigger(hovered, widget.support.scene);
              switch (action) {
                case MenuAction.exitXR:
                  session.end();
                case MenuAction.stopSpin:
                  vel3X = 0.0;
                  vel3Y = 0.0;
                  vel4X = 0.0;
                  vel4Y = 0.0;
                  vel5X = 0.0;
                  vel5Y = 0.0;
                case MenuAction.resetView:
                  vel3X = 0.0;
                  vel3Y = 0.0;
                  vel4X = 0.0;
                  vel4Y = 0.0;
                  vel5X = 0.0;
                  vel5Y = 0.0;
                  polyX = 0.45;
                  polyY = -0.05;
                  polyZ = -0.80;
                  polyModelMatrix[12] = polyX;
                  polyModelMatrix[13] = polyY;
                  polyModelMatrix[14] = polyZ;
                  spatialScene.worldScale = 0.35;
                case MenuAction.none:
                  break;
              }
              return;
            }
            // Grabbing the polytope catches / stops its current spin.
            vel3X = 0.0;
            vel3Y = 0.0;
            vel4X = 0.0;
            vel4Y = 0.0;
            vel5X = 0.0;
            vel5Y = 0.0;
            selectingHands.add(hand);
            if (selectingHands.length >= 2) {
              wasTwoHandScaling = true;
            } else {
              wasTwoHandScaling = false;
            }
            lastHandPos.remove(hand);
            dragVelX[hand] = 0.0;
            dragVelY[hand] = 0.0;
            dragMoved[hand] = 0.0;
          } else {
            if (sliderDragHand == hand) {
              sliderDragHand = null;
            }
            if (panelDragHand == hand) {
              panelDragHand = null;
            }
            final wasSelecting = selectingHands.remove(hand);
            menuClickHands.remove(hand);
            lastHandPos.remove(hand);

            if (wasSelecting && !wasTwoHandScaling && selectingHands.isEmpty) {
              final moved = dragMoved[hand] ?? 0.0;
              if (moved > 0.015) {
                const double maxVel = 3.5;
                const double minVel = 0.12;
                double vx = (dragVelX[hand] ?? 0.0).clamp(-maxVel, maxVel);
                double vy = (dragVelY[hand] ?? 0.0).clamp(-maxVel, maxVel);
                if (vx.abs() < minVel && vy.abs() < minVel) {
                  vx = 0.0;
                  vy = 0.0;
                }
                final scene = widget.support.scene;
                if (scene != null) {
                  final CameraMovement mode = menu.handMode;
                  if (mode == CameraMovement.rotate3 ||
                      mode == CameraMovement.rotate4 ||
                      mode == CameraMovement.rotate5) {
                    final int targetDim =
                        mode.dim < scene.polytope.dim ? mode.dim : 2;
                    if (targetDim == 4) {
                      vel5X = vx;
                      vel5Y = vy;
                    } else if (targetDim == 3) {
                      vel4X = vx;
                      vel4Y = vy;
                    } else {
                      vel3X = vx;
                      vel3Y = vy;
                    }
                  }
                }
              }
            }
            dragVelX.remove(hand);
            dragVelY.remove(hand);
            dragMoved.remove(hand);
            if (selectingHands.length < 2) {
              prevTwoHandDist = null;
              prevTwoHandMid = null;
            }
            if (selectingHands.isEmpty) {
              wasTwoHandScaling = false;
            }
          }
          print('WEBXR: input $name handedness=$hand '
              'targetRayMode=${src.targetRayMode}');
        } catch (e) {
          print('WEBXR: input $name (err: $e)');
        }
      }

      session.onselectstart = webxr.XRInputSourceEventHandler.$(
          ((webxr.XRInputSourceEvent e) =>
              onSelectChange('selectstart', e, true)).toJS);
      session.onselectend = webxr.XRInputSourceEventHandler.$(
          ((webxr.XRInputSourceEvent e) =>
              onSelectChange('selectend', e, false)).toJS);
      session.onsqueezestart = webxr.XRInputSourceEventHandler.$(
          ((webxr.XRInputSourceEvent e) =>
              onSelectChange('squeezestart', e, true)).toJS);
      session.onsqueezeend = webxr.XRInputSourceEventHandler.$(
          ((webxr.XRInputSourceEvent e) =>
              onSelectChange('squeezeend', e, false)).toJS);

      // Handle session end
      session.onend = webxr.XRSessionEventHandler.$(((web.Event event) {
        print('WEBXR: session ended');
        if (mounted) {
          setState(() {
            _session = null;
            _status = "XR Session Ended";
          });
        }
        widget.support.isActive = false;
        widget.support.onExitXR?.call();
      }).toJS);

      // Start the render loop
      final pointerScene = SpatialScene();
      int lastRepaintVersion = -1;
      int lastPolyVertexCount = -1;
      double lastWorldScale = -1.0;
      bool spatialBuffersUploaded = false;
      bool pointerOverwroteBuffers = false;
      final identityMatrix = Float32List.fromList([
        1, 0, 0, 0, //
        0, 1, 0, 0,
        0, 0, 1, 0,
        0, 0, 0, 1,
      ]);
      int frameCount = 0;
      double? lastFrameTimeMs;
      late webxr.XRFrameRequestCallback onFrameCallback;

      onFrameCallback = ((web.DOMHighResTimeStamp time, webxr.XRFrame frame) {
        if (_session == null || !widget.support.isActive) return;

        try {
          final nowMs = time.toDouble();
          final dt = lastFrameTimeMs == null
              ? 1.0 / 72.0
              : ((nowMs - lastFrameTimeMs!) / 1000.0).clamp(0.004, 0.1);
          lastFrameTimeMs = nowMs;

          final pose = frame.getViewerPose(refSpace);
          if (frameCount < 3) {
            print('WEBXR: frame $frameCount pose=${pose != null}');
          }
          if (pose != null) {
            // Process hand/controller poses for pointer visuals and manipulation
            final pointerSpheres = <SphereInstance>[];
            final pointerCylinders = <CylinderInstance>[];
            final currentHandPos = <String, List<double>>{};

            final scene = widget.support.scene;
            final inputSources = session.inputSources;
            final numInputs = inputSources.length.toDartInt;
            final viewerMatrix = pose.transform.matrix.toDart;
            final headX = viewerMatrix[12];
            final headZ = viewerMatrix[14];
            String? anyHoveredButton;
            handHoveredButton.clear();
            handHoverCanvasX.clear();
            handHoverHit.clear();
            for (int i = 0; i < numInputs; i++) {
              final src = inputSources[i.toJS];
              final hand = src.handedness;
              final inputPose = frame.getPose(src.targetRaySpace, refSpace);
              if (inputPose == null) continue;

              final m = inputPose.transform.matrix.toDart;
              final px = m[12];
              final py = m[13];
              final pz = m[14];
              // Forward ray direction is -Z column of transform matrix.
              final fx = -m[8];
              final fy = -m[9];
              final fz = -m[10];

              currentHandPos[hand] = [px, py, pz];

              if (panelDragHand == hand) {
                final targetX = px + fx * panelDragDist + panelDragOffsetX;
                final targetY = py + fy * panelDragDist + panelDragOffsetY;
                final targetZ = pz + fz * panelDragDist + panelDragOffsetZ;
                menu.setPositionAndFace(
                  targetX,
                  targetY,
                  targetZ,
                  headX,
                  headZ,
                );
                anyHoveredButton = 'grab_bar';
              }

              if (sliderDragHand == hand) {
                final cx = menu.planeCanvasX(px, py, pz, fx, fy, fz);
                if (cx != null) {
                  menu.setSliderFromCanvasX(cx, scene);
                }
              }

              final hit = menu.hitTest(px, py, pz, fx, fy, fz);
              if (hit != null) {
                handHoveredButton[hand] = hit.buttonId;
                handHoverCanvasX[hand] = hit.canvasX;
                handHoverHit[hand] = hit;
                anyHoveredButton ??= hit.buttonId;
              }

              final isPinching = selectingHands.contains(hand) ||
                  menuClickHands.contains(hand);
              final Color pointerColor = hand == 'left'
                  ? (isPinching ? Colors.orangeAccent : Colors.purpleAccent)
                  : (isPinching ? Colors.greenAccent : Colors.cyanAccent);

              pointerSpheres.add(SphereInstance(
                x: px,
                y: py,
                z: pz,
                radius: isPinching ? 0.014 : 0.010,
                color: pointerColor,
              ));
              final double rayLen = hit != null ? hit.t : 0.25;
              pointerCylinders.add(CylinderInstance(
                x1: px,
                y1: py,
                z1: pz,
                x2: px + fx * rayLen,
                y2: py + fy * rayLen,
                z2: pz + fz * rayLen,
                radius: isPinching ? 0.003 : 0.0018,
                color: pointerColor,
              ));
              if (hit != null) {
                pointerSpheres.add(SphereInstance(
                  x: hit.x,
                  y: hit.y,
                  z: hit.z,
                  radius: 0.006,
                  color: Colors.white,
                ));
              }
            }
            pointerScene.setCustomInstances(pointerSpheres, pointerCylinders);

            menu.tickSliceAnimation(scene, dt);
            menu.update(
              scene,
              anyHoveredButton,
              draggingSlider: sliderDragHand != null,
              draggingPanel: panelDragHand != null,
            );
            if (menu.needsUpload) {
              renderer.uploadPanelCanvas(menu.canvas);
              menu.needsUpload = false;
            }

            // Apply pinch-drag gestures or momentum coasting to the scene
            if (scene != null && selectingHands.isNotEmpty) {
              if (selectingHands.contains('left') &&
                  selectingHands.contains('right') &&
                  currentHandPos.containsKey('left') &&
                  currentHandPos.containsKey('right')) {
                // Two-hand pinch: scale and move (3D pan) polytope
                final l = currentHandPos['left']!;
                final r = currentHandPos['right']!;
                final dx = l[0] - r[0];
                final dy = l[1] - r[1];
                final dz = l[2] - r[2];
                final dist = math.sqrt(dx * dx + dy * dy + dz * dz);
                if (prevTwoHandDist != null && prevTwoHandDist! > 0.02) {
                  spatialScene.worldScale =
                      (spatialScene.worldScale * (dist / prevTwoHandDist!))
                          .clamp(0.08, 1.2);
                }
                final mid = [
                  (l[0] + r[0]) * 0.5,
                  (l[1] + r[1]) * 0.5,
                  (l[2] + r[2]) * 0.5,
                ];
                if (prevTwoHandMid != null) {
                  polyX =
                      (polyX + (mid[0] - prevTwoHandMid![0])).clamp(-2.0, 2.0);
                  polyY =
                      (polyY + (mid[1] - prevTwoHandMid![1])).clamp(-1.2, 1.5);
                  polyZ = (polyZ + (mid[2] - prevTwoHandMid![2]))
                      .clamp(-3.5, -0.25);
                  polyModelMatrix[12] = polyX;
                  polyModelMatrix[13] = polyY;
                  polyModelMatrix[14] = polyZ;
                }
                prevTwoHandDist = dist;
                prevTwoHandMid = mid;
                lastHandPos['left'] = l;
                lastHandPos['right'] = r;
              } else {
                prevTwoHandDist = null;
                prevTwoHandMid = null;
                bool rotated = false;
                const double rotSpeed = 6.0; // radians per meter of hand drag
                for (final hand in selectingHands) {
                  final pos = currentHandPos[hand];
                  if (pos == null) continue;
                  final prev = lastHandPos[hand];
                  if (prev != null) {
                    final dx = pos[0] - prev[0];
                    final dy = pos[1] - prev[1];
                    final dz = pos[2] - prev[2];
                    final CameraMovement mode = menu.handMode;

                    if (mode == CameraMovement.rotate3 ||
                        mode == CameraMovement.rotate4 ||
                        mode == CameraMovement.rotate5) {
                      final instVx = (dx * rotSpeed) / dt;
                      final instVy = (dy * rotSpeed) / dt;
                      dragVelX[hand] =
                          (dragVelX[hand] ?? 0.0) * 0.65 + instVx * 0.35;
                      dragVelY[hand] =
                          (dragVelY[hand] ?? 0.0) * 0.65 + instVy * 0.35;
                      dragMoved[hand] =
                          (dragMoved[hand] ?? 0.0) + dx.abs() + dy.abs();

                      if (dx.abs() > 1e-5 || dy.abs() > 1e-5) {
                        final int targetDim =
                            mode.dim < scene.polytope.dim ? mode.dim : 2;
                        scene.transform.rotate(0, targetDim, dx * rotSpeed);
                        scene.transform.rotate(1, targetDim, dy * rotSpeed);
                        rotated = true;
                      }
                    } else if (mode == CameraMovement.zolly) {
                      dragVelX[hand] = 0.0;
                      dragVelY[hand] = 0.0;
                      if (dx.abs() > 1e-5) {
                        scene.transform.zollyBy(2, dx * 200.0);
                        rotated = true;
                      }
                      if (dy.abs() > 1e-5 && scene.polytope.dim >= 4) {
                        scene.transform.zollyBy(3, dy * 200.0);
                        rotated = true;
                      }
                    } else if (mode == CameraMovement.translate) {
                      dragVelX[hand] = 0.0;
                      dragVelY[hand] = 0.0;
                      polyX = (polyX + dx).clamp(-2.0, 2.0);
                      polyY = (polyY + dy).clamp(-1.2, 1.5);
                      polyZ = (polyZ + dz).clamp(-3.5, -0.25);
                      polyModelMatrix[12] = polyX;
                      polyModelMatrix[13] = polyY;
                      polyModelMatrix[14] = polyZ;
                    } else if (mode == CameraMovement.scale) {
                      dragVelX[hand] = 0.0;
                      dragVelY[hand] = 0.0;
                      if (dy.abs() > 1e-5) {
                        spatialScene.worldScale =
                            (spatialScene.worldScale * (1.0 + dy * 2.0))
                                .clamp(0.10, 1.50);
                        lastRepaintVersion = -1;
                        spatialBuffersUploaded = false;
                        rotated = true;
                      }
                    }
                  }
                  lastHandPos[hand] = pos;
                }
                if (rotated) {
                  scene.updateScene();
                }
              }
            } else if (scene != null) {
              if (scene.polytope.dim < 4) {
                vel4X = 0.0;
                vel4Y = 0.0;
              }
              if (scene.polytope.dim < 5) {
                vel5X = 0.0;
                vel5Y = 0.0;
              }
              bool coasted = false;
              if (vel3X != 0.0 || vel3Y != 0.0) {
                scene.transform.rotate(0, 2, vel3X * dt);
                scene.transform.rotate(1, 2, vel3Y * dt);
                coasted = true;
              }
              if ((vel4X != 0.0 || vel4Y != 0.0) && scene.polytope.dim >= 4) {
                scene.transform.rotate(0, 3, vel4X * dt);
                scene.transform.rotate(1, 3, vel4Y * dt);
                coasted = true;
              }
              if ((vel5X != 0.0 || vel5Y != 0.0) && scene.polytope.dim >= 5) {
                scene.transform.rotate(0, 4, vel5X * dt);
                scene.transform.rotate(1, 4, vel5Y * dt);
                coasted = true;
              }
              if (coasted) {
                scene.updateScene();
              }
            }

            gl.bindFramebuffer(web.WebGLRenderingContext.FRAMEBUFFER,
                baseLayer.framebufferOrNull);
            gl.clearColor(0.0, 0.0, 0.0, isAR ? 0.0 : 1.0);
            gl.clear(web.WebGLRenderingContext.COLOR_BUFFER_BIT |
                web.WebGLRenderingContext.DEPTH_BUFFER_BIT);

            bool sceneChanged = false;
            if (scene != null) {
              final currentVersion = scene.repaint_counter.value;
              final currentVertexCount = scene.polytope.vertices.length;
              final currentWorldScale = spatialScene.worldScale;
              if (currentVersion != lastRepaintVersion ||
                  currentVertexCount != lastPolyVertexCount ||
                  (currentWorldScale - lastWorldScale).abs() > 1e-5) {
                spatialScene.updateFromScene(scene);
                lastRepaintVersion = currentVersion;
                lastPolyVertexCount = currentVertexCount;
                lastWorldScale = currentWorldScale;
                sceneChanged = true;
              }
            }

            final views = pose.views.toDart;
            if (frameCount < 3) {
              print('WEBXR: frame $frameCount views=${views.length} '
                  'spheres=${spatialScene.sphereCount} '
                  'cylinders=${spatialScene.cylinderCount}');
            }
            // Pass 1: Render spatialScene for all eyes, uploading GPU buffers
            // at most once per frame (only when dirty or clobbered by pointers).
            final needSpatialUpload = sceneChanged ||
                !spatialBuffersUploaded ||
                pointerOverwroteBuffers;
            for (int i = 0; i < views.length; i++) {
              final view = views[i] as webxr.XRView;
              final viewport = baseLayer.getViewport(view);
              if (viewport != null) {
                gl.viewport(
                    viewport.x, viewport.y, viewport.width, viewport.height);
              }
              renderer.render(
                spatialScene: spatialScene,
                projectionMatrix: view.projectionMatrix.toDart,
                viewMatrix: view.transform.inverse.matrix.toDart,
                modelMatrix: polyModelMatrix,
                uploadBuffers: needSpatialUpload && i == 0,
                wireframe: menu.wireframe,
              );
            }
            spatialBuffersUploaded = true;
            pointerOverwroteBuffers = false;

            // Pass 2: Render 3D menu panel and hand pointer rays/dots.
            final hasPointers = pointerScene.sphereCount > 0;
            for (int i = 0; i < views.length; i++) {
              final view = views[i] as webxr.XRView;
              final viewport = baseLayer.getViewport(view);
              if (viewport != null) {
                gl.viewport(
                    viewport.x, viewport.y, viewport.width, viewport.height);
              }
              final projMatrix = view.projectionMatrix.toDart;
              final viewMatrix = view.transform.inverse.matrix.toDart;
              renderer.renderPanel(
                projectionMatrix: projMatrix,
                viewMatrix: viewMatrix,
                modelMatrix: menu.modelMatrix,
              );
              if (hasPointers) {
                renderer.render(
                  spatialScene: pointerScene,
                  projectionMatrix: projMatrix,
                  viewMatrix: viewMatrix,
                  modelMatrix: identityMatrix,
                  uploadBuffers: i == 0,
                );
                pointerOverwroteBuffers = true;
              }
            }
          }
          frameCount++;
          session.requestAnimationFrame(onFrameCallback);
        } catch (e, st) {
          print('RED: WebXR frame error: $e\n$st');
          if (mounted) {
            setState(() {
              _status = 'WebXR frame error: $e';
            });
          }
          session.end();
        }
      }).toJS;

      print('WEBXR: 7. requesting first XR animation frame');
      session.requestAnimationFrame(onFrameCallback);
    } catch (e, st) {
      print('RED: Error starting XR session: $e\n$st');
      if (startedSession != null) {
        try {
          startedSession.end();
        } catch (_) {}
      }
      if (mounted) {
        setState(() {
          _starting = false;
          _status = "Failed to start XR session: $e";
        });
      }
      widget.support.isActive = false;
    }
  }

  Future<void> _endXR() async {
    if (_session != null) {
      await _session!.end().toDart;
    } else {
      widget.support.isActive = false;
      widget.support.onExitXR?.call();
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: const Text("Polytope WebXR"),
        leading: IconButton(
          icon: const Icon(Icons.arrow_back),
          tooltip: "Return to 2D View",
          onPressed: _endXR,
        ),
      ),
      body: Center(
        child: SingleChildScrollView(
          padding: const EdgeInsets.all(24.0),
          child: Column(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              Icon(
                Icons.view_in_ar,
                size: 72,
                color: Theme.of(context).colorScheme.primary,
              ),
              const SizedBox(height: 20),
              Text(
                _status,
                style: Theme.of(context).textTheme.titleMedium,
                textAlign: TextAlign.center,
              ),
              const SizedBox(height: 8),
              Text(
                'VR: ${widget.support.vrSupported}, '
                'AR: ${widget.support.arSupported}, '
                'Inline: ${widget.support.inlineSupported}',
                style: Theme.of(context).textTheme.bodySmall,
                textAlign: TextAlign.center,
              ),
              const SizedBox(height: 30),
              if (_session == null) ...[
                ElevatedButton.icon(
                  onPressed: _starting ? null : () => _startXR(),
                  icon: const Icon(Icons.play_arrow),
                  label: Text("Enter ${widget.support.preferredModeName}"),
                  style: ElevatedButton.styleFrom(
                    padding: const EdgeInsets.symmetric(
                        horizontal: 24, vertical: 14),
                  ),
                ),
                if (widget.support.arSupported &&
                    widget.support.vrSupported) ...[
                  const SizedBox(height: 12),
                  OutlinedButton.icon(
                    onPressed: _starting
                        ? null
                        : () => _startXR(
                              modeOverride: 'immersive-vr'.toJS,
                              modeLabel: 'VR (Opaque)',
                            ),
                    icon: const Icon(Icons.vrpano),
                    label: const Text("Enter VR (Opaque)"),
                  ),
                ],
              ] else
                ElevatedButton.icon(
                  onPressed: _endXR,
                  icon: const Icon(Icons.stop),
                  label: const Text("End XR Session"),
                  style: ElevatedButton.styleFrom(
                    backgroundColor:
                        Theme.of(context).colorScheme.errorContainer,
                    foregroundColor:
                        Theme.of(context).colorScheme.onErrorContainer,
                    padding: const EdgeInsets.symmetric(
                        horizontal: 24, vertical: 14),
                  ),
                ),
              const SizedBox(height: 16),
              OutlinedButton.icon(
                onPressed: _endXR,
                icon: const Icon(Icons.close),
                label: const Text("Exit to 2D Mode"),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
