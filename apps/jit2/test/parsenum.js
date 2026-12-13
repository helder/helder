var xs = ["2.5x", "  -0", "-.5e3q", "1e", "1e+", "1.e2", ".", "+.e1", "Infinityx", "-Infinity", "0x10", "abc", "", "  12  ", "1.7976931348623159e308", "5e-324", "0.1"];
var out = [];
for (var i = 0; i < xs.length; i++) out.push(String(1 / parseFloat(xs[i]) < 0 ? "-" : "") + parseFloat(xs[i]));
console.log(out.join(" "));
var ys = [["42px"], ["  -0x1F"], ["0x"], ["z", 36], ["Zz", 36], ["101", 2], ["777", 8], ["-0"], ["9007199254740993"], ["123456789012345678901234567890"], ["10", 1], ["10", 37], ["ff", 16], ["0x10", 10], ["v1", 32], ["12", 0], ["  +7"]];
out = [];
for (var i = 0; i < ys.length; i++) { var v = parseInt(ys[i][0], ys[i][1]); out.push((1 / v < 0 ? "-" : "") + v); }
console.log(out.join(" "));
