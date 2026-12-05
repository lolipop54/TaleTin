#include <flutter/runtime_effect.glsl>

uniform vec2 uSize;
uniform vec2 uLeaf;
uniform float uShowTarget;
uniform sampler2D uCurrent;
uniform sampler2D uTarget;
out vec4 fragColor;

// 与燃烬材质使用相同的整页坐标、线性采样和书边边界。
void main() {
  vec2 p = FlutterFragCoord().xy;
  vec2 uv = clamp(p / uSize, 0.0, 1.0);
  if (uShowTarget > 0.5 && p.x >= uLeaf.x && p.x < uLeaf.y) {
    fragColor = texture(uTarget, uv);
  } else {
    fragColor = texture(uCurrent, uv);
  }
}
