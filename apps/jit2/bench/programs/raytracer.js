// A small Whitted-style ray tracer: spheres and planes, point lights, shadows
// and reflections, rendered at low resolution to an ASCII image plus checksum.
var SCALE = 48; // image width; height is SCALE / 2

function Vec(x, y, z) { this.x = x; this.y = y; this.z = z; }
Vec.prototype.add = function (o) { return new Vec(this.x + o.x, this.y + o.y, this.z + o.z); };
Vec.prototype.sub = function (o) { return new Vec(this.x - o.x, this.y - o.y, this.z - o.z); };
Vec.prototype.scale = function (s) { return new Vec(this.x * s, this.y * s, this.z * s); };
Vec.prototype.dot = function (o) { return this.x * o.x + this.y * o.y + this.z * o.z; };
Vec.prototype.cross = function (o) {
  return new Vec(this.y * o.z - this.z * o.y, this.z * o.x - this.x * o.z, this.x * o.y - this.y * o.x);
};
Vec.prototype.length = function () { return Math.sqrt(this.dot(this)); };
Vec.prototype.norm = function () { var l = this.length(); return l === 0 ? this : this.scale(1 / l); };
Vec.prototype.mul = function (o) { return new Vec(this.x * o.x, this.y * o.y, this.z * o.z); };

function Ray(origin, dir) { this.origin = origin; this.dir = dir; }
Ray.prototype.at = function (t) { return this.origin.add(this.dir.scale(t)); };

function Material(color, diffuse, specular, reflect) {
  this.color = color; this.diffuse = diffuse; this.specular = specular; this.reflect = reflect;
}

function Sphere(center, radius, material) {
  this.center = center; this.radius = radius; this.material = material; this.kind = "sphere";
}
Sphere.prototype.intersect = function (ray) {
  var oc = ray.origin.sub(this.center);
  var b = oc.dot(ray.dir);
  var c = oc.dot(oc) - this.radius * this.radius;
  var disc = b * b - c;
  if (disc < 0) return -1;
  var sq = Math.sqrt(disc);
  var t = -b - sq;
  if (t > 1e-4) return t;
  t = -b + sq;
  return t > 1e-4 ? t : -1;
};
Sphere.prototype.normalAt = function (p) { return p.sub(this.center).scale(1 / this.radius); };

function Plane(normal, offset, material) {
  this.normal = normal.norm(); this.offset = offset; this.material = material; this.kind = "plane";
}
Plane.prototype.intersect = function (ray) {
  var denom = this.normal.dot(ray.dir);
  if (Math.abs(denom) < 1e-6) return -1;
  var t = -(this.normal.dot(ray.origin) + this.offset) / denom;
  return t > 1e-4 ? t : -1;
};
Plane.prototype.normalAt = function (p) { return this.normal; };

// Checkerboard plane: overrides material color by position.
function CheckerPlane(normal, offset, matA, matB) {
  Plane.call(this, normal, offset, matA);
  this.matB = matB;
  this.kind = "checker";
}
CheckerPlane.prototype = Object.create(Plane.prototype);
CheckerPlane.prototype.constructor = CheckerPlane;
CheckerPlane.prototype.materialAt = function (p) {
  var cx = Math.floor(p.x), cz = Math.floor(p.z);
  return ((cx + cz) & 1) === 0 ? this.material : this.matB;
};

function materialAt(obj, p) {
  return obj.materialAt ? obj.materialAt(p) : obj.material;
}

function Scene() {
  this.objects = [];
  this.lights = [];
  this.ambient = 0.1;
  this.stats = { rays: 0, shadowRays: 0, hits: {} };
}
Scene.prototype.add = function (o) { this.objects.push(o); return this; };
Scene.prototype.closest = function (ray) {
  var best = Infinity, hit = null;
  for (var i = 0; i < this.objects.length; i++) {
    var t = this.objects[i].intersect(ray);
    if (t > 0 && t < best) { best = t; hit = this.objects[i]; }
  }
  return hit ? { obj: hit, t: best } : null;
};
Scene.prototype.shadowed = function (p, toLight, dist) {
  this.stats.shadowRays++;
  var ray = new Ray(p, toLight);
  for (var i = 0; i < this.objects.length; i++) {
    var t = this.objects[i].intersect(ray);
    if (t > 0 && t < dist) return true;
  }
  return false;
};
Scene.prototype.trace = function (ray, depth) {
  this.stats.rays++;
  var h = this.closest(ray);
  if (!h) {
    var k = 0.5 * (ray.dir.y + 1);
    return new Vec(0.2 + 0.3 * k, 0.3 + 0.4 * k, 0.6 + 0.4 * k);
  }
  var kinds = this.stats.hits;
  kinds[h.obj.kind] = (kinds[h.obj.kind] || 0) + 1;
  var p = ray.at(h.t);
  var n = h.obj.normalAt(p);
  if (n.dot(ray.dir) > 0) n = n.scale(-1);
  var mat = materialAt(h.obj, p);
  var color = mat.color.scale(this.ambient);
  for (var i = 0; i < this.lights.length; i++) {
    var L = this.lights[i];
    var toL = L.pos.sub(p);
    var dist = toL.length();
    toL = toL.scale(1 / dist);
    if (this.shadowed(p, toL, dist)) continue;
    var lambert = n.dot(toL);
    if (lambert > 0) color = color.add(mat.color.mul(L.color).scale(lambert * mat.diffuse));
    var refl = toL.sub(n.scale(2 * toL.dot(n)));
    var spec = refl.dot(ray.dir);
    if (spec > 0) color = color.add(L.color.scale(Math.pow(spec, 20) * mat.specular));
  }
  if (depth < 3 && mat.reflect > 0) {
    var rdir = ray.dir.sub(n.scale(2 * ray.dir.dot(n))).norm();
    var rc = this.trace(new Ray(p, rdir), depth + 1);
    color = color.scale(1 - mat.reflect).add(rc.scale(mat.reflect));
  }
  return color;
};

function buildScene() {
  var s = new Scene();
  var red = new Material(new Vec(0.9, 0.2, 0.2), 0.8, 0.5, 0.2);
  var blue = new Material(new Vec(0.2, 0.3, 0.9), 0.7, 0.8, 0.4);
  var mirror = new Material(new Vec(0.9, 0.9, 0.9), 0.2, 1.0, 0.8);
  var white = new Material(new Vec(1, 1, 1), 0.9, 0.1, 0.1);
  var black = new Material(new Vec(0.1, 0.1, 0.1), 0.9, 0.1, 0.1);
  s.add(new Sphere(new Vec(-1.2, 1, 5), 1, red))
   .add(new Sphere(new Vec(1.3, 0.8, 6), 0.8, blue))
   .add(new Sphere(new Vec(0, 2.2, 8), 1.6, mirror))
   .add(new CheckerPlane(new Vec(0, 1, 0), 0, white, black))
   .add(new Plane(new Vec(0, 0, -1), 14, new Material(new Vec(0.5, 0.6, 0.5), 0.6, 0, 0)));
  for (var i = 0; i < 6; i++) {
    var a = i * Math.PI / 3;
    s.add(new Sphere(new Vec(Math.cos(a) * 3, 0.3, 7 + Math.sin(a) * 3), 0.3, i % 2 ? red : blue));
  }
  s.lights.push({ pos: new Vec(-4, 6, 0), color: new Vec(1, 1, 1) });
  s.lights.push({ pos: new Vec(5, 4, 2), color: new Vec(0.5, 0.4, 0.3) });
  return s;
}

function Camera(pos, lookAt, fov, w, h) {
  this.pos = pos;
  this.forward = lookAt.sub(pos).norm();
  this.right = new Vec(0, 1, 0).cross(this.forward).norm();
  this.up = this.forward.cross(this.right);
  this.w = w; this.h = h;
  this.scaleF = Math.tan(fov * Math.PI / 360);
}
Camera.prototype.rayFor = function (px, py) {
  var x = (2 * (px + 0.5) / this.w - 1) * this.scaleF * (this.w / this.h) * 0.5;
  var y = (1 - 2 * (py + 0.5) / this.h) * this.scaleF;
  var d = this.forward.add(this.right.scale(x)).add(this.up.scale(y)).norm();
  return new Ray(this.pos, d);
};

function clamp01(v) { return v < 0 ? 0 : v > 1 ? 1 : v; }

function render(w, h, samples) {
  var scene = buildScene();
  var cam = new Camera(new Vec(0, 1.5, -1), new Vec(0, 1, 6), 60, w, h);
  var shades = " .:-=+*#%@";
  var lines = [];
  var checksum = 0;
  for (var y = 0; y < h; y++) {
    var row = "";
    for (var x = 0; x < w; x++) {
      var acc = new Vec(0, 0, 0);
      for (var sy = 0; sy < samples; sy++) {
        for (var sx = 0; sx < samples; sx++) {
          var ray = cam.rayFor(x + (sx + 0.5) / samples - 0.5, y + (sy + 0.5) / samples - 0.5);
          acc = acc.add(scene.trace(ray, 0));
        }
      }
      var c = acc.scale(1 / (samples * samples));
      var r = Math.floor(clamp01(c.x) * 255), g = Math.floor(clamp01(c.y) * 255), b = Math.floor(clamp01(c.z) * 255);
      checksum = (Math.imul(checksum, 16777619) ^ ((r << 16) | (g << 8) | b)) >>> 0;
      var lum = 0.299 * r + 0.587 * g + 0.114 * b;
      row += shades.charAt(Math.min(9, Math.floor(lum / 25.6)));
    }
    lines.push(row);
  }
  var hits = scene.stats.hits;
  var kinds = Object.keys(hits).sort().map(function (k) { return k + ":" + hits[k]; }).join(",");
  return { image: lines.join("\n"), checksum: checksum, rays: scene.stats.rays, shadow: scene.stats.shadowRays, kinds: kinds };
}

var res = render(SCALE, SCALE >> 1, 3);
var art = 0;
for (var i = 0; i < res.image.length; i++) art = (art * 33 + res.image.charCodeAt(i)) % 1000000007;
console.log("checksum=" + res.checksum + " art=" + art + " rays=" + res.rays + " shadow=" + res.shadow + " " + res.kinds);
