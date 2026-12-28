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

package org.gchouse.polytope

import android.graphics.SurfaceTexture
import android.opengl.EGL14
import android.opengl.EGLConfig
import android.opengl.EGLContext
import android.opengl.EGLDisplay
import android.opengl.EGLSurface
import android.opengl.GLES30
import android.opengl.Matrix
import android.util.Log
import android.view.Surface
import java.nio.ByteBuffer
import java.nio.ByteOrder
import java.nio.FloatBuffer
import java.nio.ShortBuffer
import kotlin.math.PI
import kotlin.math.cos
import kotlin.math.sin

/**
 * Hardware-instanced OpenGL ES 3.0 renderer for Polytope spheres and cylinders.
 * Renders directly into a Flutter SurfaceTextureEntry on a dedicated EGL thread.
 */
class PolytopeGlesRenderer(
    private val surfaceTexture: SurfaceTexture,
    initialWidth: Int,
    initialHeight: Int,
) {
    private val tag = "PolytopeGlesRenderer"
    private val lock = Object()

    @Volatile
    private var running = false
    private var renderThread: Thread? = null

    private var surfaceWidth = initialWidth.coerceAtLeast(1)
    private var surfaceHeight = initialHeight.coerceAtLeast(1)
    private var sizeChanged = false
    private var dirty = true

    // Pending instance data (written from platform thread, read from GL thread).
    private var pendingSpheres: FloatArray = FloatArray(0)
    private var pendingSphereCount: Int = 0
    private var pendingCylinders: FloatArray = FloatArray(0)
    private var pendingCylinderCount: Int = 0
    private var geometryDirty = false

    // Orbit camera parameters (written from platform thread, read from GL thread).
    private var camYaw = 0.0f
    private var camPitch = 0.25f
    private var camDistance = 1.15f

    // EGL state.
    private var eglDisplay: EGLDisplay = EGL14.EGL_NO_DISPLAY
    private var eglContext: EGLContext = EGL14.EGL_NO_CONTEXT
    private var eglSurface: EGLSurface = EGL14.EGL_NO_SURFACE
    private var surface: Surface? = null

    // GL state.
    private var sphereProgram = 0
    private var cylinderProgram = 0
    private var sphereVao = 0
    private var sphereInstanceVbo = 0
    private var sphereIndexCount = 0
    private var sphereBufferCapacityFloats = 0

    private var cylinderVao = 0
    private var cylinderInstanceVbo = 0
    private var cylinderIndexCount = 0
    private var cylinderBufferCapacityFloats = 0

    private var sphereCount = 0
    private var cylinderCount = 0

    private val projectionMatrix = FloatArray(16)
    private val viewMatrix = FloatArray(16)
    private val modelMatrix = FloatArray(16)

    private var sphereUniformProj = -1
    private var sphereUniformView = -1
    private var sphereUniformModel = -1
    private var sphereUniformLight = -1

    private var cylinderUniformProj = -1
    private var cylinderUniformView = -1
    private var cylinderUniformModel = -1
    private var cylinderUniformLight = -1

    fun start() {
        if (running) return
        running = true
        renderThread = Thread(::runLoop, "PolytopeGles3Thread").also { it.start() }
    }

    fun stop() {
        synchronized(lock) {
            running = false
            lock.notifyAll()
        }
        renderThread?.join(2000)
        renderThread = null
    }

    fun resize(width: Int, height: Int) {
        val w = width.coerceAtLeast(1)
        val h = height.coerceAtLeast(1)
        synchronized(lock) {
            if (w != surfaceWidth || h != surfaceHeight) {
                surfaceWidth = w
                surfaceHeight = h
                sizeChanged = true
                dirty = true
                lock.notifyAll()
            }
        }
    }

    fun updateGeometry(spheres: FloatArray, cylinders: FloatArray) {
        synchronized(lock) {
            pendingSpheres = spheres
            pendingSphereCount = spheres.size / 8
            pendingCylinders = cylinders
            pendingCylinderCount = cylinders.size / 12
            geometryDirty = true
            dirty = true
            lock.notifyAll()
        }
    }

    fun updateCamera(yaw: Float, pitch: Float, distance: Float) {
        synchronized(lock) {
            camYaw = yaw
            camPitch = pitch.coerceIn(-1.45f, 1.45f)
            camDistance = distance.coerceIn(0.25f, 6.0f)
            dirty = true
            lock.notifyAll()
        }
    }

    private fun runLoop() {
        if (!initEgl()) {
            Log.e(tag, "Failed to initialize EGL.")
            return
        }
        if (!initGl()) {
            Log.e(tag, "Failed to initialize GLES3 shaders/buffers.")
            releaseEgl()
            return
        }

        Matrix.setIdentityM(modelMatrix, 0)

        try {
            while (true) {
                var spheresToUpload: FloatArray? = null
                var newSphereCount = 0
                var cylindersToUpload: FloatArray? = null
                var newCylinderCount = 0
                var width: Int
                var height: Int
                var needResize: Boolean
                var yaw: Float
                var pitch: Float
                var distance: Float

                synchronized(lock) {
                    while (running && !dirty) {
                        lock.wait(100)
                    }
                    if (!running) break

                    width = surfaceWidth
                    height = surfaceHeight
                    needResize = sizeChanged
                    sizeChanged = false

                    if (geometryDirty) {
                        spheresToUpload = pendingSpheres
                        newSphereCount = pendingSphereCount
                        cylindersToUpload = pendingCylinders
                        newCylinderCount = pendingCylinderCount
                        geometryDirty = false
                    }

                    yaw = camYaw
                    pitch = camPitch
                    distance = camDistance
                    dirty = false
                }

                if (needResize) {
                    surfaceTexture.setDefaultBufferSize(width, height)
                }

                if (spheresToUpload != null) {
                    uploadSpheres(spheresToUpload!!, newSphereCount)
                }
                if (cylindersToUpload != null) {
                    uploadCylinders(cylindersToUpload!!, newCylinderCount)
                }

                drawFrame(width, height, yaw, pitch, distance)
                EGL14.eglSwapBuffers(eglDisplay, eglSurface)
            }
        } catch (e: InterruptedException) {
            // Normal shutdown.
        } finally {
            releaseGl()
            releaseEgl()
        }
    }

    private fun initEgl(): Boolean {
        eglDisplay = EGL14.eglGetDisplay(EGL14.EGL_DEFAULT_DISPLAY)
        if (eglDisplay == EGL14.EGL_NO_DISPLAY) return false

        val version = IntArray(2)
        if (!EGL14.eglInitialize(eglDisplay, version, 0, version, 1)) return false

        val eglOpenGlEs3Bit = 0x0040
        val configAttribs = intArrayOf(
            EGL14.EGL_RENDERABLE_TYPE, eglOpenGlEs3Bit,
            EGL14.EGL_SURFACE_TYPE, EGL14.EGL_WINDOW_BIT,
            EGL14.EGL_RED_SIZE, 8,
            EGL14.EGL_GREEN_SIZE, 8,
            EGL14.EGL_BLUE_SIZE, 8,
            EGL14.EGL_ALPHA_SIZE, 8,
            EGL14.EGL_DEPTH_SIZE, 16,
            EGL14.EGL_NONE,
        )
        val configs = arrayOfNulls<EGLConfig>(1)
        val numConfigs = IntArray(1)
        if (!EGL14.eglChooseConfig(eglDisplay, configAttribs, 0, configs, 0, 1, numConfigs, 0) ||
            numConfigs[0] <= 0 ||
            configs[0] == null
        ) {
            return false
        }
        val config = configs[0]!!

        val contextAttribs = intArrayOf(
            EGL14.EGL_CONTEXT_CLIENT_VERSION, 3,
            EGL14.EGL_NONE,
        )
        eglContext = EGL14.eglCreateContext(
            eglDisplay, config, EGL14.EGL_NO_CONTEXT, contextAttribs, 0
        )
        if (eglContext == EGL14.EGL_NO_CONTEXT) return false

        surfaceTexture.setDefaultBufferSize(surfaceWidth, surfaceHeight)
        surface = Surface(surfaceTexture)
        val surfaceAttribs = intArrayOf(EGL14.EGL_NONE)
        eglSurface = EGL14.eglCreateWindowSurface(
            eglDisplay, config, surface, surfaceAttribs, 0
        )
        if (eglSurface == EGL14.EGL_NO_SURFACE) return false

        return EGL14.eglMakeCurrent(eglDisplay, eglSurface, eglSurface, eglContext)
    }

    private fun releaseEgl() {
        if (eglDisplay != EGL14.EGL_NO_DISPLAY) {
            EGL14.eglMakeCurrent(
                eglDisplay,
                EGL14.EGL_NO_SURFACE,
                EGL14.EGL_NO_SURFACE,
                EGL14.EGL_NO_CONTEXT,
            )
            if (eglSurface != EGL14.EGL_NO_SURFACE) {
                EGL14.eglDestroySurface(eglDisplay, eglSurface)
                eglSurface = EGL14.EGL_NO_SURFACE
            }
            if (eglContext != EGL14.EGL_NO_CONTEXT) {
                EGL14.eglDestroyContext(eglDisplay, eglContext)
                eglContext = EGL14.EGL_NO_CONTEXT
            }
            EGL14.eglTerminate(eglDisplay)
            eglDisplay = EGL14.EGL_NO_DISPLAY
        }
        surface?.release()
        surface = null
    }

    private fun initGl(): Boolean {
        sphereProgram = createProgram(SPHERE_VERTEX_SHADER, FRAGMENT_SHADER)
        cylinderProgram = createProgram(CYLINDER_VERTEX_SHADER, FRAGMENT_SHADER)
        if (sphereProgram == 0 || cylinderProgram == 0) return false

        sphereUniformProj = GLES30.glGetUniformLocation(sphereProgram, "uProjectionMatrix")
        sphereUniformView = GLES30.glGetUniformLocation(sphereProgram, "uViewMatrix")
        sphereUniformModel = GLES30.glGetUniformLocation(sphereProgram, "uModelMatrix")
        sphereUniformLight = GLES30.glGetUniformLocation(sphereProgram, "uLightDir")

        cylinderUniformProj = GLES30.glGetUniformLocation(cylinderProgram, "uProjectionMatrix")
        cylinderUniformView = GLES30.glGetUniformLocation(cylinderProgram, "uViewMatrix")
        cylinderUniformModel = GLES30.glGetUniformLocation(cylinderProgram, "uModelMatrix")
        cylinderUniformLight = GLES30.glGetUniformLocation(cylinderProgram, "uLightDir")

        initSphereGeometry()
        initCylinderGeometry()

        GLES30.glEnable(GLES30.GL_DEPTH_TEST)
        GLES30.glEnable(GLES30.GL_BLEND)
        GLES30.glBlendFunc(GLES30.GL_SRC_ALPHA, GLES30.GL_ONE_MINUS_SRC_ALPHA)
        return true
    }

    private fun releaseGl() {
        if (sphereProgram != 0) GLES30.glDeleteProgram(sphereProgram)
        if (cylinderProgram != 0) GLES30.glDeleteProgram(cylinderProgram)
        if (sphereVao != 0) GLES30.glDeleteVertexArrays(1, intArrayOf(sphereVao), 0)
        if (cylinderVao != 0) GLES30.glDeleteVertexArrays(1, intArrayOf(cylinderVao), 0)
        if (sphereInstanceVbo != 0) GLES30.glDeleteBuffers(1, intArrayOf(sphereInstanceVbo), 0)
        if (cylinderInstanceVbo != 0) GLES30.glDeleteBuffers(1, intArrayOf(cylinderInstanceVbo), 0)
        sphereProgram = 0
        cylinderProgram = 0
        sphereVao = 0
        cylinderVao = 0
        sphereInstanceVbo = 0
        cylinderInstanceVbo = 0
    }

    private fun initSphereGeometry() {
        val vaoArr = IntArray(1)
        GLES30.glGenVertexArrays(1, vaoArr, 0)
        sphereVao = vaoArr[0]
        GLES30.glBindVertexArray(sphereVao)

        val rings = 10
        val sectors = 14
        val vertices = ArrayList<Float>((rings + 1) * (sectors + 1) * 6)
        val indices = ArrayList<Short>(rings * sectors * 6)

        for (r in 0..rings) {
            val phi = PI * r / rings
            val y = cos(phi).toFloat()
            val sinPhi = sin(phi).toFloat()
            for (s in 0..sectors) {
                val theta = 2.0 * PI * s / sectors
                val x = (sinPhi * cos(theta)).toFloat()
                val z = (sinPhi * sin(theta)).toFloat()
                // Position + Normal
                vertices.add(x); vertices.add(y); vertices.add(z)
                vertices.add(x); vertices.add(y); vertices.add(z)
            }
        }
        for (r in 0 until rings) {
            for (s in 0 until sectors) {
                val first = r * (sectors + 1) + s
                val second = first + sectors + 1
                indices.add(first.toShort())
                indices.add(second.toShort())
                indices.add((first + 1).toShort())
                indices.add(second.toShort())
                indices.add((second + 1).toShort())
                indices.add((first + 1).toShort())
            }
        }
        sphereIndexCount = indices.size

        val buffers = IntArray(3)
        GLES30.glGenBuffers(3, buffers, 0)
        val meshVbo = buffers[0]
        val ebo = buffers[1]
        sphereInstanceVbo = buffers[2]

        GLES30.glBindBuffer(GLES30.GL_ARRAY_BUFFER, meshVbo)
        val vBuf = toFloatBuffer(vertices.toFloatArray())
        GLES30.glBufferData(GLES30.GL_ARRAY_BUFFER, vBuf.capacity() * 4, vBuf, GLES30.GL_STATIC_DRAW)

        GLES30.glBindBuffer(GLES30.GL_ELEMENT_ARRAY_BUFFER, ebo)
        val iBuf = toShortBuffer(indices.toShortArray())
        GLES30.glBufferData(GLES30.GL_ELEMENT_ARRAY_BUFFER, iBuf.capacity() * 2, iBuf, GLES30.GL_STATIC_DRAW)

        GLES30.glEnableVertexAttribArray(0)
        GLES30.glVertexAttribPointer(0, 3, GLES30.GL_FLOAT, false, 24, 0)
        GLES30.glEnableVertexAttribArray(1)
        GLES30.glVertexAttribPointer(1, 3, GLES30.GL_FLOAT, false, 24, 12)

        GLES30.glBindBuffer(GLES30.GL_ARRAY_BUFFER, sphereInstanceVbo)
        GLES30.glEnableVertexAttribArray(2)
        GLES30.glVertexAttribPointer(2, 3, GLES30.GL_FLOAT, false, 32, 0)
        GLES30.glVertexAttribDivisor(2, 1)

        GLES30.glEnableVertexAttribArray(3)
        GLES30.glVertexAttribPointer(3, 1, GLES30.GL_FLOAT, false, 32, 12)
        GLES30.glVertexAttribDivisor(3, 1)

        GLES30.glEnableVertexAttribArray(4)
        GLES30.glVertexAttribPointer(4, 4, GLES30.GL_FLOAT, false, 32, 16)
        GLES30.glVertexAttribDivisor(4, 1)

        GLES30.glBindVertexArray(0)
    }

    private fun initCylinderGeometry() {
        val vaoArr = IntArray(1)
        GLES30.glGenVertexArrays(1, vaoArr, 0)
        cylinderVao = vaoArr[0]
        GLES30.glBindVertexArray(cylinderVao)

        val segments = 14
        val vertices = ArrayList<Float>((segments + 1) * 12)
        val indices = ArrayList<Short>(segments * 6)

        for (s in 0..segments) {
            val theta = 2.0 * PI * s / segments
            val x = cos(theta).toFloat()
            val y = sin(theta).toFloat()
            // Bottom (z=0)
            vertices.add(x); vertices.add(y); vertices.add(0.0f)
            vertices.add(x); vertices.add(y); vertices.add(0.0f)
            // Top (z=1)
            vertices.add(x); vertices.add(y); vertices.add(1.0f)
            vertices.add(x); vertices.add(y); vertices.add(0.0f)
        }
        for (s in 0 until segments) {
            val b0 = s * 2
            val t0 = b0 + 1
            val b1 = b0 + 2
            val t1 = b0 + 3
            indices.add(b0.toShort())
            indices.add(b1.toShort())
            indices.add(t0.toShort())
            indices.add(b1.toShort())
            indices.add(t1.toShort())
            indices.add(t0.toShort())
        }
        cylinderIndexCount = indices.size

        val buffers = IntArray(3)
        GLES30.glGenBuffers(3, buffers, 0)
        val meshVbo = buffers[0]
        val ebo = buffers[1]
        cylinderInstanceVbo = buffers[2]

        GLES30.glBindBuffer(GLES30.GL_ARRAY_BUFFER, meshVbo)
        val vBuf = toFloatBuffer(vertices.toFloatArray())
        GLES30.glBufferData(GLES30.GL_ARRAY_BUFFER, vBuf.capacity() * 4, vBuf, GLES30.GL_STATIC_DRAW)

        GLES30.glBindBuffer(GLES30.GL_ELEMENT_ARRAY_BUFFER, ebo)
        val iBuf = toShortBuffer(indices.toShortArray())
        GLES30.glBufferData(GLES30.GL_ELEMENT_ARRAY_BUFFER, iBuf.capacity() * 2, iBuf, GLES30.GL_STATIC_DRAW)

        GLES30.glEnableVertexAttribArray(0)
        GLES30.glVertexAttribPointer(0, 3, GLES30.GL_FLOAT, false, 24, 0)
        GLES30.glEnableVertexAttribArray(1)
        GLES30.glVertexAttribPointer(1, 3, GLES30.GL_FLOAT, false, 24, 12)

        // Cylinder stride: 12 floats = 48 bytes
        // [x1, y1, z1, x2, y2, z2, radius, r, g, b, a, 0.0]
        GLES30.glBindBuffer(GLES30.GL_ARRAY_BUFFER, cylinderInstanceVbo)
        GLES30.glEnableVertexAttribArray(2)
        GLES30.glVertexAttribPointer(2, 3, GLES30.GL_FLOAT, false, 48, 0)
        GLES30.glVertexAttribDivisor(2, 1)

        GLES30.glEnableVertexAttribArray(3)
        GLES30.glVertexAttribPointer(3, 3, GLES30.GL_FLOAT, false, 48, 12)
        GLES30.glVertexAttribDivisor(3, 1)

        GLES30.glEnableVertexAttribArray(4)
        GLES30.glVertexAttribPointer(4, 1, GLES30.GL_FLOAT, false, 48, 24)
        GLES30.glVertexAttribDivisor(4, 1)

        GLES30.glEnableVertexAttribArray(5)
        GLES30.glVertexAttribPointer(5, 4, GLES30.GL_FLOAT, false, 48, 28)
        GLES30.glVertexAttribDivisor(5, 1)

        GLES30.glBindVertexArray(0)
    }

    private fun uploadSpheres(data: FloatArray, count: Int) {
        sphereCount = count
        if (count == 0) return
        val buf = toFloatBuffer(data)
        GLES30.glBindBuffer(GLES30.GL_ARRAY_BUFFER, sphereInstanceVbo)
        if (data.size > sphereBufferCapacityFloats) {
            sphereBufferCapacityFloats = data.size
            GLES30.glBufferData(GLES30.GL_ARRAY_BUFFER, data.size * 4, buf, GLES30.GL_DYNAMIC_DRAW)
        } else {
            GLES30.glBufferSubData(GLES30.GL_ARRAY_BUFFER, 0, data.size * 4, buf)
        }
    }

    private fun uploadCylinders(data: FloatArray, count: Int) {
        cylinderCount = count
        if (count == 0) return
        val buf = toFloatBuffer(data)
        GLES30.glBindBuffer(GLES30.GL_ARRAY_BUFFER, cylinderInstanceVbo)
        if (data.size > cylinderBufferCapacityFloats) {
            cylinderBufferCapacityFloats = data.size
            GLES30.glBufferData(GLES30.GL_ARRAY_BUFFER, data.size * 4, buf, GLES30.GL_DYNAMIC_DRAW)
        } else {
            GLES30.glBufferSubData(GLES30.GL_ARRAY_BUFFER, 0, data.size * 4, buf)
        }
    }

    private fun drawFrame(width: Int, height: Int, yaw: Float, pitch: Float, distance: Float) {
        GLES30.glViewport(0, 0, width, height)
        GLES30.glClearColor(0.04f, 0.05f, 0.08f, 1.0f)
        GLES30.glClear(GLES30.GL_COLOR_BUFFER_BIT or GLES30.GL_DEPTH_BUFFER_BIT)

        val aspect = width.toFloat() / height.toFloat().coerceAtLeast(1f)
        Matrix.perspectiveM(projectionMatrix, 0, 50f, aspect, 0.05f, 20f)

        val cosPitch = cos(pitch.toDouble()).toFloat()
        val eyeX = distance * cosPitch * sin(yaw.toDouble()).toFloat()
        val eyeY = distance * sin(pitch.toDouble()).toFloat()
        val eyeZ = distance * cosPitch * cos(yaw.toDouble()).toFloat()
        Matrix.setLookAtM(
            viewMatrix, 0,
            eyeX, eyeY, eyeZ,
            0f, 0f, 0f,
            0f, 1f, 0f,
        )

        if (cylinderCount > 0) {
            GLES30.glUseProgram(cylinderProgram)
            GLES30.glUniformMatrix4fv(cylinderUniformProj, 1, false, projectionMatrix, 0)
            GLES30.glUniformMatrix4fv(cylinderUniformView, 1, false, viewMatrix, 0)
            GLES30.glUniformMatrix4fv(cylinderUniformModel, 1, false, modelMatrix, 0)
            GLES30.glUniform3f(cylinderUniformLight, 0.4f, 0.8f, 0.5f)
            GLES30.glBindVertexArray(cylinderVao)
            GLES30.glDrawElementsInstanced(
                GLES30.GL_TRIANGLES,
                cylinderIndexCount,
                GLES30.GL_UNSIGNED_SHORT,
                0,
                cylinderCount,
            )
        }

        if (sphereCount > 0) {
            GLES30.glUseProgram(sphereProgram)
            GLES30.glUniformMatrix4fv(sphereUniformProj, 1, false, projectionMatrix, 0)
            GLES30.glUniformMatrix4fv(sphereUniformView, 1, false, viewMatrix, 0)
            GLES30.glUniformMatrix4fv(sphereUniformModel, 1, false, modelMatrix, 0)
            GLES30.glUniform3f(sphereUniformLight, 0.4f, 0.8f, 0.5f)
            GLES30.glBindVertexArray(sphereVao)
            GLES30.glDrawElementsInstanced(
                GLES30.GL_TRIANGLES,
                sphereIndexCount,
                GLES30.GL_UNSIGNED_SHORT,
                0,
                sphereCount,
            )
        }

        GLES30.glBindVertexArray(0)
        GLES30.glUseProgram(0)
    }

    private fun createProgram(vertSrc: String, fragSrc: String): Int {
        val vs = compileShader(GLES30.GL_VERTEX_SHADER, vertSrc)
        if (vs == 0) return 0
        val fs = compileShader(GLES30.GL_FRAGMENT_SHADER, fragSrc)
        if (fs == 0) {
            GLES30.glDeleteShader(vs)
            return 0
        }
        val program = GLES30.glCreateProgram()
        GLES30.glAttachShader(program, vs)
        GLES30.glAttachShader(program, fs)
        GLES30.glLinkProgram(program)
        val linked = IntArray(1)
        GLES30.glGetProgramiv(program, GLES30.GL_LINK_STATUS, linked, 0)
        if (linked[0] == 0) {
            Log.e(tag, "Program link error: ${GLES30.glGetProgramInfoLog(program)}")
            GLES30.glDeleteProgram(program)
            return 0
        }
        GLES30.glDeleteShader(vs)
        GLES30.glDeleteShader(fs)
        return program
    }

    private fun compileShader(type: Int, src: String): Int {
        val shader = GLES30.glCreateShader(type)
        GLES30.glShaderSource(shader, src)
        GLES30.glCompileShader(shader)
        val compiled = IntArray(1)
        GLES30.glGetShaderiv(shader, GLES30.GL_COMPILE_STATUS, compiled, 0)
        if (compiled[0] == 0) {
            Log.e(tag, "Shader compile error: ${GLES30.glGetShaderInfoLog(shader)}")
            GLES30.glDeleteShader(shader)
            return 0
        }
        return shader
    }

    private fun toFloatBuffer(data: FloatArray): FloatBuffer {
        return ByteBuffer.allocateDirect(data.size * 4)
            .order(ByteOrder.nativeOrder())
            .asFloatBuffer()
            .apply {
                put(data)
                position(0)
            }
    }

    private fun toShortBuffer(data: ShortArray): ShortBuffer {
        return ByteBuffer.allocateDirect(data.size * 2)
            .order(ByteOrder.nativeOrder())
            .asShortBuffer()
            .apply {
                put(data)
                position(0)
            }
    }

    companion object {
        private const val FRAGMENT_SHADER = """#version 300 es
precision highp float;

in vec3 vNormal;
in vec4 vColor;
in vec3 vWorldPos;

uniform vec3 uLightDir;

out vec4 fragColor;

void main() {
  vec3 N = normalize(vNormal);
  vec3 L = normalize(uLightDir);
  vec3 V = normalize(-vWorldPos);
  vec3 H = normalize(L + V);

  float ambient = 0.38;
  float diff = max(dot(N, L), 0.0) * 0.62;
  float spec = pow(max(dot(N, H), 0.0), 32.0) * 0.35;

  vec3 rgb = vColor.rgb * (ambient + diff) + vec3(spec);
  fragColor = vec4(rgb, vColor.a);
}
"""

        private const val SPHERE_VERTEX_SHADER = """#version 300 es
precision highp float;

layout(location = 0) in vec3 aVertexPosition;
layout(location = 1) in vec3 aVertexNormal;

layout(location = 2) in vec3 aSpherePos;
layout(location = 3) in float aSphereRadius;
layout(location = 4) in vec4 aSphereColor;

uniform mat4 uProjectionMatrix;
uniform mat4 uViewMatrix;
uniform mat4 uModelMatrix;

out vec3 vNormal;
out vec4 vColor;
out vec3 vWorldPos;

void main() {
  vec3 localPos = aSpherePos + aVertexPosition * aSphereRadius;
  vec4 worldPos = uModelMatrix * vec4(localPos, 1.0);
  vWorldPos = worldPos.xyz;
  vNormal = normalize(mat3(uModelMatrix) * aVertexNormal);
  vColor = aSphereColor;
  gl_Position = uProjectionMatrix * uViewMatrix * worldPos;
}
"""

        private const val CYLINDER_VERTEX_SHADER = """#version 300 es
precision highp float;

layout(location = 0) in vec3 aVertexPosition;
layout(location = 1) in vec3 aVertexNormal;

layout(location = 2) in vec3 aP1;
layout(location = 3) in vec3 aP2;
layout(location = 4) in float aCylinderRadius;
layout(location = 5) in vec4 aCylinderColor;

uniform mat4 uProjectionMatrix;
uniform mat4 uViewMatrix;
uniform mat4 uModelMatrix;

out vec3 vNormal;
out vec4 vColor;
out vec3 vWorldPos;

void main() {
  vec3 dir = aP2 - aP1;
  float len = length(dir);
  if (len < 0.00001) {
    gl_Position = vec4(0.0);
    return;
  }
  vec3 zAxis = dir / len;
  vec3 up = abs(zAxis.y) < 0.999 ? vec3(0.0, 1.0, 0.0) : vec3(1.0, 0.0, 0.0);
  vec3 xAxis = normalize(cross(up, zAxis));
  vec3 yAxis = cross(zAxis, xAxis);

  vec3 localPos = aP1 + (xAxis * aVertexPosition.x + yAxis * aVertexPosition.y) * aCylinderRadius + zAxis * (aVertexPosition.z * len);
  vec3 localNormal = normalize(xAxis * aVertexNormal.x + yAxis * aVertexNormal.y);

  vec4 worldPos = uModelMatrix * vec4(localPos, 1.0);
  vWorldPos = worldPos.xyz;
  vNormal = normalize(mat3(uModelMatrix) * localNormal);
  vColor = aCylinderColor;
  gl_Position = uProjectionMatrix * uViewMatrix * worldPos;
}
"""
    }
}
