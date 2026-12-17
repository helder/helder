var a=[1,2]; a["-1"]=3; console.log(a["-1"], a[-1]);
var b=[1,2]; b[-1]=4; console.log(b["-1"], b[-1], Object.keys(b).join());
var c=[1,2]; c[1.5]=5; console.log(c[1.5], c["1.5"]);
var k=-1; var d=[1]; d[k]=6; console.log(d[k], d["-1"]);
