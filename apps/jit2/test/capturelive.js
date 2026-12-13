function render() {
  var out = [];
  for (var y = 0; y < 3; y++) {
    var row = y * 10;
    out.push(function () { return row; });
  }
  var acc = 0;
  for (var i = 0; i < out.length; i++) acc += out[i]();
  return acc;
}
function make() { var hidden = 5; var get = function () { return hidden; }; return get; }
console.log(render(), make()());
