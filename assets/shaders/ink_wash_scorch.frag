#include <flutter/runtime_effect.glsl>
#include "ink_wash_edge.glsl"

uniform vec2 uSize;
uniform vec2 uCenter;
uniform float uRadius;
uniform float uDark;
uniform float uLeafLeft;
out vec4 fragColor;

// 超出整页纹理预算时直接叠画，共用纸灰轨迹和透明区域的跳过条件。
void main() {
  vec2 p = FlutterFragCoord().xy + vec2(uLeafLeft, 0);
  float radial = length(p - uCenter) - uRadius;
  if (uRadius <= 0.0 || radial > 104.0 || radial < -136.0) { fragColor = vec4(0); return; }
  vec3 fiber = vec3(0);
  float d = radial < -44.0 ? radial : arrival(p, uCenter, fiber) - uRadius;
  fragColor = burnLayer(p, uCenter, uRadius, radial, uSize + vec2(uLeafLeft, 0), uLeafLeft, d, fiber, uDark);
}
