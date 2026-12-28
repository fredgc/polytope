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

#define XR_USE_PLATFORM_ANDROID
#define XR_USE_GRAPHICS_API_OPENGL_ES

#include <EGL/egl.h>
#include <GLES3/gl3.h>
#include <android/log.h>
#include <jni.h>
#include <openxr/openxr.h>
#include <openxr/openxr_platform.h>

#include <algorithm>
#include <atomic>
#include <cmath>
#include <cstring>
#include <mutex>
#include <string>
#include <thread>
#include <vector>

#define LOG_TAG "PolytopeOpenXR"
#define LOGI(...) __android_log_print(ANDROID_LOG_INFO, LOG_TAG, __VA_ARGS__)
#define LOGE(...) __android_log_print(ANDROID_LOG_ERROR, LOG_TAG, __VA_ARGS__)

namespace {

constexpr float kPi = 3.14159265358979323846f;

// Shared geometry buffers updated from Flutter/Kotlin via JNI.
std::mutex gGeomMutex;
std::vector<float> gPendingSpheres;
std::vector<float> gPendingCylinders;
bool gGeomDirty = true;

// Shared panel RGBA texture updated from Kotlin via JNI.
std::mutex gPanelMutex;
std::vector<uint8_t> gPendingPanelRgba;
int gPendingPanelW = 0;
int gPendingPanelH = 0;
bool gPanelDirty = false;

// Thread / lifecycle control.
std::atomic<bool> gRunning{false};
std::atomic<bool> gPreferOpaque{false};
std::thread gXrThread;
JavaVM* gJavaVm = nullptr;
jobject gActivityGlobal = nullptr;
jclass gBridgeClass = nullptr;
jmethodID gDispatchPointerId = nullptr;
jmethodID gDispatchActionId = nullptr;

// --- Math helpers (column-major OpenGL matrices) ---

void Mat4Identity(float out[16]) {
    std::memset(out, 0, sizeof(float) * 16);
    out[0] = out[5] = out[10] = out[15] = 1.0f;
}

// 3x3 column-major rotation helpers (no Euler angles, no gimbal lock).
void Mat3Identity(float r[9]) {
    r[0] = 1.f; r[3] = 0.f; r[6] = 0.f;
    r[1] = 0.f; r[4] = 1.f; r[7] = 0.f;
    r[2] = 0.f; r[5] = 0.f; r[8] = 1.f;
}

void Mat3Mul(float out[9], const float a[9], const float b[9]) {
    float t[9];
    for (int col = 0; col < 3; ++col) {
        for (int row = 0; row < 3; ++row) {
            t[col * 3 + row] =
                a[0 * 3 + row] * b[col * 3 + 0] +
                a[1 * 3 + row] * b[col * 3 + 1] +
                a[2 * 3 + row] * b[col * 3 + 2];
        }
    }
    std::memcpy(out, t, sizeof(t));
}

void Mat3RotateY(float out[9], float angleRad) {
    const float c = std::cos(angleRad), s = std::sin(angleRad);
    Mat3Identity(out);
    out[0] = c;  out[6] = s;
    out[2] = -s; out[8] = c;
}

void Mat3RotateX(float out[9], float angleRad) {
    const float c = std::cos(angleRad), s = std::sin(angleRad);
    Mat3Identity(out);
    out[4] = c;  out[7] = -s;
    out[5] = s;  out[8] = c;
}

void Mat3Orthonormalize(float r[9]) {
    // Column 0
    float l0 = std::sqrt(r[0]*r[0] + r[1]*r[1] + r[2]*r[2]);
    if (l0 > 1e-6f) { r[0]/=l0; r[1]/=l0; r[2]/=l0; }
    // Column 1 orthogonal to col 0
    float dot01 = r[0]*r[3] + r[1]*r[4] + r[2]*r[5];
    r[3] -= dot01 * r[0]; r[4] -= dot01 * r[1]; r[5] -= dot01 * r[2];
    float l1 = std::sqrt(r[3]*r[3] + r[4]*r[4] + r[5]*r[5]);
    if (l1 > 1e-6f) { r[3]/=l1; r[4]/=l1; r[5]/=l1; }
    // Column 2 = col 0 x col 1
    r[6] = r[1]*r[5] - r[2]*r[4];
    r[7] = r[2]*r[3] - r[0]*r[5];
    r[8] = r[0]*r[4] - r[1]*r[3];
}

void Mat4FromRotScaleTrans(float out[16], const float r[9], float scale,
                           float tx, float ty, float tz) {
    out[0] = r[0]*scale; out[4] = r[3]*scale; out[8]  = r[6]*scale; out[12] = tx;
    out[1] = r[1]*scale; out[5] = r[4]*scale; out[9]  = r[7]*scale; out[13] = ty;
    out[2] = r[2]*scale; out[6] = r[5]*scale; out[10] = r[8]*scale; out[14] = tz;
    out[3] = 0.f;        out[7] = 0.f;        out[11] = 0.f;        out[15] = 1.f;
}

void QuatForward(const XrQuaternionf& q, float& fx, float& fy, float& fz) {
    fx = -(2.0f * (q.x * q.z + q.w * q.y));
    fy = -(2.0f * (q.y * q.z - q.w * q.x));
    fz = -(1.0f - 2.0f * (q.x * q.x + q.y * q.y));
}

void Mat4ProjectionFromFov(float out[16], const XrFovf& fov, float nearZ, float farZ) {
    const float tanLeft = std::tan(fov.angleLeft);
    const float tanRight = std::tan(fov.angleRight);
    const float tanDown = std::tan(fov.angleDown);
    const float tanUp = std::tan(fov.angleUp);

    const float tanWidth = tanRight - tanLeft;
    const float tanHeight = tanUp - tanDown;

    std::memset(out, 0, sizeof(float) * 16);
    out[0] = 2.0f / tanWidth;
    out[5] = 2.0f / tanHeight;
    out[8] = (tanRight + tanLeft) / tanWidth;
    out[9] = (tanUp + tanDown) / tanHeight;
    out[10] = -(farZ + nearZ) / (farZ - nearZ);
    out[11] = -1.0f;
    out[14] = -(2.0f * farZ * nearZ) / (farZ - nearZ);
}

// Builds view matrix = inverse(pose) from OpenXR pose (position + quaternion).
void Mat4ViewFromPose(float out[16], const XrPosef& pose) {
    const float x = pose.orientation.x;
    const float y = pose.orientation.y;
    const float z = pose.orientation.z;
    const float w = pose.orientation.w;

    const float xx = x * x, yy = y * y, zz = z * z;
    const float xy = x * y, xz = x * z, yz = y * z;
    const float wx = w * x, wy = w * y, wz = w * z;

    // Rotation matrix R (columns are basis vectors of pose in world space).
    // Transpose R^T is the inverse rotation.
    const float r00 = 1.0f - 2.0f * (yy + zz);
    const float r01 = 2.0f * (xy - wz);
    const float r02 = 2.0f * (xz + wy);

    const float r10 = 2.0f * (xy + wz);
    const float r11 = 1.0f - 2.0f * (xx + zz);
    const float r12 = 2.0f * (yz - wx);

    const float r20 = 2.0f * (xz - wy);
    const float r21 = 2.0f * (yz + wx);
    const float r22 = 1.0f - 2.0f * (xx + yy);

    const float px = pose.position.x;
    const float py = pose.position.y;
    const float pz = pose.position.z;

    // Column-major R^T (row 0 of R^T is col 0 of R = (r00, r10, r20)).
    out[0] = r00; out[4] = r10; out[8]  = r20; out[12] = -(r00 * px + r10 * py + r20 * pz);
    out[1] = r01; out[5] = r11; out[9]  = r21; out[13] = -(r01 * px + r11 * py + r21 * pz);
    out[2] = r02; out[6] = r12; out[10] = r22; out[14] = -(r02 * px + r12 * py + r22 * pz);
    out[3] = 0.f; out[7] = 0.f; out[11] = 0.f; out[15] = 1.0f;
}

// --- GLSL ES 3.0 Shaders (matching lib/webxr_renderer.dart) ---

const char* kFragmentShader = R"(#version 300 es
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
  // Output premultiplied alpha for OpenXR ALPHA_BLEND composition.
  fragColor = vec4(rgb * vColor.a, vColor.a);
}
)";

const char* kSphereVertexShader = R"(#version 300 es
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
)";

const char* kCylinderVertexShader = R"(#version 300 es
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
)";

const char* kPanelVertexShader = R"(#version 300 es
precision highp float;

layout(location = 0) in vec2 aPos;
layout(location = 1) in vec2 aUv;

uniform mat4 uProjectionMatrix;
uniform mat4 uViewMatrix;
uniform mat4 uModelMatrix;

out vec2 vUv;

void main() {
  vUv = aUv;
  gl_Position = uProjectionMatrix * uViewMatrix * uModelMatrix * vec4(aPos, 0.0, 1.0);
}
)";

const char* kPanelFragmentShader = R"(#version 300 es
precision highp float;

in vec2 vUv;
uniform sampler2D uTexture;

out vec4 fragColor;

void main() {
  vec4 c = texture(uTexture, vUv);
  // Premultiplied alpha for OpenXR ALPHA_BLEND composition.
  fragColor = vec4(c.rgb * c.a, c.a);
}
)";

GLuint CompileShader(GLenum type, const char* src) {
    GLuint s = glCreateShader(type);
    glShaderSource(s, 1, &src, nullptr);
    glCompileShader(s);
    GLint ok = 0;
    glGetShaderiv(s, GL_COMPILE_STATUS, &ok);
    if (!ok) {
        char log[1024];
        glGetShaderInfoLog(s, sizeof(log), nullptr, log);
        LOGE("Shader compile error: %s", log);
        glDeleteShader(s);
        return 0;
    }
    return s;
}

GLuint CreateProgram(const char* vertSrc, const char* fragSrc) {
    GLuint vs = CompileShader(GL_VERTEX_SHADER, vertSrc);
    if (!vs) return 0;
    GLuint fs = CompileShader(GL_FRAGMENT_SHADER, fragSrc);
    if (!fs) {
        glDeleteShader(vs);
        return 0;
    }
    GLuint p = glCreateProgram();
    glAttachShader(p, vs);
    glAttachShader(p, fs);
    glLinkProgram(p);
    GLint ok = 0;
    glGetProgramiv(p, GL_LINK_STATUS, &ok);
    if (!ok) {
        char log[1024];
        glGetProgramInfoLog(p, sizeof(log), nullptr, log);
        LOGE("Program link error: %s", log);
        glDeleteProgram(p);
        p = 0;
    }
    glDeleteShader(vs);
    glDeleteShader(fs);
    return p;
}

struct GlRenderer {
    GLuint sphereProgram = 0;
    GLuint cylinderProgram = 0;
    GLuint panelProgram = 0;
    GLuint panelVao = 0;
    GLuint panelVbo = 0;
    GLuint panelTex = 0;
    bool hasPanelTex = false;
    GLuint sphereVao = 0;
    GLuint sphereInstanceVbo = 0;
    GLuint cylinderVao = 0;
    GLuint cylinderInstanceVbo = 0;
    GLuint raySphereVao = 0;
    GLuint raySphereInstanceVbo = 0;
    GLuint rayCylinderVao = 0;
    GLuint rayCylinderInstanceVbo = 0;
    GLuint sphereMeshVbo = 0, sphereEbo = 0;
    GLuint cylinderMeshVbo = 0, cylinderEbo = 0;
    GLuint fbo = 0;
    GLsizei sphereIndexCount = 0;
    GLsizei cylinderIndexCount = 0;
    size_t sphereCapFloats = 0;
    size_t cylinderCapFloats = 0;
    GLsizei sphereCount = 0;
    GLsizei cylinderCount = 0;
    GLsizei raySphereCount = 0;
    GLsizei rayCylinderCount = 0;

    GLint spProj = -1, spView = -1, spModel = -1, spLight = -1;
    GLint cyProj = -1, cyView = -1, cyModel = -1, cyLight = -1;
    GLint pnProj = -1, pnView = -1, pnModel = -1, pnTex = -1;

    bool Init() {
        sphereProgram = CreateProgram(kSphereVertexShader, kFragmentShader);
        cylinderProgram = CreateProgram(kCylinderVertexShader, kFragmentShader);
        panelProgram = CreateProgram(kPanelVertexShader, kPanelFragmentShader);
        if (!sphereProgram || !cylinderProgram || !panelProgram) return false;

        spProj = glGetUniformLocation(sphereProgram, "uProjectionMatrix");
        spView = glGetUniformLocation(sphereProgram, "uViewMatrix");
        spModel = glGetUniformLocation(sphereProgram, "uModelMatrix");
        spLight = glGetUniformLocation(sphereProgram, "uLightDir");

        cyProj = glGetUniformLocation(cylinderProgram, "uProjectionMatrix");
        cyView = glGetUniformLocation(cylinderProgram, "uViewMatrix");
        cyModel = glGetUniformLocation(cylinderProgram, "uModelMatrix");
        cyLight = glGetUniformLocation(cylinderProgram, "uLightDir");

        pnProj = glGetUniformLocation(panelProgram, "uProjectionMatrix");
        pnView = glGetUniformLocation(panelProgram, "uViewMatrix");
        pnModel = glGetUniformLocation(panelProgram, "uModelMatrix");
        pnTex = glGetUniformLocation(panelProgram, "uTexture");

        glGenFramebuffers(1, &fbo);
        InitSphere();
        InitCylinder();
        InitPanel();
        return true;
    }

    void InitPanel() {
        // Unit quad centered at origin, UV (0,0) at top-left to match Android Bitmap.
        const float quadData[] = {
            // x,     y,     u,    v
            -0.5f, -0.5f,  0.0f, 1.0f,
             0.5f, -0.5f,  1.0f, 1.0f,
            -0.5f,  0.5f,  0.0f, 0.0f,
             0.5f,  0.5f,  1.0f, 0.0f,
        };
        glGenVertexArrays(1, &panelVao);
        glGenBuffers(1, &panelVbo);
        glBindVertexArray(panelVao);
        glBindBuffer(GL_ARRAY_BUFFER, panelVbo);
        glBufferData(GL_ARRAY_BUFFER, sizeof(quadData), quadData, GL_STATIC_DRAW);
        glEnableVertexAttribArray(0);
        glVertexAttribPointer(0, 2, GL_FLOAT, GL_FALSE, 16, reinterpret_cast<void*>(0));
        glEnableVertexAttribArray(1);
        glVertexAttribPointer(1, 2, GL_FLOAT, GL_FALSE, 16, reinterpret_cast<void*>(8));
        glBindVertexArray(0);

        glGenTextures(1, &panelTex);
        glBindTexture(GL_TEXTURE_2D, panelTex);
        glTexParameteri(GL_TEXTURE_2D, GL_TEXTURE_MIN_FILTER, GL_LINEAR);
        glTexParameteri(GL_TEXTURE_2D, GL_TEXTURE_MAG_FILTER, GL_LINEAR);
        glTexParameteri(GL_TEXTURE_2D, GL_TEXTURE_WRAP_S, GL_CLAMP_TO_EDGE);
        glTexParameteri(GL_TEXTURE_2D, GL_TEXTURE_WRAP_T, GL_CLAMP_TO_EDGE);
        glBindTexture(GL_TEXTURE_2D, 0);
    }

    void UploadPanelIfDirty() {
        std::vector<uint8_t> rgba;
        int w = 0, h = 0;
        {
            std::lock_guard<std::mutex> lock(gPanelMutex);
            if (!gPanelDirty) return;
            rgba = gPendingPanelRgba;
            w = gPendingPanelW;
            h = gPendingPanelH;
            gPanelDirty = false;
        }
        if (w > 0 && h > 0 && rgba.size() == static_cast<size_t>(w * h * 4)) {
            glBindTexture(GL_TEXTURE_2D, panelTex);
            glTexImage2D(GL_TEXTURE_2D, 0, GL_RGBA, w, h, 0, GL_RGBA, GL_UNSIGNED_BYTE, rgba.data());
            glBindTexture(GL_TEXTURE_2D, 0);
            hasPanelTex = true;
        }
    }

    void InitSphere() {
        glGenVertexArrays(1, &sphereVao);
        glBindVertexArray(sphereVao);
        const int rings = 10, sectors = 14;
        std::vector<float> verts;
        std::vector<uint16_t> idx;
        for (int r = 0; r <= rings; ++r) {
            float phi = kPi * r / rings;
            float y = std::cos(phi);
            float sinPhi = std::sin(phi);
            for (int s = 0; s <= sectors; ++s) {
                float theta = 2.0f * kPi * s / sectors;
                float x = sinPhi * std::cos(theta);
                float z = sinPhi * std::sin(theta);
                verts.push_back(x); verts.push_back(y); verts.push_back(z);
                verts.push_back(x); verts.push_back(y); verts.push_back(z);
            }
        }
        for (int r = 0; r < rings; ++r) {
            for (int s = 0; s < sectors; ++s) {
                uint16_t a = r * (sectors + 1) + s;
                uint16_t b = a + sectors + 1;
                idx.push_back(a); idx.push_back(b); idx.push_back(a + 1);
                idx.push_back(b); idx.push_back(b + 1); idx.push_back(a + 1);
            }
        }
        sphereIndexCount = static_cast<GLsizei>(idx.size());

        GLuint bufs[3];
        glGenBuffers(3, bufs);
        sphereMeshVbo = bufs[0];
        sphereEbo = bufs[1];
        sphereInstanceVbo = bufs[2];

        glBindBuffer(GL_ARRAY_BUFFER, bufs[0]);
        glBufferData(GL_ARRAY_BUFFER, verts.size() * sizeof(float), verts.data(), GL_STATIC_DRAW);
        glBindBuffer(GL_ELEMENT_ARRAY_BUFFER, bufs[1]);
        glBufferData(GL_ELEMENT_ARRAY_BUFFER, idx.size() * sizeof(uint16_t), idx.data(), GL_STATIC_DRAW);

        glEnableVertexAttribArray(0);
        glVertexAttribPointer(0, 3, GL_FLOAT, GL_FALSE, 24, reinterpret_cast<void*>(0));
        glEnableVertexAttribArray(1);
        glVertexAttribPointer(1, 3, GL_FLOAT, GL_FALSE, 24, reinterpret_cast<void*>(12));

        glBindBuffer(GL_ARRAY_BUFFER, sphereInstanceVbo);
        glEnableVertexAttribArray(2);
        glVertexAttribPointer(2, 3, GL_FLOAT, GL_FALSE, 32, reinterpret_cast<void*>(0));
        glVertexAttribDivisor(2, 1);
        glEnableVertexAttribArray(3);
        glVertexAttribPointer(3, 1, GL_FLOAT, GL_FALSE, 32, reinterpret_cast<void*>(12));
        glVertexAttribDivisor(3, 1);
        glEnableVertexAttribArray(4);
        glVertexAttribPointer(4, 4, GL_FLOAT, GL_FALSE, 32, reinterpret_cast<void*>(16));
        glVertexAttribDivisor(4, 1);

        // Separate VAO/VBO for pointer cursor dots in world space.
        glGenVertexArrays(1, &raySphereVao);
        glGenBuffers(1, &raySphereInstanceVbo);
        glBindVertexArray(raySphereVao);
        glBindBuffer(GL_ARRAY_BUFFER, sphereMeshVbo);
        glBindBuffer(GL_ELEMENT_ARRAY_BUFFER, sphereEbo);
        glEnableVertexAttribArray(0);
        glVertexAttribPointer(0, 3, GL_FLOAT, GL_FALSE, 24, reinterpret_cast<void*>(0));
        glEnableVertexAttribArray(1);
        glVertexAttribPointer(1, 3, GL_FLOAT, GL_FALSE, 24, reinterpret_cast<void*>(12));
        glBindBuffer(GL_ARRAY_BUFFER, raySphereInstanceVbo);
        glEnableVertexAttribArray(2);
        glVertexAttribPointer(2, 3, GL_FLOAT, GL_FALSE, 32, reinterpret_cast<void*>(0));
        glVertexAttribDivisor(2, 1);
        glEnableVertexAttribArray(3);
        glVertexAttribPointer(3, 1, GL_FLOAT, GL_FALSE, 32, reinterpret_cast<void*>(12));
        glVertexAttribDivisor(3, 1);
        glEnableVertexAttribArray(4);
        glVertexAttribPointer(4, 4, GL_FLOAT, GL_FALSE, 32, reinterpret_cast<void*>(16));
        glVertexAttribDivisor(4, 1);

        glBindVertexArray(0);
    }

    void InitCylinder() {
        glGenVertexArrays(1, &cylinderVao);
        glBindVertexArray(cylinderVao);
        const int segments = 14;
        std::vector<float> verts;
        std::vector<uint16_t> idx;
        for (int s = 0; s <= segments; ++s) {
            float theta = 2.0f * kPi * s / segments;
            float x = std::cos(theta);
            float y = std::sin(theta);
            verts.push_back(x); verts.push_back(y); verts.push_back(0.0f);
            verts.push_back(x); verts.push_back(y); verts.push_back(0.0f);
            verts.push_back(x); verts.push_back(y); verts.push_back(1.0f);
            verts.push_back(x); verts.push_back(y); verts.push_back(0.0f);
        }
        for (int s = 0; s < segments; ++s) {
            uint16_t b0 = s * 2, t0 = b0 + 1, b1 = b0 + 2, t1 = b0 + 3;
            idx.push_back(b0); idx.push_back(b1); idx.push_back(t0);
            idx.push_back(b1); idx.push_back(t1); idx.push_back(t0);
        }
        cylinderIndexCount = static_cast<GLsizei>(idx.size());

        GLuint bufs[3];
        glGenBuffers(3, bufs);
        cylinderMeshVbo = bufs[0];
        cylinderEbo = bufs[1];
        cylinderInstanceVbo = bufs[2];

        glBindBuffer(GL_ARRAY_BUFFER, bufs[0]);
        glBufferData(GL_ARRAY_BUFFER, verts.size() * sizeof(float), verts.data(), GL_STATIC_DRAW);
        glBindBuffer(GL_ELEMENT_ARRAY_BUFFER, bufs[1]);
        glBufferData(GL_ELEMENT_ARRAY_BUFFER, idx.size() * sizeof(uint16_t), idx.data(), GL_STATIC_DRAW);

        glEnableVertexAttribArray(0);
        glVertexAttribPointer(0, 3, GL_FLOAT, GL_FALSE, 24, reinterpret_cast<void*>(0));
        glEnableVertexAttribArray(1);
        glVertexAttribPointer(1, 3, GL_FLOAT, GL_FALSE, 24, reinterpret_cast<void*>(12));

        glBindBuffer(GL_ARRAY_BUFFER, cylinderInstanceVbo);
        glEnableVertexAttribArray(2);
        glVertexAttribPointer(2, 3, GL_FLOAT, GL_FALSE, 48, reinterpret_cast<void*>(0));
        glVertexAttribDivisor(2, 1);
        glEnableVertexAttribArray(3);
        glVertexAttribPointer(3, 3, GL_FLOAT, GL_FALSE, 48, reinterpret_cast<void*>(12));
        glVertexAttribDivisor(3, 1);
        glEnableVertexAttribArray(4);
        glVertexAttribPointer(4, 1, GL_FLOAT, GL_FALSE, 48, reinterpret_cast<void*>(24));
        glVertexAttribDivisor(4, 1);
        glEnableVertexAttribArray(5);
        glVertexAttribPointer(5, 4, GL_FLOAT, GL_FALSE, 48, reinterpret_cast<void*>(28));
        glVertexAttribDivisor(5, 1);

        // Separate VAO/VBO for pointer rays in world space.
        glGenVertexArrays(1, &rayCylinderVao);
        glGenBuffers(1, &rayCylinderInstanceVbo);
        glBindVertexArray(rayCylinderVao);
        glBindBuffer(GL_ARRAY_BUFFER, cylinderMeshVbo);
        glBindBuffer(GL_ELEMENT_ARRAY_BUFFER, cylinderEbo);
        glEnableVertexAttribArray(0);
        glVertexAttribPointer(0, 3, GL_FLOAT, GL_FALSE, 24, reinterpret_cast<void*>(0));
        glEnableVertexAttribArray(1);
        glVertexAttribPointer(1, 3, GL_FLOAT, GL_FALSE, 24, reinterpret_cast<void*>(12));
        glBindBuffer(GL_ARRAY_BUFFER, rayCylinderInstanceVbo);
        glEnableVertexAttribArray(2);
        glVertexAttribPointer(2, 3, GL_FLOAT, GL_FALSE, 48, reinterpret_cast<void*>(0));
        glVertexAttribDivisor(2, 1);
        glEnableVertexAttribArray(3);
        glVertexAttribPointer(3, 3, GL_FLOAT, GL_FALSE, 48, reinterpret_cast<void*>(12));
        glVertexAttribDivisor(3, 1);
        glEnableVertexAttribArray(4);
        glVertexAttribPointer(4, 1, GL_FLOAT, GL_FALSE, 48, reinterpret_cast<void*>(24));
        glVertexAttribDivisor(4, 1);
        glEnableVertexAttribArray(5);
        glVertexAttribPointer(5, 4, GL_FLOAT, GL_FALSE, 48, reinterpret_cast<void*>(28));
        glVertexAttribDivisor(5, 1);

        glBindVertexArray(0);
    }

    void UploadIfDirty() {
        std::vector<float> spheres;
        std::vector<float> cylinders;
        {
            std::lock_guard<std::mutex> lock(gGeomMutex);
            if (!gGeomDirty) return;
            spheres = gPendingSpheres;
            cylinders = gPendingCylinders;
            gGeomDirty = false;
        }
        GLsizei newSphereCount = static_cast<GLsizei>(spheres.size() / 8);
        if (newSphereCount != sphereCount && newSphereCount > 0) {
            LOGI("Upload spheres count=%d (first r=%.4f)", newSphereCount, spheres[3]);
        }
        sphereCount = newSphereCount;
        if (sphereCount > 0) {
            glBindBuffer(GL_ARRAY_BUFFER, sphereInstanceVbo);
            if (spheres.size() > sphereCapFloats) {
                sphereCapFloats = spheres.size();
                glBufferData(GL_ARRAY_BUFFER, spheres.size() * sizeof(float), spheres.data(), GL_DYNAMIC_DRAW);
            } else {
                glBufferSubData(GL_ARRAY_BUFFER, 0, spheres.size() * sizeof(float), spheres.data());
            }
        }
        GLsizei newCylCount = static_cast<GLsizei>(cylinders.size() / 12);
        if (newCylCount != cylinderCount && newCylCount > 0) {
            LOGI("Upload cyls count=%d (first r=%.4f)", newCylCount, cylinders[6]);
        }
        cylinderCount = newCylCount;
        if (cylinderCount > 0) {
            glBindBuffer(GL_ARRAY_BUFFER, cylinderInstanceVbo);
            if (cylinders.size() > cylinderCapFloats) {
                cylinderCapFloats = cylinders.size();
                glBufferData(GL_ARRAY_BUFFER, cylinders.size() * sizeof(float), cylinders.data(), GL_DYNAMIC_DRAW);
            } else {
                glBufferSubData(GL_ARRAY_BUFFER, 0, cylinders.size() * sizeof(float), cylinders.data());
            }
        }
    }

    void UploadWorldRays(const std::vector<float>& raySpheres,
                         const std::vector<float>& rayCyls) {
        raySphereCount = static_cast<GLsizei>(raySpheres.size() / 8);
        if (raySphereCount > 0) {
            glBindBuffer(GL_ARRAY_BUFFER, raySphereInstanceVbo);
            glBufferData(GL_ARRAY_BUFFER, raySpheres.size() * sizeof(float),
                         raySpheres.data(), GL_DYNAMIC_DRAW);
        }
        rayCylinderCount = static_cast<GLsizei>(rayCyls.size() / 12);
        if (rayCylinderCount > 0) {
            glBindBuffer(GL_ARRAY_BUFFER, rayCylinderInstanceVbo);
            glBufferData(GL_ARRAY_BUFFER, rayCyls.size() * sizeof(float),
                         rayCyls.data(), GL_DYNAMIC_DRAW);
        }
    }

    void RenderEye(GLuint colorTex, GLuint depthTex, int w, int h,
                   const float proj[16], const float view[16], const float model[16],
                   const float panelModel[16], bool alphaBlend, bool logDiag) {
        glBindFramebuffer(GL_FRAMEBUFFER, fbo);
        glFramebufferTexture2D(GL_FRAMEBUFFER, GL_COLOR_ATTACHMENT0, GL_TEXTURE_2D, colorTex, 0);
        glFramebufferTexture2D(GL_FRAMEBUFFER, GL_DEPTH_ATTACHMENT, GL_TEXTURE_2D, depthTex, 0);

        if (logDiag) {
            GLenum fbStatus = glCheckFramebufferStatus(GL_FRAMEBUFFER);
            LOGI("RenderEye diag: %dx%d colorTex=%u depthTex=%u fbStatus=0x%x spheres=%d cyls=%d alpha=%d",
                 w, h, colorTex, depthTex, fbStatus, sphereCount, cylinderCount, alphaBlend ? 1 : 0);
        }

        glViewport(0, 0, w, h);
        glEnable(GL_DEPTH_TEST);
        glEnable(GL_BLEND);
        glBlendFunc(GL_SRC_ALPHA, GL_ONE_MINUS_SRC_ALPHA);

        if (alphaBlend) {
            glClearColor(0.0f, 0.0f, 0.0f, 0.0f);
        } else {
            glClearColor(0.05f, 0.05f, 0.14f, 1.0f);
        }
        glClear(GL_COLOR_BUFFER_BIT | GL_DEPTH_BUFFER_BIT);

        if (cylinderCount > 0) {
            glUseProgram(cylinderProgram);
            glUniformMatrix4fv(cyProj, 1, GL_FALSE, proj);
            glUniformMatrix4fv(cyView, 1, GL_FALSE, view);
            glUniformMatrix4fv(cyModel, 1, GL_FALSE, model);
            glUniform3f(cyLight, 0.4f, 0.8f, 0.5f);
            glBindVertexArray(cylinderVao);
            glDrawElementsInstanced(GL_TRIANGLES, cylinderIndexCount, GL_UNSIGNED_SHORT, nullptr, cylinderCount);
        }
        if (sphereCount > 0) {
            glUseProgram(sphereProgram);
            glUniformMatrix4fv(spProj, 1, GL_FALSE, proj);
            glUniformMatrix4fv(spView, 1, GL_FALSE, view);
            glUniformMatrix4fv(spModel, 1, GL_FALSE, model);
            glUniform3f(spLight, 0.4f, 0.8f, 0.5f);
            glBindVertexArray(sphereVao);
            glDrawElementsInstanced(GL_TRIANGLES, sphereIndexCount, GL_UNSIGNED_SHORT, nullptr, sphereCount);
        }

        // Draw floating control panel quad.
        if (hasPanelTex) {
            glUseProgram(panelProgram);
            glUniformMatrix4fv(pnProj, 1, GL_FALSE, proj);
            glUniformMatrix4fv(pnView, 1, GL_FALSE, view);
            glUniformMatrix4fv(pnModel, 1, GL_FALSE, panelModel);
            glActiveTexture(GL_TEXTURE0);
            glBindTexture(GL_TEXTURE_2D, panelTex);
            glUniform1i(pnTex, 0);
            glBindVertexArray(panelVao);
            glDrawArrays(GL_TRIANGLE_STRIP, 0, 4);
            glBindTexture(GL_TEXTURE_2D, 0);
        }

        // Draw hand/controller pointer rays and cursor dots in world space.
        float identity[16];
        Mat4Identity(identity);
        if (rayCylinderCount > 0) {
            glUseProgram(cylinderProgram);
            glUniformMatrix4fv(cyProj, 1, GL_FALSE, proj);
            glUniformMatrix4fv(cyView, 1, GL_FALSE, view);
            glUniformMatrix4fv(cyModel, 1, GL_FALSE, identity);
            glUniform3f(cyLight, 0.4f, 0.8f, 0.5f);
            glBindVertexArray(rayCylinderVao);
            glDrawElementsInstanced(GL_TRIANGLES, cylinderIndexCount, GL_UNSIGNED_SHORT, nullptr, rayCylinderCount);
        }
        if (raySphereCount > 0) {
            glUseProgram(sphereProgram);
            glUniformMatrix4fv(spProj, 1, GL_FALSE, proj);
            glUniformMatrix4fv(spView, 1, GL_FALSE, view);
            glUniformMatrix4fv(spModel, 1, GL_FALSE, identity);
            glUniform3f(spLight, 0.4f, 0.8f, 0.5f);
            glBindVertexArray(raySphereVao);
            glDrawElementsInstanced(GL_TRIANGLES, sphereIndexCount, GL_UNSIGNED_SHORT, nullptr, raySphereCount);
        }

        if (logDiag) {
            LOGI("RenderEye glGetError=0x%x", glGetError());
        }

        glBindVertexArray(0);
        glUseProgram(0);
        glBindFramebuffer(GL_FRAMEBUFFER, 0);
        glFinish();
    }

    void Destroy() {
        if (fbo) glDeleteFramebuffers(1, &fbo);
        if (panelProgram) glDeleteProgram(panelProgram);
        if (panelVao) glDeleteVertexArrays(1, &panelVao);
        if (panelVbo) glDeleteBuffers(1, &panelVbo);
        if (panelTex) glDeleteTextures(1, &panelTex);
        if (sphereProgram) glDeleteProgram(sphereProgram);
        if (cylinderProgram) glDeleteProgram(cylinderProgram);
        if (sphereVao) glDeleteVertexArrays(1, &sphereVao);
        if (cylinderVao) glDeleteVertexArrays(1, &cylinderVao);
        if (raySphereVao) glDeleteVertexArrays(1, &raySphereVao);
        if (rayCylinderVao) glDeleteVertexArrays(1, &rayCylinderVao);
        if (sphereInstanceVbo) glDeleteBuffers(1, &sphereInstanceVbo);
        if (cylinderInstanceVbo) glDeleteBuffers(1, &cylinderInstanceVbo);
        if (raySphereInstanceVbo) glDeleteBuffers(1, &raySphereInstanceVbo);
        if (rayCylinderInstanceVbo) glDeleteBuffers(1, &rayCylinderInstanceVbo);
        if (sphereMeshVbo) glDeleteBuffers(1, &sphereMeshVbo);
        if (sphereEbo) glDeleteBuffers(1, &sphereEbo);
        if (cylinderMeshVbo) glDeleteBuffers(1, &cylinderMeshVbo);
        if (cylinderEbo) glDeleteBuffers(1, &cylinderEbo);
    }
};

struct SwapchainInfo {
    XrSwapchain handle = XR_NULL_HANDLE;
    int32_t width = 0;
    int32_t height = 0;
    std::vector<XrSwapchainImageOpenGLESKHR> images;
    GLuint depthTex = 0;
};

int DispatchPointerToKotlin(JNIEnv* env, float u, float v, bool pressed, bool held) {
    if (!env || !gBridgeClass || !gDispatchPointerId) return 0;
    jint r = env->CallStaticIntMethod(
        gBridgeClass, gDispatchPointerId, u, v,
        pressed ? JNI_TRUE : JNI_FALSE, held ? JNI_TRUE : JNI_FALSE);
    if (env->ExceptionCheck()) {
        env->ExceptionClear();
        return 0;
    }
    return static_cast<int>(r);
}

void DispatchActionToKotlin(JNIEnv* env, const char* action) {
    if (!env || !gBridgeClass || !gDispatchActionId || !action) return;
    jstring jAction = env->NewStringUTF(action);
    env->CallStaticVoidMethod(gBridgeClass, gDispatchActionId, jAction);
    env->DeleteLocalRef(jAction);
}

// Builds column-major T * Ry(yawRad) * Rx(-tiltRad) * S(width, height, 1).
void Mat4PanelModel(float out[16], float cx, float cy, float cz,
                    float width, float height, float yawRad, float tiltRad) {
    const float cyaw = std::cos(yawRad), syaw = std::sin(yawRad);
    const float ct = std::cos(tiltRad), st = std::sin(tiltRad);
    // R = Ry(yaw) * Rx(-tilt):
    //   col0 (right)  = ( cyaw,       0,   -syaw)
    //   col1 (up)     = (-syaw*st,   ct,   -cyaw*st)
    //   col2 (normal) = ( syaw*ct,   st,    cyaw*ct)
    std::memset(out, 0, sizeof(float) * 16);
    out[0] = cyaw * width;
    out[1] = 0.0f;
    out[2] = -syaw * width;

    out[4] = -syaw * st * height;
    out[5] = ct * height;
    out[6] = -cyaw * st * height;

    out[8] = syaw * ct;
    out[9] = st;
    out[10] = cyaw * ct;

    out[12] = cx;
    out[13] = cy;
    out[14] = cz;
    out[15] = 1.0f;
}

// Ray-panel intersection against yawed & tilted quad centered at (cx,cy,cz).
// Returns true if ray hits the quad, writing normalized (outU, outV), hitT, hitPos.
bool HitTestPanel(float ox, float oy, float oz, float dx, float dy, float dz,
                  float cx, float cy, float cz, float width, float height,
                  float yawRad, float tiltRad, float& outU, float& outV,
                  float& hitT, float hitPos[3]) {
    const float cyaw = std::cos(yawRad), syaw = std::sin(yawRad);
    const float ct = std::cos(tiltRad), st = std::sin(tiltRad);

    const float rx = cyaw,      ry = 0.0f,  rz = -syaw;
    const float ux = -syaw*st,  uy = ct,    uz = -cyaw*st;
    const float nx = syaw*ct,   ny = st,    nz = cyaw*ct;

    const float denom = dx * nx + dy * ny + dz * nz;
    if (std::fabs(denom) < 1e-4f) return false;
    const float t = ((cx - ox) * nx + (cy - oy) * ny + (cz - oz) * nz) / denom;
    if (t <= 0.05f || t > 3.5f) return false;

    const float hx = ox + dx * t;
    const float hy = oy + dy * t;
    const float hz = oz + dz * t;
    const float px = hx - cx, py = hy - cy, pz = hz - cz;
    const float lx = px * rx + py * ry + pz * rz;
    const float ly = px * ux + py * uy + pz * uz;

    const float u = (lx / width) + 0.5f;   // [0, 1] left -> right
    const float v = 0.5f - (ly / height);  // [0, 1] top -> bottom
    if (u < 0.0f || u > 1.0f || v < 0.0f || v > 1.0f) return false;

    outU = u;
    outV = v;
    hitT = t;
    hitPos[0] = hx;
    hitPos[1] = hy;
    hitPos[2] = hz;
    return true;
}

void FinishActivityOnMainThread(JNIEnv* env, jobject activity) {
    if (!env || !activity) return;
    jclass cls = env->GetObjectClass(activity);
    jmethodID finishId = env->GetMethodID(cls, "finish", "()V");
    if (finishId) env->CallVoidMethod(activity, finishId);
    env->DeleteLocalRef(cls);
}

void RunOpenXrLoop() {
    JNIEnv* env = nullptr;
    if (gJavaVm->AttachCurrentThread(&env, nullptr) != JNI_OK) {
        LOGE("Failed to attach OpenXR thread to JVM.");
        return;
    }

    // 1. Initialize OpenXR Android loader.
    PFN_xrInitializeLoaderKHR initLoader = nullptr;
    xrGetInstanceProcAddr(
        XR_NULL_HANDLE, "xrInitializeLoaderKHR",
        reinterpret_cast<PFN_xrVoidFunction*>(&initLoader));
    if (initLoader) {
        XrLoaderInitInfoAndroidKHR loaderInfo{XR_TYPE_LOADER_INIT_INFO_ANDROID_KHR};
        loaderInfo.applicationVM = gJavaVm;
        loaderInfo.applicationContext = gActivityGlobal;
        XrResult res = initLoader(reinterpret_cast<const XrLoaderInitInfoBaseHeaderKHR*>(&loaderInfo));
        LOGI("xrInitializeLoaderKHR result=%d", res);
    } else {
        LOGE("xrInitializeLoaderKHR unavailable");
    }

    // 2. Create XrInstance (enable XR_EXT_hand_interaction if supported).
    uint32_t extCount = 0;
    xrEnumerateInstanceExtensionProperties(nullptr, 0, &extCount, nullptr);
    std::vector<XrExtensionProperties> availExts(extCount, {XR_TYPE_EXTENSION_PROPERTIES});
    xrEnumerateInstanceExtensionProperties(nullptr, extCount, &extCount, availExts.data());
    bool hasHandInteraction = false;
    for (const auto& e : availExts) {
        if (std::strcmp(e.extensionName, "XR_EXT_hand_interaction") == 0) {
            hasHandInteraction = true;
            break;
        }
    }
    LOGI("XR_EXT_hand_interaction supported=%d", hasHandInteraction ? 1 : 0);

    std::vector<const char*> extensions = {
        XR_KHR_ANDROID_CREATE_INSTANCE_EXTENSION_NAME,
        XR_KHR_OPENGL_ES_ENABLE_EXTENSION_NAME,
    };
    if (hasHandInteraction) {
        extensions.push_back("XR_EXT_hand_interaction");
    }
    XrInstanceCreateInfoAndroidKHR androidInfo{XR_TYPE_INSTANCE_CREATE_INFO_ANDROID_KHR};
    androidInfo.applicationVM = gJavaVm;
    androidInfo.applicationActivity = gActivityGlobal;

    XrInstanceCreateInfo instInfo{XR_TYPE_INSTANCE_CREATE_INFO};
    instInfo.next = &androidInfo;
    std::strncpy(instInfo.applicationInfo.applicationName, "Polytope XR", XR_MAX_APPLICATION_NAME_SIZE - 1);
    instInfo.applicationInfo.applicationVersion = 1;
    std::strncpy(instInfo.applicationInfo.engineName, "Polytope", XR_MAX_ENGINE_NAME_SIZE - 1);
    instInfo.applicationInfo.engineVersion = 1;
    instInfo.applicationInfo.apiVersion = XR_API_VERSION_1_0;
    instInfo.enabledExtensionCount = static_cast<uint32_t>(extensions.size());
    instInfo.enabledExtensionNames = extensions.data();

    XrInstance instance = XR_NULL_HANDLE;
    XrResult r = xrCreateInstance(&instInfo, &instance);
    if (XR_FAILED(r)) {
        LOGE("xrCreateInstance failed: %d", r);
        FinishActivityOnMainThread(env, gActivityGlobal);
        gJavaVm->DetachCurrentThread();
        return;
    }

    // 3. Get system.
    XrSystemGetInfo sysInfo{XR_TYPE_SYSTEM_GET_INFO};
    sysInfo.formFactor = XR_FORM_FACTOR_HEAD_MOUNTED_DISPLAY;
    XrSystemId systemId = XR_NULL_SYSTEM_ID;
    r = xrGetSystem(instance, &sysInfo, &systemId);
    if (XR_FAILED(r)) {
        LOGE("xrGetSystem failed: %d", r);
        xrDestroyInstance(instance);
        FinishActivityOnMainThread(env, gActivityGlobal);
        gJavaVm->DetachCurrentThread();
        return;
    }

    // 4. Pick blend mode based on AR (passthrough) vs VR (opaque) choice.
    uint32_t blendCount = 0;
    xrEnumerateEnvironmentBlendModes(instance, systemId, XR_VIEW_CONFIGURATION_TYPE_PRIMARY_STEREO, 0, &blendCount, nullptr);
    std::vector<XrEnvironmentBlendMode> blendModes(blendCount);
    xrEnumerateEnvironmentBlendModes(instance, systemId, XR_VIEW_CONFIGURATION_TYPE_PRIMARY_STEREO, blendCount, &blendCount, blendModes.data());
    XrEnvironmentBlendMode blendMode = XR_ENVIRONMENT_BLEND_MODE_OPAQUE;
    const bool preferOpaque = gPreferOpaque.load();
    if (preferOpaque &&
        std::find(blendModes.begin(), blendModes.end(), XR_ENVIRONMENT_BLEND_MODE_OPAQUE) != blendModes.end()) {
        blendMode = XR_ENVIRONMENT_BLEND_MODE_OPAQUE;
    } else if (std::find(blendModes.begin(), blendModes.end(), XR_ENVIRONMENT_BLEND_MODE_ALPHA_BLEND) != blendModes.end()) {
        blendMode = XR_ENVIRONMENT_BLEND_MODE_ALPHA_BLEND;
    } else if (!blendModes.empty()) {
        blendMode = blendModes[0];
    }
    const bool useAlphaBlend = (blendMode == XR_ENVIRONMENT_BLEND_MODE_ALPHA_BLEND);
    LOGI("Selected blend mode: %d (alpha=%d, preferOpaque=%d)", blendMode, useAlphaBlend ? 1 : 0, preferOpaque ? 1 : 0);

    // 5. Create EGL context (1x1 pbuffer) and query OpenGL ES graphics requirements.
    EGLDisplay eglDisplay = eglGetDisplay(EGL_DEFAULT_DISPLAY);
    eglInitialize(eglDisplay, nullptr, nullptr);
    const EGLint cfgAttribs[] = {
        EGL_RENDERABLE_TYPE, EGL_OPENGL_ES3_BIT,
        EGL_SURFACE_TYPE, EGL_PBUFFER_BIT,
        EGL_RED_SIZE, 8, EGL_GREEN_SIZE, 8, EGL_BLUE_SIZE, 8, EGL_ALPHA_SIZE, 8,
        EGL_DEPTH_SIZE, 16,
        EGL_NONE,
    };
    EGLConfig eglConfig = nullptr;
    EGLint numCfg = 0;
    eglChooseConfig(eglDisplay, cfgAttribs, &eglConfig, 1, &numCfg);
    const EGLint ctxAttribs[] = {EGL_CONTEXT_CLIENT_VERSION, 3, EGL_NONE};
    EGLContext eglContext = eglCreateContext(eglDisplay, eglConfig, EGL_NO_CONTEXT, ctxAttribs);
    const EGLint pbAttribs[] = {EGL_WIDTH, 1, EGL_HEIGHT, 1, EGL_NONE};
    EGLSurface eglSurface = eglCreatePbufferSurface(eglDisplay, eglConfig, pbAttribs);
    eglMakeCurrent(eglDisplay, eglSurface, eglSurface, eglContext);

    PFN_xrGetOpenGLESGraphicsRequirementsKHR getReqs = nullptr;
    xrGetInstanceProcAddr(
        instance, "xrGetOpenGLESGraphicsRequirementsKHR",
        reinterpret_cast<PFN_xrVoidFunction*>(&getReqs));
    XrGraphicsRequirementsOpenGLESKHR reqs{XR_TYPE_GRAPHICS_REQUIREMENTS_OPENGL_ES_KHR};
    if (getReqs) getReqs(instance, systemId, &reqs);

    // 6. Create OpenXR session.
    XrGraphicsBindingOpenGLESAndroidKHR gfxBinding{XR_TYPE_GRAPHICS_BINDING_OPENGL_ES_ANDROID_KHR};
    gfxBinding.display = eglDisplay;
    gfxBinding.config = eglConfig;
    gfxBinding.context = eglContext;

    XrSessionCreateInfo sessInfo{XR_TYPE_SESSION_CREATE_INFO};
    sessInfo.next = &gfxBinding;
    sessInfo.systemId = systemId;
    XrSession session = XR_NULL_HANDLE;
    r = xrCreateSession(instance, &sessInfo, &session);
    if (XR_FAILED(r)) {
        LOGE("xrCreateSession failed: %d", r);
        eglDestroySurface(eglDisplay, eglSurface);
        eglDestroyContext(eglDisplay, eglContext);
        eglTerminate(eglDisplay);
        xrDestroyInstance(instance);
        FinishActivityOnMainThread(env, gActivityGlobal);
        gJavaVm->DetachCurrentThread();
        return;
    }

    // 7. Create LOCAL reference space.
    XrReferenceSpaceCreateInfo spaceInfo{XR_TYPE_REFERENCE_SPACE_CREATE_INFO};
    spaceInfo.referenceSpaceType = XR_REFERENCE_SPACE_TYPE_LOCAL;
    spaceInfo.poseInReferenceSpace.orientation.w = 1.0f;
    XrSpace localSpace = XR_NULL_HANDLE;
    xrCreateReferenceSpace(session, &spaceInfo, &localSpace);

    // 7b. Create OpenXR action set for hand/controller pointer controls.
    XrActionSet actionSet = XR_NULL_HANDLE;
    XrAction aimPoseAction = XR_NULL_HANDLE;
    XrAction selectAction = XR_NULL_HANDLE;
    XrAction menuAction = XR_NULL_HANDLE;
    XrPath handPaths[2] = {XR_NULL_PATH, XR_NULL_PATH};
    XrSpace handSpaces[2] = {XR_NULL_HANDLE, XR_NULL_HANDLE};

    XrActionSetCreateInfo asci{XR_TYPE_ACTION_SET_CREATE_INFO};
    std::strncpy(asci.actionSetName, "polytope_actions", XR_MAX_ACTION_SET_NAME_SIZE - 1);
    std::strncpy(asci.localizedActionSetName, "Polytope Controls", XR_MAX_LOCALIZED_ACTION_SET_NAME_SIZE - 1);
    asci.priority = 0;
    if (XR_SUCCEEDED(xrCreateActionSet(instance, &asci, &actionSet))) {
        xrStringToPath(instance, "/user/hand/left", &handPaths[0]);
        xrStringToPath(instance, "/user/hand/right", &handPaths[1]);

        XrActionCreateInfo aci{XR_TYPE_ACTION_CREATE_INFO};
        aci.actionType = XR_ACTION_TYPE_POSE_INPUT;
        std::strncpy(aci.actionName, "aim_pose", XR_MAX_ACTION_NAME_SIZE - 1);
        std::strncpy(aci.localizedActionName, "Aim Pose", XR_MAX_LOCALIZED_ACTION_NAME_SIZE - 1);
        aci.countSubactionPaths = 2;
        aci.subactionPaths = handPaths;
        xrCreateAction(actionSet, &aci, &aimPoseAction);

        aci = {XR_TYPE_ACTION_CREATE_INFO};
        aci.actionType = XR_ACTION_TYPE_BOOLEAN_INPUT;
        std::strncpy(aci.actionName, "select", XR_MAX_ACTION_NAME_SIZE - 1);
        std::strncpy(aci.localizedActionName, "Select / Pinch", XR_MAX_LOCALIZED_ACTION_NAME_SIZE - 1);
        aci.countSubactionPaths = 2;
        aci.subactionPaths = handPaths;
        xrCreateAction(actionSet, &aci, &selectAction);

        aci = {XR_TYPE_ACTION_CREATE_INFO};
        aci.actionType = XR_ACTION_TYPE_BOOLEAN_INPUT;
        std::strncpy(aci.actionName, "menu_exit", XR_MAX_ACTION_NAME_SIZE - 1);
        std::strncpy(aci.localizedActionName, "Exit XR", XR_MAX_LOCALIZED_ACTION_NAME_SIZE - 1);
        aci.countSubactionPaths = 2;
        aci.subactionPaths = handPaths;
        xrCreateAction(actionSet, &aci, &menuAction);

        auto trySuggest = [&](const char* profile, const std::vector<std::pair<XrAction, const char*>>& pairs) {
            XrPath profilePath = XR_NULL_PATH;
            if (XR_FAILED(xrStringToPath(instance, profile, &profilePath))) return;
            std::vector<XrActionSuggestedBinding> bindings;
            for (const auto& kv : pairs) {
                if (kv.first == XR_NULL_HANDLE) continue;
                XrPath p = XR_NULL_PATH;
                if (XR_SUCCEEDED(xrStringToPath(instance, kv.second, &p))) {
                    bindings.push_back({kv.first, p});
                }
            }
            if (bindings.empty()) return;
            XrInteractionProfileSuggestedBinding sb{XR_TYPE_INTERACTION_PROFILE_SUGGESTED_BINDING};
            sb.interactionProfile = profilePath;
            sb.suggestedBindings = bindings.data();
            sb.countSuggestedBindings = static_cast<uint32_t>(bindings.size());
            XrResult br = xrSuggestInteractionProfileBindings(instance, &sb);
            LOGI("SuggestBindings %s -> %d", profile, br);
        };

        trySuggest("/interaction_profiles/khr/simple_controller", {
            {aimPoseAction, "/user/hand/left/input/aim/pose"},
            {aimPoseAction, "/user/hand/right/input/aim/pose"},
            {selectAction, "/user/hand/left/input/select/click"},
            {selectAction, "/user/hand/right/input/select/click"},
            {menuAction, "/user/hand/left/input/menu/click"},
            {menuAction, "/user/hand/right/input/menu/click"},
        });
        trySuggest("/interaction_profiles/oculus/touch_controller", {
            {aimPoseAction, "/user/hand/left/input/aim/pose"},
            {aimPoseAction, "/user/hand/right/input/aim/pose"},
            {selectAction, "/user/hand/left/input/trigger/value"},
            {selectAction, "/user/hand/right/input/trigger/value"},
            {menuAction, "/user/hand/left/input/menu/click"},
        });
        if (hasHandInteraction) {
            trySuggest("/interaction_profiles/ext/hand_interaction_ext", {
                {aimPoseAction, "/user/hand/left/input/aim/pose"},
                {aimPoseAction, "/user/hand/right/input/aim/pose"},
                {selectAction, "/user/hand/left/input/pinch_ext/value"},
                {selectAction, "/user/hand/right/input/pinch_ext/value"},
            });
        }

        for (int h = 0; h < 2; ++h) {
            if (aimPoseAction == XR_NULL_HANDLE) continue;
            XrActionSpaceCreateInfo asInfo{XR_TYPE_ACTION_SPACE_CREATE_INFO};
            asInfo.action = aimPoseAction;
            asInfo.subactionPath = handPaths[h];
            asInfo.poseInActionSpace.orientation.w = 1.0f;
            xrCreateActionSpace(session, &asInfo, &handSpaces[h]);
        }

        XrSessionActionSetsAttachInfo attachInfo{XR_TYPE_SESSION_ACTION_SETS_ATTACH_INFO};
        attachInfo.countActionSets = 1;
        attachInfo.actionSets = &actionSet;
        XrResult ar = xrAttachSessionActionSets(session, &attachInfo);
        LOGI("xrAttachSessionActionSets -> %d", ar);
    }

    // 8. Enumerate stereo views & create swapchains.
    uint32_t viewCount = 0;
    xrEnumerateViewConfigurationViews(instance, systemId, XR_VIEW_CONFIGURATION_TYPE_PRIMARY_STEREO, 0, &viewCount, nullptr);
    std::vector<XrViewConfigurationView> viewConfigs(viewCount, {XR_TYPE_VIEW_CONFIGURATION_VIEW});
    xrEnumerateViewConfigurationViews(instance, systemId, XR_VIEW_CONFIGURATION_TYPE_PRIMARY_STEREO, viewCount, &viewCount, viewConfigs.data());

    uint32_t fmtCount = 0;
    xrEnumerateSwapchainFormats(session, 0, &fmtCount, nullptr);
    std::vector<int64_t> formats(fmtCount);
    xrEnumerateSwapchainFormats(session, fmtCount, &fmtCount, formats.data());
    int64_t chosenFmt = formats.empty() ? GL_SRGB8_ALPHA8 : formats[0];
    for (int64_t f : formats) {
        if (f == GL_SRGB8_ALPHA8) {
            chosenFmt = f;
            break;
        }
    }
    LOGI("Swapchain chosenFmt=0x%llx (GL_SRGB8_ALPHA8=0x%x, GL_RGBA8=0x%x, count=%u)",
         static_cast<unsigned long long>(chosenFmt), GL_SRGB8_ALPHA8, GL_RGBA8, fmtCount);

    std::vector<SwapchainInfo> swapchains(viewCount);
    for (uint32_t i = 0; i < viewCount; ++i) {
        SwapchainInfo& sc = swapchains[i];
        sc.width = viewConfigs[i].recommendedImageRectWidth;
        sc.height = viewConfigs[i].recommendedImageRectHeight;
        XrSwapchainCreateInfo sci{XR_TYPE_SWAPCHAIN_CREATE_INFO};
        sci.usageFlags = XR_SWAPCHAIN_USAGE_COLOR_ATTACHMENT_BIT | XR_SWAPCHAIN_USAGE_SAMPLED_BIT;
        sci.format = chosenFmt;
        sci.sampleCount = 1;
        sci.width = sc.width;
        sci.height = sc.height;
        sci.faceCount = 1;
        sci.arraySize = 1;
        sci.mipCount = 1;
        xrCreateSwapchain(session, &sci, &sc.handle);

        uint32_t imgCount = 0;
        xrEnumerateSwapchainImages(sc.handle, 0, &imgCount, nullptr);
        sc.images.resize(imgCount, {XR_TYPE_SWAPCHAIN_IMAGE_OPENGL_ES_KHR});
        xrEnumerateSwapchainImages(
            sc.handle, imgCount, &imgCount,
            reinterpret_cast<XrSwapchainImageBaseHeader*>(sc.images.data()));

        glGenTextures(1, &sc.depthTex);
        glBindTexture(GL_TEXTURE_2D, sc.depthTex);
        glTexImage2D(GL_TEXTURE_2D, 0, GL_DEPTH_COMPONENT24, sc.width, sc.height, 0,
                     GL_DEPTH_COMPONENT, GL_UNSIGNED_INT, nullptr);
        glTexParameteri(GL_TEXTURE_2D, GL_TEXTURE_MIN_FILTER, GL_NEAREST);
        glTexParameteri(GL_TEXTURE_2D, GL_TEXTURE_MAG_FILTER, GL_NEAREST);
    }

    GlRenderer renderer;
    if (!renderer.Init()) {
        LOGE("GlRenderer init failed");
    }

    float modelPosX = 0.16f, modelPosY = 0.0f, modelPosZ = -0.85f;
    float resetPosX = 0.16f, resetPosY = 0.0f, resetPosZ = -0.85f;
    float panelX = -0.34f, panelY = -0.30f, panelZ = -0.72f;
    const float panelW = 0.68f;
    const float panelH = 0.198f;
    float panelYawRad = 45.0f * kPi / 180.0f;
    const float panelTiltRad = 18.0f * kPi / 180.0f;
    float panelModel[16];
    Mat4PanelModel(panelModel, panelX, panelY, panelZ, panelW, panelH, panelYawRad, panelTiltRad);

    float modelRot[9];
    Mat3Identity(modelRot);
    float modelScale = 1.0f;
    int dragMode = 0;  // 0 = R3, 1 = R4, 2 = R5, 3 = Zolly, 4 = Move, 5 = Scale
    float velYaw = 0.35f;  // gentle initial spin; Stop Spin clears, fling starts
    float velPitch = 0.0f;
    float model[16];
    Mat4FromRotScaleTrans(model, modelRot, modelScale, modelPosX, modelPosY, modelPosZ);
    bool modelPlaced = false;
    int frameCount = 0;
    auto prevTime = std::chrono::steady_clock::now();

    // Pointer gesture tracking state.
    bool prevSelecting[2] = {false, false};
    bool handClickingPanel[2] = {false, false};
    bool handGrabbingPanel[2] = {false, false};
    float lastHandPos[2][3] = {};
    bool hadPrevTwoHand = false;
    float prevTwoHandDist = 0.0f;
    float prevTwoHandMid[3] = {};
    std::vector<float> raySpheres;
    std::vector<float> rayCyls;

    bool sessionRunning = false;
    bool sessionFocused = false;
    bool exitRequested = false;

    while (gRunning.load() && !exitRequested) {
        // Poll events.
        XrEventDataBuffer event{XR_TYPE_EVENT_DATA_BUFFER};
        while (xrPollEvent(instance, &event) == XR_SUCCESS) {
            if (event.type == XR_TYPE_EVENT_DATA_SESSION_STATE_CHANGED) {
                auto* sc = reinterpret_cast<XrEventDataSessionStateChanged*>(&event);
                LOGI("Session state -> %d", sc->state);
                sessionFocused = (sc->state == XR_SESSION_STATE_FOCUSED);
                if (sc->state == XR_SESSION_STATE_READY && !sessionRunning) {
                    XrSessionBeginInfo bi{XR_TYPE_SESSION_BEGIN_INFO};
                    bi.primaryViewConfigurationType = XR_VIEW_CONFIGURATION_TYPE_PRIMARY_STEREO;
                    if (XR_SUCCEEDED(xrBeginSession(session, &bi))) {
                        sessionRunning = true;
                    }
                } else if (sc->state == XR_SESSION_STATE_STOPPING && sessionRunning) {
                    xrEndSession(session);
                    sessionRunning = false;
                } else if (sc->state == XR_SESSION_STATE_EXITING ||
                           sc->state == XR_SESSION_STATE_LOSS_PENDING) {
                    exitRequested = true;
                }
            }
            event = {XR_TYPE_EVENT_DATA_BUFFER};
        }

        if (!sessionRunning) {
            std::this_thread::sleep_for(std::chrono::milliseconds(16));
            continue;
        }

        XrFrameWaitInfo waitInfo{XR_TYPE_FRAME_WAIT_INFO};
        XrFrameState frameState{XR_TYPE_FRAME_STATE};
        if (XR_FAILED(xrWaitFrame(session, &waitInfo, &frameState))) continue;

        XrFrameBeginInfo beginInfo{XR_TYPE_FRAME_BEGIN_INFO};
        xrBeginFrame(session, &beginInfo);

        std::vector<XrCompositionLayerBaseHeader*> layers;
        XrCompositionLayerProjection projLayer{XR_TYPE_COMPOSITION_LAYER_PROJECTION};
        std::vector<XrCompositionLayerProjectionView> projViews(viewCount, {XR_TYPE_COMPOSITION_LAYER_PROJECTION_VIEW});

        if (frameState.shouldRender) {
            renderer.UploadIfDirty();
            renderer.UploadPanelIfDirty();

            XrViewLocateInfo locateInfo{XR_TYPE_VIEW_LOCATE_INFO};
            locateInfo.viewConfigurationType = XR_VIEW_CONFIGURATION_TYPE_PRIMARY_STEREO;
            locateInfo.displayTime = frameState.predictedDisplayTime;
            locateInfo.space = localSpace;
            XrViewState viewState{XR_TYPE_VIEW_STATE};
            std::vector<XrView> views(viewCount, {XR_TYPE_VIEW});
            uint32_t outCount = 0;
            XrResult locRes = xrLocateViews(session, &locateInfo, &viewState, viewCount, &outCount, views.data());

            const bool viewsValid = XR_SUCCEEDED(locRes) && outCount == viewCount &&
                (viewState.viewStateFlags & XR_VIEW_STATE_POSITION_VALID_BIT) != 0 &&
                (viewState.viewStateFlags & XR_VIEW_STATE_ORIENTATION_VALID_BIT) != 0;

            if (!viewsValid) {
                if (frameCount < 5) {
                    LOGI("Skipping layer: viewsValid=0 locRes=%d outCount=%u flags=0x%llx",
                         locRes, outCount, static_cast<unsigned long long>(viewState.viewStateFlags));
                }
            } else {
            if (!modelPlaced) {
                // Place polytope 0.85m in front of the initial head pose.
                const XrPosef& p = views[0].pose;
                const float x = p.orientation.x, y = p.orientation.y;
                const float z = p.orientation.z, w = p.orientation.w;
                // Forward vector in OpenXR is -Z rotated by orientation.
                const float fx = -(2.0f * (x * z + w * y));
                const float fy = -(2.0f * (y * z - w * x));
                const float fz = -(1.0f - 2.0f * (x * x + y * y));
                // Place polytope right-of-center and panel lower & left, angled 45 deg inward.
                const float mx = p.position.x + fx * 0.85f + 0.16f;
                const float my = p.position.y + fy * 0.85f;
                const float mz = p.position.z + fz * 0.85f;
                modelPosX = mx;
                modelPosY = my;
                modelPosZ = mz;
                resetPosX = mx;
                resetPosY = my;
                resetPosZ = mz;
                panelX = mx - 0.50f;
                panelY = my - 0.30f;
                panelZ = mz + 0.14f;
                panelYawRad = std::atan2(p.position.x - panelX, p.position.z - panelZ);
                Mat4PanelModel(panelModel, panelX, panelY, panelZ, panelW, panelH, panelYawRad, panelTiltRad);
                modelPlaced = true;
                LOGI("Placed polytope at (%.2f, %.2f, %.2f) from head (%.2f, %.2f, %.2f) fwd (%.2f, %.2f, %.2f)",
                     mx, my, mz, p.position.x, p.position.y, p.position.z, fx, fy, fz);
            }

            const auto now = std::chrono::steady_clock::now();
            float dt = std::chrono::duration<float>(now - prevTime).count();
            prevTime = now;
            if (dt < 0.0f || dt > 0.1f) dt = 0.016f;

            // Sync OpenXR hand/controller pointer actions when focused.
            raySpheres.clear();
            rayCyls.clear();
            bool handValid[2] = {false, false};
            bool handSelect[2] = {false, false};
            bool handOnPanel[2] = {false, false};
            float handU[2] = {-1.0f, -1.0f};
            float handV[2] = {-1.0f, -1.0f};
            float handPos[2][3] = {};
            int bestPanelHand = -1;
            float bestPanelT = 999.0f;

            if (sessionFocused && actionSet != XR_NULL_HANDLE) {
                XrActiveActionSet activeSet{actionSet, XR_NULL_PATH};
                XrActionsSyncInfo syncInfo{XR_TYPE_ACTIONS_SYNC_INFO};
                syncInfo.countActiveActionSets = 1;
                syncInfo.activeActionSets = &activeSet;
                if (XR_SUCCEEDED(xrSyncActions(session, &syncInfo))) {
                    for (int h = 0; h < 2; ++h) {
                        if (menuAction != XR_NULL_HANDLE) {
                            XrActionStateGetInfo gi{XR_TYPE_ACTION_STATE_GET_INFO};
                            gi.action = menuAction;
                            gi.subactionPath = handPaths[h];
                            XrActionStateBoolean ms{XR_TYPE_ACTION_STATE_BOOLEAN};
                            if (XR_SUCCEEDED(xrGetActionStateBoolean(session, &gi, &ms)) &&
                                ms.isActive && ms.changedSinceLastSync && ms.currentState) {
                                LOGI("Menu exit triggered by hand %d", h);
                                exitRequested = true;
                            }
                        }
                        if (selectAction != XR_NULL_HANDLE) {
                            XrActionStateGetInfo gi{XR_TYPE_ACTION_STATE_GET_INFO};
                            gi.action = selectAction;
                            gi.subactionPath = handPaths[h];
                            XrActionStateBoolean ss{XR_TYPE_ACTION_STATE_BOOLEAN};
                            if (XR_SUCCEEDED(xrGetActionStateBoolean(session, &gi, &ss)) &&
                                ss.isActive) {
                                handSelect[h] = (ss.currentState == XR_TRUE);
                            }
                        }
                        if (handSpaces[h] != XR_NULL_HANDLE) {
                            XrSpaceLocation loc{XR_TYPE_SPACE_LOCATION};
                            if (XR_SUCCEEDED(xrLocateSpace(handSpaces[h], localSpace,
                                                           frameState.predictedDisplayTime, &loc)) &&
                                (loc.locationFlags & XR_SPACE_LOCATION_POSITION_VALID_BIT) &&
                                (loc.locationFlags & XR_SPACE_LOCATION_ORIENTATION_VALID_BIT)) {
                                handValid[h] = true;
                                handPos[h][0] = loc.pose.position.x;
                                handPos[h][1] = loc.pose.position.y;
                                handPos[h][2] = loc.pose.position.z;

                                float fx, fy, fz;
                                QuatForward(loc.pose.orientation, fx, fy, fz);

                                float hitT = 1.0f;
                                float hitPos[3] = {
                                    handPos[h][0] + fx * hitT,
                                    handPos[h][1] + fy * hitT,
                                    handPos[h][2] + fz * hitT,
                                };
                                float u = -1.0f, v = -1.0f;
                                if (HitTestPanel(
                                        handPos[h][0], handPos[h][1], handPos[h][2],
                                        fx, fy, fz,
                                        panelX, panelY, panelZ, panelW, panelH,
                                        panelYawRad, panelTiltRad,
                                        u, v, hitT, hitPos)) {
                                    handOnPanel[h] = true;
                                    handU[h] = u;
                                    handV[h] = v;
                                    if (hitT < bestPanelT) {
                                        bestPanelT = hitT;
                                        bestPanelHand = h;
                                    }
                                }

                                const bool sel = handSelect[h];
                                const float r = sel ? 0.1f : 0.7f;
                                const float g = 0.95f;
                                const float b = 1.0f;
                                const float a = sel ? 0.85f : 0.45f;
                                // Cylinder ray clamped to panel hit if hovering.
                                rayCyls.insert(rayCyls.end(), {
                                    handPos[h][0], handPos[h][1], handPos[h][2],
                                    hitPos[0], hitPos[1], hitPos[2],
                                    sel ? 0.0035f : 0.002f,
                                    r, g, b, a, 0.0f
                                });
                                // Cursor dot on panel surface when hitting panel, or at origin.
                                if (handOnPanel[h]) {
                                    raySpheres.insert(raySpheres.end(), {
                                        hitPos[0], hitPos[1], hitPos[2],
                                        sel ? 0.011f : 0.008f,
                                        0.4f, 0.95f, 1.0f, 1.0f
                                    });
                                } else {
                                    raySpheres.insert(raySpheres.end(), {
                                        handPos[h][0], handPos[h][1], handPos[h][2],
                                        sel ? 0.010f : 0.006f,
                                        r, g, b, sel ? 1.0f : 0.75f
                                    });
                                }
                            }
                        }
                    }
                }
            }

            // Track which hands started their pinch on the panel or grab bar.
            for (int h = 0; h < 2; ++h) {
                const bool pressed = handValid[h] && handSelect[h] && !prevSelecting[h];
                const bool held = handValid[h] && handSelect[h];
                if (!held) {
                    handClickingPanel[h] = false;
                    handGrabbingPanel[h] = false;
                } else if (pressed && handOnPanel[h]) {
                    handClickingPanel[h] = true;
                }
                if (handGrabbingPanel[h] && held && prevSelecting[h]) {
                    panelX += (handPos[h][0] - lastHandPos[h][0]) * 1.3f;
                    panelY += (handPos[h][1] - lastHandPos[h][1]) * 1.3f;
                    panelZ += (handPos[h][2] - lastHandPos[h][2]) * 1.3f;
                    // Keep the panel facing the headset as it is dragged.
                    const XrPosef& headPose = views[0].pose;
                    panelYawRad = std::atan2(headPose.position.x - panelX, headPose.position.z - panelZ);
                    Mat4PanelModel(panelModel, panelX, panelY, panelZ, panelW, panelH, panelYawRad, panelTiltRad);
                }
            }

            // Dispatch panel pointer state to Kotlin (single source of truth for layout/sub-menus/slider).
            int ptrHand = -1;
            if (handClickingPanel[1] && handValid[1]) ptrHand = 1;
            else if (handClickingPanel[0] && handValid[0]) ptrHand = 0;
            else ptrHand = bestPanelHand;

            float sendU = -1.0f, sendV = -1.0f;
            bool sendPressed = false, sendHeld = false;
            if (ptrHand >= 0) {
                sendU = handU[ptrHand];
                sendV = handV[ptrHand];
                sendHeld = handValid[ptrHand] && handSelect[ptrHand];
                sendPressed = sendHeld && !prevSelecting[ptrHand];
            }
            const int panelResult = DispatchPointerToKotlin(env, sendU, sendV, sendPressed, sendHeld);
            if (panelResult == 1) {         // Exit XR
                exitRequested = true;
            } else if (panelResult == 2) {  // Reset View
                modelPosX = resetPosX;
                modelPosY = resetPosY;
                modelPosZ = resetPosZ;
                Mat3Identity(modelRot);
                modelScale = 1.0f;
                velYaw = 0.0f;
                velPitch = 0.0f;
            } else if (panelResult == 3) {  // Stop Spin
                velYaw = 0.0f;
                velPitch = 0.0f;
            } else if (panelResult >= 4 && panelResult <= 9) {  // Mode R3..Scale
                dragMode = panelResult - 4;
                velYaw = 0.0f;
                velPitch = 0.0f;
            } else if (panelResult == 10 && ptrHand >= 0) {  // Grab bar drag
                handGrabbingPanel[ptrHand] = true;
            }

            const bool selL = handValid[0] && handSelect[0] && !handClickingPanel[0];
            const bool selR = handValid[1] && handSelect[1] && !handClickingPanel[1];
            if (selL && selR) {
                // Two-hand pinch/select: uniform scale + reposition with midpoint.
                const float dx = handPos[1][0] - handPos[0][0];
                const float dy = handPos[1][1] - handPos[0][1];
                const float dz = handPos[1][2] - handPos[0][2];
                const float dist = std::sqrt(dx * dx + dy * dy + dz * dz);
                const float mx = 0.5f * (handPos[0][0] + handPos[1][0]);
                const float my = 0.5f * (handPos[0][1] + handPos[1][1]);
                const float mz = 0.5f * (handPos[0][2] + handPos[1][2]);
                if (hadPrevTwoHand && prevTwoHandDist > 0.04f && dist > 0.04f) {
                    modelScale = std::clamp(modelScale * (dist / prevTwoHandDist), 0.25f, 3.0f);
                    modelPosX += (mx - prevTwoHandMid[0]);
                    modelPosY += (my - prevTwoHandMid[1]);
                    modelPosZ += (mz - prevTwoHandMid[2]);
                }
                hadPrevTwoHand = true;
                prevTwoHandDist = dist;
                prevTwoHandMid[0] = mx;
                prevTwoHandMid[1] = my;
                prevTwoHandMid[2] = mz;
                velYaw = 0.0f;
                velPitch = 0.0f;
            } else {
                hadPrevTwoHand = false;
                const int activeHand = selR ? 1 : (selL ? 0 : -1);
                if (activeHand >= 0) {
                    if (prevSelecting[activeHand] && !handClickingPanel[activeHand]) {
                        const float dx = handPos[activeHand][0] - lastHandPos[activeHand][0];
                        const float dy = handPos[activeHand][1] - lastHandPos[activeHand][1];
                        if (dragMode == 0) {  // R3 rotation via 3x3 matrix (no gimbal lock)
                            const float dYaw = dx * 4.5f;
                            const float dPitch = -dy * 4.5f;
                            float ry[9], rx[9];
                            Mat3RotateY(ry, dYaw);
                            Mat3RotateX(rx, dPitch);
                            Mat3Mul(modelRot, ry, modelRot);
                            Mat3Mul(modelRot, rx, modelRot);
                            Mat3Orthonormalize(modelRot);
                            if (dt > 0.001f) {
                                const float instYaw = std::clamp(dYaw / dt, -6.0f, 6.0f);
                                const float instPitch = std::clamp(dPitch / dt, -6.0f, 6.0f);
                                velYaw = velYaw * 0.4f + instYaw * 0.6f;
                                velPitch = velPitch * 0.4f + instPitch * 0.6f;
                            }
                        } else if (dragMode == 1 || dragMode == 2) {  // R4 / R5
                            char buf[64];
                            std::snprintf(buf, sizeof(buf), "dragR%d:%.4f:%.4f",
                                          dragMode == 1 ? 4 : 5, dx * 4.5f, dy * 4.5f);
                            DispatchActionToKotlin(env, buf);
                        } else if (dragMode == 3) {  // Zolly
                            char buf[64];
                            std::snprintf(buf, sizeof(buf), "dragZolly:%.4f", dy);
                            DispatchActionToKotlin(env, buf);
                        } else if (dragMode == 4) {  // Move
                            const float dz = handPos[activeHand][2] - lastHandPos[activeHand][2];
                            modelPosX += dx * 1.5f;
                            modelPosY += dy * 1.5f;
                            modelPosZ += dz * 1.5f;
                            velYaw = 0.0f;
                            velPitch = 0.0f;
                        } else if (dragMode == 5) {  // Scale
                            modelScale = std::clamp(modelScale * (1.0f + dy * 2.5f), 0.25f, 3.0f);
                            velYaw = 0.0f;
                            velPitch = 0.0f;
                        }
                    }
                } else {
                    // Keep spinning continuously via incremental matrix multiplication.
                    if (std::fabs(velYaw) > 1e-4f || std::fabs(velPitch) > 1e-4f) {
                        float ry[9], rx[9];
                        Mat3RotateY(ry, velYaw * dt);
                        Mat3RotateX(rx, velPitch * dt);
                        Mat3Mul(modelRot, ry, modelRot);
                        Mat3Mul(modelRot, rx, modelRot);
                        Mat3Orthonormalize(modelRot);
                    }
                }
            }
            for (int h = 0; h < 2; ++h) {
                prevSelecting[h] = handValid[h] && handSelect[h];
                if (handValid[h]) {
                    lastHandPos[h][0] = handPos[h][0];
                    lastHandPos[h][1] = handPos[h][1];
                    lastHandPos[h][2] = handPos[h][2];
                }
            }

            renderer.UploadWorldRays(raySpheres, rayCyls);
            Mat4FromRotScaleTrans(model, modelRot, modelScale, modelPosX, modelPosY, modelPosZ);

            const bool logDiag = (frameCount < 2);
            if (logDiag) {
                LOGI("LocateViews res=%d outCount=%u flags=0x%llx fov0=(%.3f,%.3f,%.3f,%.3f)",
                     locRes, outCount, static_cast<unsigned long long>(viewState.viewStateFlags),
                     views[0].fov.angleLeft, views[0].fov.angleRight,
                     views[0].fov.angleUp, views[0].fov.angleDown);
            }
            for (uint32_t i = 0; i < viewCount; ++i) {
                SwapchainInfo& sc = swapchains[i];
                uint32_t imgIdx = 0;
                XrSwapchainImageAcquireInfo acq{XR_TYPE_SWAPCHAIN_IMAGE_ACQUIRE_INFO};
                xrAcquireSwapchainImage(sc.handle, &acq, &imgIdx);
                XrSwapchainImageWaitInfo wi{XR_TYPE_SWAPCHAIN_IMAGE_WAIT_INFO};
                wi.timeout = XR_INFINITE_DURATION;
                xrWaitSwapchainImage(sc.handle, &wi);

                float proj[16], view[16];
                Mat4ProjectionFromFov(proj, views[i].fov, 0.05f, 20.0f);
                Mat4ViewFromPose(view, views[i].pose);

                renderer.RenderEye(sc.images[imgIdx].image, sc.depthTex, sc.width, sc.height,
                                   proj, view, model, panelModel, useAlphaBlend, logDiag && i == 0);

                XrSwapchainImageReleaseInfo rel{XR_TYPE_SWAPCHAIN_IMAGE_RELEASE_INFO};
                xrReleaseSwapchainImage(sc.handle, &rel);

                projViews[i].pose = views[i].pose;
                projViews[i].fov = views[i].fov;
                projViews[i].subImage.swapchain = sc.handle;
                projViews[i].subImage.imageRect.offset = {0, 0};
                projViews[i].subImage.imageRect.extent = {sc.width, sc.height};
                projViews[i].subImage.imageArrayIndex = 0;
            }

            projLayer.space = localSpace;
            projLayer.viewCount = viewCount;
            projLayer.views = projViews.data();
            if (useAlphaBlend) {
                projLayer.layerFlags =
                    XR_COMPOSITION_LAYER_BLEND_TEXTURE_SOURCE_ALPHA_BIT;
            }
            layers.push_back(reinterpret_cast<XrCompositionLayerBaseHeader*>(&projLayer));
            }
        }

        XrFrameEndInfo endInfo{XR_TYPE_FRAME_END_INFO};
        endInfo.displayTime = frameState.predictedDisplayTime;
        endInfo.environmentBlendMode = blendMode;
        endInfo.layerCount = static_cast<uint32_t>(layers.size());
        endInfo.layers = layers.empty() ? nullptr : layers.data();
        XrResult endRes = xrEndFrame(session, &endInfo);
        if (frameCount < 3 || frameCount == 30 || frameCount == 120 || XR_FAILED(endRes)) {
            LOGI("xrEndFrame frame=%d shouldRender=%d result=%d", frameCount, frameState.shouldRender ? 1 : 0, endRes);
        }
        frameCount++;
    }

    renderer.Destroy();
    for (int h = 0; h < 2; ++h) {
        if (handSpaces[h] != XR_NULL_HANDLE) xrDestroySpace(handSpaces[h]);
    }
    if (actionSet != XR_NULL_HANDLE) xrDestroyActionSet(actionSet);
    for (auto& sc : swapchains) {
        if (sc.depthTex) glDeleteTextures(1, &sc.depthTex);
        if (sc.handle != XR_NULL_HANDLE) xrDestroySwapchain(sc.handle);
    }
    if (localSpace != XR_NULL_HANDLE) xrDestroySpace(localSpace);
    if (sessionRunning) xrEndSession(session);
    if (session != XR_NULL_HANDLE) xrDestroySession(session);
    xrDestroyInstance(instance);

    eglMakeCurrent(eglDisplay, EGL_NO_SURFACE, EGL_NO_SURFACE, EGL_NO_CONTEXT);
    eglDestroySurface(eglDisplay, eglSurface);
    eglDestroyContext(eglDisplay, eglContext);
    eglTerminate(eglDisplay);

    if (exitRequested) {
        FinishActivityOnMainThread(env, gActivityGlobal);
    }
    gJavaVm->DetachCurrentThread();
}

}  // namespace

extern "C" {

JNIEXPORT jint JNICALL JNI_OnLoad(JavaVM* vm, void*) {
    gJavaVm = vm;
    return JNI_VERSION_1_6;
}

JNIEXPORT void JNICALL
Java_org_gchouse_polytope_PolytopeXrBridge_nativeUpdateGeometry(
    JNIEnv* env, jclass, jfloatArray spheresArr, jfloatArray cylindersArr) {
    std::lock_guard<std::mutex> lock(gGeomMutex);
    if (spheresArr) {
        jsize n = env->GetArrayLength(spheresArr);
        gPendingSpheres.resize(n);
        if (n > 0) env->GetFloatArrayRegion(spheresArr, 0, n, gPendingSpheres.data());
    } else {
        gPendingSpheres.clear();
    }
    if (cylindersArr) {
        jsize n = env->GetArrayLength(cylindersArr);
        gPendingCylinders.resize(n);
        if (n > 0) env->GetFloatArrayRegion(cylindersArr, 0, n, gPendingCylinders.data());
    } else {
        gPendingCylinders.clear();
    }
    gGeomDirty = true;
}

JNIEXPORT void JNICALL
Java_org_gchouse_polytope_PolytopeXrBridge_nativeUpdatePanelTexture(
    JNIEnv* env, jclass, jbyteArray rgbaArr, jint width, jint height) {
    if (!rgbaArr || width <= 0 || height <= 0) return;
    std::lock_guard<std::mutex> lock(gPanelMutex);
    jsize n = env->GetArrayLength(rgbaArr);
    gPendingPanelRgba.resize(n);
    if (n > 0) {
        env->GetByteArrayRegion(
            rgbaArr, 0, n, reinterpret_cast<jbyte*>(gPendingPanelRgba.data()));
    }
    gPendingPanelW = width;
    gPendingPanelH = height;
    gPanelDirty = true;
}

JNIEXPORT void JNICALL
Java_org_gchouse_polytope_PolytopeXrBridge_nativeStart(
    JNIEnv* env, jobject thiz, jobject activity, jboolean opaque) {
    if (gRunning.load()) return;
    gPreferOpaque.store(opaque == JNI_TRUE);
    if (!gBridgeClass) {
        jclass localCls = env->GetObjectClass(thiz);
        gBridgeClass = reinterpret_cast<jclass>(env->NewGlobalRef(localCls));
        env->DeleteLocalRef(localCls);
        gDispatchPointerId = env->GetStaticMethodID(gBridgeClass, "dispatchPanelPointer", "(FFZZ)I");
        if (env->ExceptionCheck()) {
            env->ExceptionClear();
            LOGE("dispatchPanelPointer not found");
            gDispatchPointerId = nullptr;
        }
        gDispatchActionId = env->GetStaticMethodID(gBridgeClass, "dispatchPanelAction", "(Ljava/lang/String;)V");
        if (env->ExceptionCheck()) {
            env->ExceptionClear();
            LOGE("dispatchPanelAction not found");
            gDispatchActionId = nullptr;
        }
    }
    if (gActivityGlobal) {
        env->DeleteGlobalRef(gActivityGlobal);
        gActivityGlobal = nullptr;
    }
    gActivityGlobal = env->NewGlobalRef(activity);
    gRunning.store(true);
    gXrThread = std::thread(RunOpenXrLoop);
}

JNIEXPORT void JNICALL
Java_org_gchouse_polytope_PolytopeXrBridge_nativeStop(JNIEnv* env, jclass) {
    gRunning.store(false);
    if (gXrThread.joinable()) {
        gXrThread.join();
    }
    if (gActivityGlobal) {
        env->DeleteGlobalRef(gActivityGlobal);
        gActivityGlobal = nullptr;
    }
}

}  // extern "C"
