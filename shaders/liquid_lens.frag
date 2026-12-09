#version 460 core
#include <flutter/runtime_effect.glsl>

// WindChime (铃音) Impeller GLSL Convex Water-Drop Optical Lens Shader (doc/02 §4 #2)
// Computes capsule SDF, spherical surface normal, Fresnel rim boost, subtle chromatic
// edge dispersion, and top skylight caustics for the floating navigation water drop.

uniform vec2 uSize;
uniform float uFocus;     // 0.0 resting, 1.0 long-press focused (scale 1.25)
uniform vec4 uAccent;     // Theme accent color (default Sakura Pink #F4C6CE)

out vec4 fragColor;

float sdCapsuleBox(vec2 p, vec2 b, float r) {
  vec2 q = abs(p) - b + vec2(r);
  return min(max(q.x, q.y), 0.0) + length(max(q, 0.0)) - r;
}

void main() {
  vec2 fragCoord = FlutterFragCoord().xy;
  vec2 halfSize = max(uSize * 0.5, vec2(1.0));
  vec2 p = fragCoord - halfSize;
  float radius = min(halfSize.x, halfSize.y);

  float d = sdCapsuleBox(p, halfSize, radius);
  if (d > 0.5) {
    fragColor = vec4(0.0);
    return;
  }

  // Normalized interior coordinates [-1, 1]
  vec2 uv = p / halfSize;
  float edgeMask = smoothstep(0.5, -1.5, d);

  // Convex dome normal approximation using capsule signed distance
  float depth = clamp(-d / max(radius, 1.0), 0.0, 1.0);
  float nz = sqrt(max(0.05, 1.0 - pow(1.0 - depth, 2.2)));
  float fresnel = pow(1.0 - nz, 2.6);

  // Top skylight specular arc + bottom soft caustic bounce
  float topArc = smoothstep(0.15, -0.95, uv.y) * smoothstep(0.75, 0.0, depth);
  float bottomBounce = smoothstep(-0.1, 0.95, uv.y) * smoothstep(0.55, 0.0, depth) * 0.35;

  // Subtle prism chromatic dispersion near the rim when focused
  float rimBand = smoothstep(0.32, 0.0, depth);
  vec3 dispersion = vec3(
    rimBand * (0.20 + 0.35 * uFocus) * smoothstep(-0.6, 0.8, -uv.x),
    rimBand * (0.14 + 0.22 * uFocus) * (1.0 - abs(uv.x) * 0.5),
    rimBand * (0.22 + 0.38 * uFocus) * smoothstep(-0.6, 0.8, uv.x)
  );

  // Blend subtle pure ice-white rim brilliance so the lens stays crystal-transparent
  vec3 tint = mix(vec3(1.0), uAccent.rgb, 0.08 + 0.10 * uFocus);
  vec3 color = tint * (0.04 + 0.26 * fresnel + 0.30 * topArc + 0.10 * bottomBounce)
             + dispersion * (0.12 + 0.24 * uFocus);

  float alpha = clamp((0.02 + 0.14 * fresnel + 0.16 * topArc + 0.08 * uFocus) * edgeMask, 0.0, 0.26);
  fragColor = vec4(color * alpha, alpha);
}
