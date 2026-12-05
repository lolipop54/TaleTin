#include <flutter/runtime_effect.glsl>
#include "ink_wash_edge.glsl"

uniform vec2 uSize;
uniform vec2 uCenter;
uniform float uRadius;
uniform float uEdge;
uniform float uDark;
uniform float uLeafRight;
uniform float uLeafLeft;
uniform sampler2D uCurrent;
uniform sampler2D uTarget;
out vec4 fragColor;

void main() {
  vec2 p = FlutterFragCoord().xy;
  vec2 uv = clamp(p / uSize, 0.0, 1.0);
  // 取图按完整阅读页，双页左右两侧的固定页叠直接取原图。
  if (p.x < uLeafLeft || p.x >= uLeafRight) { fragColor = texture(uCurrent, uv); return; }
  float radial = length(p - uCenter) - uRadius;
  // InkWashPaper 也按这两个距离挑出只需采样页图的区域。
  if (uRadius <= 0.0 || radial > 104.0) { fragColor = texture(uCurrent, uv); return; }
  if (radial < -136.0) { fragColor = texture(uTarget, uv); return; }
  vec3 fiber = vec3(0);
  float d = radial < -uEdge ? radial : arrival(p, uCenter, fiber) - uRadius;
  float face = remainingPaper(d);
  vec4 base;
  if (face >= 1.0) base = texture(uCurrent, uv);
  else if (face <= 0.0) base = texture(uTarget, uv);
  else base = mix(texture(uTarget, uv), texture(uCurrent, uv), face);
  vec4 layer = burnLayer(p, uCenter, uRadius, radial, vec2(uLeafRight, uSize.y), uLeafLeft, d, fiber, uDark);
  fragColor = layer + base * (1.0 - layer.a);
}
