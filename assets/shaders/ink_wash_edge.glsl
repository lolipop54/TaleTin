float grain(vec2 p) {
  vec3 h = fract(vec3(p.xyx) * 0.1031);
  h += dot(h, h.yzx + 33.33);
  return fract((h.x + h.y) * h.z);
}

float paperNoise(vec2 p) {
  vec2 i = floor(p), f = fract(p);
  f = f * f * (3.0 - 2.0 * f);
  return mix(mix(grain(i), grain(i + vec2(1, 0)), f.x),
             mix(grain(i + vec2(0, 1)), grain(i + 1.0), f.x), f.y);
}

// 纹理和烧穿时刻固定在纸张上。换页遮罩、炭纹、红热点和灰片脱落共用这个时刻。
float arrival(vec2 p, vec2 center, out vec3 fiber) {
  float a = paperNoise(p / vec2(42, 37) + vec2(79, 4));
  float b = paperNoise(p / vec2(12.8, 14.2) + vec2(a * 1.7, 79));
  float c = paperNoise(p / vec2(4.4, 4.8) + vec2(b * 2.0, -79));
  fiber = vec3(a, b, c);
  float r = length(p - center);
  return r - smoothstep(1.0, 36.0, r) * 1.48 *
      dot(fiber - 0.5, vec3(34, 15, 7));
}

float remainingPaper(float d) { return smoothstep(-0.55, 0.55, d); }

float paperMask(vec2 p, vec2 center, float radius, float edge) {
  float radial = length(p - center) - radius;
  if (radius <= 0.0 || radial > edge) return 0.0;
  if (radial < -edge) return 1.0;
  vec3 fiber;
  return 1.0 - remainingPaper(arrival(p, center, fiber) - radius);
}

// 返回预乘色。余火盖在仍剩纸的像素上，烧穿的一侧只接收薄影和脱落的碎片。
vec4 scorch(vec2 p, float d, vec3 fiber, float radius, float dark) {
  float start = smoothstep(0.0, 15.0, radius);
  float depth = max(0.0, d) / (0.03 + start * 12.5 *
      (0.41 + 0.81 * fiber.x + 0.74 * fiber.y));
  if (depth > 2.5 || d < -4.5) return vec4(0);
  float micro = paperNoise(vec2(dot(p, vec2(.29, .16)), p.y * .68 + fiber.y * 2.0));
  float grit = dot(vec3(fiber.z, micro, grain(floor(p * 1.25))), vec3(.52, .23, .25));
  float ash = .68 * paperNoise(p / vec2(7, 8) + vec2(79.0 + fiber.x, fiber.z)) + .32 * grit;
  float face = remainingPaper(d);
  float alpha = face * start * (1.0 - smoothstep(.34, 2.18 + .2 * grit, depth));
  float shadow = (1.0 - face) * start * (.08 + .20 * ash) * (1.0 - smoothstep(.1, 4.5, -d));
  // 纸面在此已完全透明时，只余薄影，无须求裂纹和余火的颜色。
  if (alpha == 0.0) return vec4(0, 0, 0, shadow);
  float crack = 1.0 - smoothstep(.01, .068, abs(paperNoise(
      p / vec2(7, 10) + vec2(fiber.x * 3.0, fiber.y * 1.4 - 79.0)) - .5));
  float chalk = smoothstep(.38 + depth * .07, .73, ash) * (1.0 - .76 * crack);
  float surface = .063 + grit * .134 + chalk * (.56 + .16 * dark);
  vec3 carbon = vec3(surface) + vec3(.027, .012, 0);
  float pools = paperNoise(p / vec2(22, 26) + vec2(fiber.y * .7 - 79.0, fiber.x * 1.6));
  float heat = smoothstep(.57, .77, .74 * pools + .19 * fiber.z + .07 * micro
      + (ash - .5) * (.11 + .14 * sin(radius * .058)));
  float live = heat * (1.0 - smoothstep(.03, .25 + heat * (1.4 + 3.1 * grit + 3.9 * crack), max(d, 0.0)))
      * smoothstep(.15, .63, grit + .28 * crack) * (1.0 - .58 * chalk);
  carbon = mix(carbon, mix(vec3(.87,.12,.035), vec3(1,.52,.25),
               smoothstep(.42,.96,live)), live);
  float crust = 1.0 - smoothstep(.27, .93 + (grit - .5) * .6, depth);
  float roast = 1.0 - smoothstep(.33, 1.34 + (ash - .5) * .32, depth);
  vec3 color = mix(mix(vec3(.64,.41,.23), vec3(.30,.16,.09), roast), carbon, crust);
  return vec4(color * alpha, alpha + shadow);
}

vec4 debris(vec2 p, vec2 center, float radius, vec2 site, vec2 size, float left, float dark) {
  const float stepSize = 24.0;
  float seed = grain(site + 9.0);
  vec2 origin = (site + (vec2(grain(site), grain(site + 17.0)) - .5) * .40) * stepSize;
  if (any(lessThan(origin, vec2(left, 0))) || any(greaterThanEqual(origin, size))) return vec4(0);
  vec2 delta = p - origin;
  if (abs(delta.x) > 16.0 || abs(delta.y) > 19.0) return vec4(0);
  bool spark = seed > .82;
  // 用整段轨迹的外框排除到不了的像素，再算脱落时刻。灰片旋转后的最远角
  // 小于 5.2，抛物线最低约 -2.14；火星的椭圆半径小于 1.5。
  float margin = spark ? 1.6 : 5.3;
  if (delta.y < (spark ? -14.0 : -2.2) - margin ||
      delta.y > (spark ? 0.0 : 14.0) + margin) return vec4(0);
  float drift = (grain(site + 7.0) - .46) * 17.0;
  if (delta.x < min(0.0, drift - 2.8) - margin ||
      delta.x > max(0.0, drift + 2.8) + margin) return vec4(0);
  vec3 fiber;
  float age = radius - arrival(origin, center, fiber);
  float t = age / (32.0 + seed * 46.0);
  if (t <= 0.0 || t >= 1.0) return vec4(0);
  if (spark && fiber.z < .52) return vec4(0);
  float a = grain(site + 41.0) * 6.2832;
  vec2 travel = vec2(drift + 2.8 * sin(a + t * 6.0),
                     spark ? -14.0 : -16.0 + 30.0 * t) * t;
  vec2 q = delta - travel;
  if (dot(q, q) > margin * margin) return vec4(0);
  float fade = smoothstep(.0,.10,t) * (1.0 - smoothstep(.53,1.0,t));
  float opacity;
  vec3 color;
  if (spark) {
    float head = length(q * vec2(1.25,.83));
    opacity = (1.0 - smoothstep(.32,1.22,head)) * fade;
    color = mix(vec3(.80,.24,.07), vec3(1,.83,.45), (1.0 - t) / (1.0 + head));
  } else {
    float angle = a + t * (2.4 + seed * 5.0);
    float cs = cos(angle), sn = sin(angle);
    vec2 flake = vec2(cs*q.x + sn*q.y, -sn*q.x + cs*q.y);
    float tilt = cos(a + t * 5.6);
    float halfWidth = (.85 + 3.8 * pow(grain(site + 31.0), 2.8)) * (1.0 - .36*t);
    flake.y /= .20 + .80 * abs(tilt);
    // 偏斜的菱形有两片不同明暗的折面，转到侧面时灰片变薄。
    flake.y -= .21 * flake.x;
    float edge = abs(flake.x) + 1.55 * abs(flake.y);
    opacity = (1.0 - smoothstep(halfWidth-.35, halfWidth+.35, edge)) * fade * .92;
    float tone = .20 + .33 * (.5 + .5 * tilt) + dark * .15;
    color = vec3(tone + .025,tone + .013,tone) * mix(.52,1.0,smoothstep(-.22,.22,flake.y));
  }
  return vec4(color * opacity, opacity);
}

vec4 burnLayer(vec2 p, vec2 center, float radius, float radial,
               vec2 size, float left, float d, vec3 fiber, float dark) {
  vec4 layer = scorch(p, d, fiber, radius, dark);
  if (radial > 58.0 || radial < -136.0) return layer;
  float farCorner = length(max(center - vec2(left, 0), size-center));
  float fade = 1.0 - smoothstep(farCorner, farCorner + 44.0, radius);
  // 只查能飘到这个像素的四个邻近起点；灰片和火星无需创建独立控件或运行计时器。
  vec2 cell = floor(p / 24.0);
  for (int y=0; y<2; y++) {
    for (int x=0; x<2; x++) {
      vec2 site = cell + vec2(float(x),float(y));
      vec4 bit = debris(p, center, radius, site, size, left, dark) * fade;
      layer = bit + (1.0 - bit.a) * layer;
    }
  }
  return layer;
}
