// JSON.stringify of an object whose index keys are elements of its dictionary
var o = {length:3,0:"a",1:"b",2:"c"}; delete o[2]; console.log(JSON.stringify(o), Object.keys(o).join()); var p = {0:"a",1:"b",2:"c"}; delete p[2]; console.log(JSON.stringify(p)); var q = {x:1, 0:"a",1:"b"}; delete q["1"]; console.log(JSON.stringify(q), q[0]);
