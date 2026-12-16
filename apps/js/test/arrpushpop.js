function f(n){ var a=[], s=0; for(var i=0;i<n;i++){ a.push(i); a.push(i*0.5); a.push("x"+(i&3)); if(i%3==0){ var v=a.pop(); s+=typeof v=="string"?v.length:v; } } while(a.length) { var v=a.pop(); s+= typeof v=="number"?v:1; } var h=[1,,3]; h.length=5; s+= String(h.pop())+h.pop()+h.length; var e=[]; s+=String(e.pop()); return s; }
var r; for(var k=0;k<200;k++) r=f(300); console.log(r);
var o={push:function(x){return 42;}}; console.log(o.push(1));
var arr=[1,2]; Array.prototype.push2=1; arr.push=function(){return -1}; console.log(arr.push(3), arr.length);
