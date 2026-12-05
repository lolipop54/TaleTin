#include <flutter/runtime_effect.glsl>
#include "ink_wash_edge.glsl"

uniform vec2 uCenter;
uniform float uRadius;
uniform float uEdge;
uniform float uInvert;
out vec4 fragColor;

void main() {
  float alpha = paperMask(FlutterFragCoord().xy, uCenter, uRadius, uEdge);
  fragColor = vec4(mix(alpha, 1.0 - alpha, uInvert));
}
