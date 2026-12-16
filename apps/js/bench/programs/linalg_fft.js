// Numerical kernels in ordinary style: a Matrix class with LU decomposition
// (partial pivoting), solve, determinant and inverse check; and a recursive
// radix-2 FFT on Complex objects used for polynomial multiplication, checked
// against direct convolution.
var SCALE = 60; // matrix size

var seed = 31337;
function rand() { seed = (Math.imul(seed, 1664525) + 1013904223) >>> 0; return seed / 4294967296; }

function Matrix(rows, cols) {
  this.rows = rows; this.cols = cols;
  this.data = [];
  for (var i = 0; i < rows; i++) {
    var r = new Array(cols);
    for (var j = 0; j < cols; j++) r[j] = 0;
    this.data.push(r);
  }
}
Matrix.random = function (n) {
  var m = new Matrix(n, n);
  for (var i = 0; i < n; i++) for (var j = 0; j < n; j++) m.data[i][j] = rand() * 2 - 1 + (i === j ? n * 0.1 : 0);
  return m;
};
Matrix.identity = function (n) {
  var m = new Matrix(n, n);
  for (var i = 0; i < n; i++) m.data[i][i] = 1;
  return m;
};
Matrix.prototype.clone = function () {
  var m = new Matrix(this.rows, this.cols);
  for (var i = 0; i < this.rows; i++) m.data[i] = this.data[i].slice();
  return m;
};
Matrix.prototype.mul = function (o) {
  if (this.cols !== o.rows) throw new Error("dimension mismatch");
  var m = new Matrix(this.rows, o.cols);
  for (var i = 0; i < this.rows; i++) {
    var a = this.data[i], out = m.data[i];
    for (var k = 0; k < this.cols; k++) {
      var aik = a[k], b = o.data[k];
      for (var j = 0; j < o.cols; j++) out[j] += aik * b[j];
    }
  }
  return m;
};

function LU(matrix) {
  var n = matrix.rows;
  var a = matrix.clone().data;
  var perm = [];
  for (var i = 0; i < n; i++) perm.push(i);
  var sign = 1;
  for (var k = 0; k < n; k++) {
    var p = k, max = Math.abs(a[k][k]);
    for (var r = k + 1; r < n; r++) {
      var v = Math.abs(a[r][k]);
      if (v > max) { max = v; p = r; }
    }
    if (max < 1e-12) throw new Error("singular matrix at column " + k);
    if (p !== k) {
      var tmp = a[p]; a[p] = a[k]; a[k] = tmp;
      var tp = perm[p]; perm[p] = perm[k]; perm[k] = tp;
      sign = -sign;
    }
    var pivot = a[k][k], rowK = a[k];
    for (var i2 = k + 1; i2 < n; i2++) {
      var row = a[i2];
      var f = row[k] / pivot;
      row[k] = f;
      for (var j = k + 1; j < n; j++) row[j] -= f * rowK[j];
    }
  }
  this.n = n; this.a = a; this.perm = perm; this.sign = sign;
}
LU.prototype.determinant = function () {
  var d = this.sign;
  for (var i = 0; i < this.n; i++) d *= this.a[i][i];
  return d;
};
LU.prototype.solve = function (b) {
  var n = this.n, a = this.a, x = new Array(n);
  for (var i = 0; i < n; i++) {
    var s = b[this.perm[i]];
    for (var j = 0; j < i; j++) s -= a[i][j] * x[j];
    x[i] = s;
  }
  for (var i2 = n - 1; i2 >= 0; i2--) {
    var s2 = x[i2];
    for (var j2 = i2 + 1; j2 < n; j2++) s2 -= a[i2][j2] * x[j2];
    x[i2] = s2 / a[i2][i2];
  }
  return x;
};
LU.prototype.inverse = function () {
  var inv = new Matrix(this.n, this.n);
  for (var c = 0; c < this.n; c++) {
    var e = [];
    for (var i = 0; i < this.n; i++) e.push(i === c ? 1 : 0);
    var col = this.solve(e);
    for (var r = 0; r < this.n; r++) inv.data[r][c] = col[r];
  }
  return inv;
};

function Complex(re, im) { this.re = re; this.im = im; }
Complex.prototype.add = function (o) { return new Complex(this.re + o.re, this.im + o.im); };
Complex.prototype.sub = function (o) { return new Complex(this.re - o.re, this.im - o.im); };
Complex.prototype.mul = function (o) { return new Complex(this.re * o.re - this.im * o.im, this.re * o.im + this.im * o.re); };

function fft(xs, invert) {
  var n = xs.length;
  if (n === 1) return [xs[0]];
  var even = [], odd = [];
  for (var i = 0; i < n; i += 2) { even.push(xs[i]); odd.push(xs[i + 1]); }
  var E = fft(even, invert), O = fft(odd, invert);
  var out = new Array(n);
  var ang = (invert ? -2 : 2) * Math.PI / n;
  for (var k = 0; k < n / 2; k++) {
    var w = new Complex(Math.cos(ang * k), Math.sin(ang * k));
    var t = w.mul(O[k]);
    out[k] = E[k].add(t);
    out[k + n / 2] = E[k].sub(t);
  }
  return out;
}

function polyMulFFT(a, b) {
  var size = 1;
  while (size < a.length + b.length) size <<= 1;
  var fa = [], fb = [];
  for (var i = 0; i < size; i++) {
    fa.push(new Complex(i < a.length ? a[i] : 0, 0));
    fb.push(new Complex(i < b.length ? b[i] : 0, 0));
  }
  var A = fft(fa, false), B = fft(fb, false);
  var C = A.map(function (x, i) { return x.mul(B[i]); });
  var c = fft(C, true);
  var res = [];
  for (var j = 0; j < a.length + b.length - 1; j++) res.push(Math.round(c[j].re / size));
  return res;
}

function polyMulDirect(a, b) {
  var res = [];
  for (var i = 0; i < a.length + b.length - 1; i++) res.push(0);
  for (var x = 0; x < a.length; x++) for (var y = 0; y < b.length; y++) res[x + y] += a[x] * b[y];
  return res;
}

function main() {
  var detSum = 0, resid = 0, invErr = 0, singular = 0;
  for (var t = 0; t < 6; t++) {
    var M = Matrix.random(SCALE);
    var lu = new LU(M);
    detSum += Math.log(Math.abs(lu.determinant()));
    var b = [];
    for (var i = 0; i < SCALE; i++) b.push(rand());
    var x = lu.solve(b);
    for (var r = 0; r < SCALE; r++) {
      var s = 0;
      for (var c = 0; c < SCALE; c++) s += M.data[r][c] * x[c];
      resid = Math.max(resid, Math.abs(s - b[r]));
    }
    var P = M.mul(lu.inverse());
    for (var d = 0; d < SCALE; d++) invErr = Math.max(invErr, Math.abs(P.data[d][d] - 1));
  }
  var sing = new Matrix(3, 3);
  sing.data = [[1, 2, 3], [2, 4, 6], [1, 1, 1]];
  try { new LU(sing); } catch (e) { singular++; }

  var mismatch = 0, coefSum = 0;
  for (var round = 0; round < 8; round++) {
    var pa = [], pb = [];
    for (var k = 0; k < SCALE * 4; k++) { pa.push(Math.floor(rand() * 100)); pb.push(Math.floor(rand() * 100)); }
    var f = polyMulFFT(pa, pb), g = polyMulDirect(pa, pb);
    for (var q = 0; q < g.length; q++) { if (f[q] !== g[q]) mismatch++; coefSum = (coefSum + g[q]) % 1000000007; }
  }
  return "logdet=" + detSum.toFixed(4) + " resid<1e-9:" + (resid < 1e-9) + " invErr<1e-9:" + (invErr < 1e-9) +
    " singular=" + singular + " fftMismatch=" + mismatch + " coef=" + coefSum;
}

console.log(main());
