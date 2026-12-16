// Number to string: every power of two (whose shortest form needs the interval below), subnormals, and many mixed doubles
var out=[];
for (var e=-1074;e<=1023;e++){var v=Math.pow(2,e);out.push(String(v),String(-v));}
for (var i=0;i<20000;i++){var r=((i*2654435761)%1000003)/1000003.123*Math.pow(10,(i%40)-20);out.push(String(r));out.push(String(r*1e300),String(r/1e300))}
out.push(String(5e-324),String(1.7976931348623157e308),String(0.1+0.2),String(123456789012345680000),String(-0));
var h=0;var s=out.join(",");for(var i=0;i<s.length;i++)h=(h*31+s.charCodeAt(i))|0;console.log(h,s.length);
console.log(String(Math.pow(2, -97)), String(Math.pow(2, -1074)), String(Math.pow(2, -1073)), String(Math.pow(2, 1023)), String(-Math.pow(2, -1022)));
