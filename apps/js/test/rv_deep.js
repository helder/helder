function leaf(a,b,c,d,e,f,g,h,i,j,k,l,m,n,o,p,q,r,s,t,u,v,w,x,y,z,a1,b1,c1,d1,e1,f1,g1,h1,i1,j1,k1,l1,m1,n1) { return a + n1; }
function mid(x) { return leaf(x,2,3,4,5,6,7,8,9,10,11,12,13,14,15,16,17,18,19,20,21,22,23,24,25,26,27,28,29,30,31,32,33,34,35,36,37,38,39,40); }
function rec(n) { return n === 0 ? mid(1) : rec(n - 1) + mid(n); }
var ok = 0;
for (var i = 0; i < 50; i++) ok += rec(10);
try { rec(1e7); } catch (e) { console.log("caught", e instanceof RangeError); }
console.log(ok);
