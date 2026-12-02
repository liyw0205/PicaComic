#version 460 core
#include <flutter/runtime_effect.glsl>

// Adapted from CCBKV/PicaComic f656aa86, shaders/image_enhance.frag.
// Copyright (c) 2023 Nyne. MIT license, see LICENSE at the repository root.
// Display-only sharpening, clarity, level stretch and vibrance.
uniform vec2 uSize;
uniform float uStrength;
uniform float uClarity;
uniform float uContrast;
uniform float uVibrance;
uniform sampler2D uTexture;
out vec4 fragColor;

float luma(vec3 c) {
  return dot(c, vec3(0.299, 0.587, 0.114));
}

vec3 sampleColor(vec2 uv, vec3 fallback) {
  vec2 halfTexel = 0.5 / uSize;
  vec4 pixel = texture(uTexture, clamp(uv, halfTexel, 1.0 - halfTexel));
  return pixel.a > 0.001 ? pixel.rgb / pixel.a : fallback;
}

void main() {
  vec2 uv = FlutterFragCoord().xy / uSize;
  vec2 texel = 1.0 / uSize;
  vec4 center = texture(uTexture, uv);
  if (center.a <= 0.001) {
    fragColor = center;
    return;
  }
  vec3 c = center.rgb / center.a;
  vec3 n = sampleColor(uv + vec2(0.0, -texel.y), c);
  vec3 s = sampleColor(uv + vec2(0.0, texel.y), c);
  vec3 e = sampleColor(uv + vec2(texel.x, 0.0), c);
  vec3 w = sampleColor(uv + vec2(-texel.x, 0.0), c);
  vec3 blur = (n + s + e + w) * 0.25;
  float gradient = abs(luma(e) - luma(w)) + abs(luma(n) - luma(s));
  float gate = smoothstep(0.02, 0.06, gradient)
      * (1.0 - smoothstep(0.18, 0.38, gradient));
  vec3 result = clamp(c + (c - blur) * uStrength * gate * 2.0, 0.0, 1.0);

  if (uClarity > 0.0) {
    vec2 radius = texel * 2.5;
    vec3 d1 = sampleColor(uv + vec2(-radius.x, -radius.y), c);
    vec3 d2 = sampleColor(uv + vec2(radius.x, -radius.y), c);
    vec3 d3 = sampleColor(uv + vec2(-radius.x, radius.y), c);
    vec3 d4 = sampleColor(uv + vec2(radius.x, radius.y), c);
    vec3 wideBlur = (d1 + d2 + d3 + d4) * 0.25;
    result = clamp(result + (result - wideBlur) * uClarity, 0.0, 1.0);
  }
  if (uContrast > 0.0) {
    float black = 0.06 * uContrast;
    float white = 1.0 - black;
    result = clamp((result - black) / max(white - black, 0.001), 0.0, 1.0);
  }
  if (uVibrance > 0.0) {
    float saturation = max(result.r, max(result.g, result.b))
        - min(result.r, min(result.g, result.b));
    float boost = uVibrance * (1.0 - saturation);
    result = clamp(mix(vec3(luma(result)), result, 1.0 + boost), 0.0, 1.0);
  }
  fragColor = vec4(result * center.a, center.a);
}
