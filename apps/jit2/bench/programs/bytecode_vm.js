// A small stack-based bytecode VM. Programs are written in a textual assembly,
// assembled (with labels) into numeric code, then interpreted with a switch loop.
var SCALE = 30;

var OP = {
  PUSH: 0, LOAD: 1, STORE: 2, ADD: 3, SUB: 4, MUL: 5, DIV: 6, MOD: 7,
  LT: 8, EQ: 9, JMP: 10, JZ: 11, CALL: 12, RET: 13, POP: 14, DUP: 15,
  ALOAD: 16, ASTORE: 17, NEWARR: 18, PRINT: 19, HALT: 20, GLOAD: 21, GSTORE: 22
};
var OPNAMES = [];
for (var k in OP) OPNAMES[OP[k]] = k;

function Assembler() {
  this.code = [];
  this.labels = {};
  this.fixups = [];
}
Assembler.prototype.emit = function (op, arg) {
  this.code.push(op);
  if (arg !== undefined) this.code.push(arg);
};
Assembler.prototype.assemble = function (text) {
  var lines = text.split("\n");
  for (var i = 0; i < lines.length; i++) {
    var line = lines[i];
    var hash = line.indexOf("#");
    if (hash >= 0) line = line.substring(0, hash);
    line = line.trim();
    if (line.length === 0) continue;
    if (line.charCodeAt(line.length - 1) === 58) { // ':'
      this.labels[line.substring(0, line.length - 1)] = this.code.length;
      continue;
    }
    var parts = line.split(" ").filter(function (p) { return p.length > 0; });
    var name = parts[0].toUpperCase();
    var op = OP[name];
    if (op === undefined) throw new Error("unknown opcode " + name + " on line " + (i + 1));
    if (parts.length > 1) {
      var a = parts[1];
      var c0 = a.charCodeAt(0);
      if ((c0 >= 48 && c0 <= 57) || c0 === 45) {
        this.emit(op, parseInt(a, 10));
      } else {
        this.code.push(op);
        this.fixups.push({ at: this.code.length, label: a });
        this.code.push(-1);
      }
    } else {
      this.emit(op);
    }
  }
  return this;
};
Assembler.prototype.link = function () {
  for (var f = 0; f < this.fixups.length; f++) {
    var fx = this.fixups[f];
    var target = this.labels[fx.label];
    if (target === undefined) throw new Error("undefined label " + fx.label);
    this.code[fx.at] = target;
  }
  return this.code;
};

function Frame(ret, base) { this.ret = ret; this.base = base; }

function VM(code, nglobals) {
  this.code = code;
  this.stack = [];
  this.frames = [];
  this.globals = new Array(nglobals);
  for (var i = 0; i < nglobals; i++) this.globals[i] = 0;
  this.output = [];
  this.steps = 0;
}

VM.prototype.run = function (entry) {
  var code = this.code, stack = this.stack, frames = this.frames, globals = this.globals;
  var pc = entry, base = 0, a, b, steps = 0;
  frames.push(new Frame(-1, 0));
  for (;;) {
    steps++;
    var op = code[pc++];
    switch (op) {
      case 0: stack.push(code[pc++]); break;
      case 1: stack.push(stack[base + code[pc++]]); break;
      case 2: stack[base + code[pc++]] = stack.pop(); break;
      case 3: b = stack.pop(); a = stack.pop(); stack.push((a + b) | 0); break;
      case 4: b = stack.pop(); a = stack.pop(); stack.push((a - b) | 0); break;
      case 5: b = stack.pop(); a = stack.pop(); stack.push(Math.imul(a, b)); break;
      case 6: b = stack.pop(); a = stack.pop();
        if (b === 0) throw new Error("VM: divide by zero at pc " + (pc - 1));
        stack.push((a / b) | 0); break;
      case 7: b = stack.pop(); a = stack.pop(); stack.push(a % b); break;
      case 8: b = stack.pop(); a = stack.pop(); stack.push(a < b ? 1 : 0); break;
      case 9: b = stack.pop(); a = stack.pop(); stack.push(a === b ? 1 : 0); break;
      case 10: pc = code[pc]; break;
      case 11: if (stack.pop() === 0) pc = code[pc]; else pc++; break;
      case 12: { // CALL target ; nargs is first word at target
        var target = code[pc++];
        var nargs = code[target];
        var nlocals = code[target + 1];
        frames.push(new Frame(pc, base));
        base = stack.length - nargs;
        for (var l = nargs; l < nlocals; l++) stack.push(0);
        pc = target + 2;
        break;
      }
      case 13: { // RET: return top of stack
        var rv = stack.pop();
        var fr = frames.pop();
        stack.length = base;
        if (fr.ret < 0) { this.steps += steps; return rv; }
        stack.push(rv);
        pc = fr.ret;
        base = fr.base;
        break;
      }
      case 14: stack.pop(); break;
      case 15: stack.push(stack[stack.length - 1]); break;
      case 16: b = stack.pop(); a = stack.pop(); stack.push(a[b]); break;
      case 17: { var v = stack.pop(); b = stack.pop(); a = stack.pop(); a[b] = v; break; }
      case 18: { var n = stack.pop(); var arr = []; for (var q = 0; q < n; q++) arr.push(0); stack.push(arr); break; }
      case 19: this.output.push(stack.pop()); break;
      case 20: this.steps += steps; return stack.length ? stack[stack.length - 1] : 0;
      case 21: stack.push(globals[code[pc++]]); break;
      case 22: globals[code[pc++]] = stack.pop(); break;
      default:
        throw new Error("VM: bad opcode " + op + " (" + OPNAMES[op] + ") at " + (pc - 1));
    }
  }
};

// Programs: entry calls functions; each function begins with "nargs nlocals" words.
function buildSource(n) {
  var src = [];
  src.push(
    "main:",
    "  push " + n, "  call sieve", "  print",
    "  push " + (n * 2), "  call fibloop", "  print",
    "  push " + (16 + (n % 5)), "  call fibrec", "  print",
    "  push 1071", "  push " + (n * 7 + 3), "  call gcd", "  print",
    "  push " + n, "  call collatz", "  print",
    "  halt"
  );
  return src.join("\n");
}

// Function headers (nargs, nlocals) are raw words, so functions are described
// separately and their headers inserted by buildProgram.
function fn(name, nargs, nlocals, body) {
  return { name: name, nargs: nargs, nlocals: nlocals, body: body };
}

var FUNCS = [
  fn("sieve", 1, 5, [
    "load 0", "newarr", "store 1",          // flags = new array(n)
    "push 2", "store 2",                    // i = 2
    "push 0", "store 4",                    // count = 0
    "s_outer:", "load 2", "load 0", "lt", "jz s_done",
    "load 1", "load 2", "aload", "jz s_prime", "jmp s_next",
    "s_prime:", "load 4", "push 1", "add", "store 4",
    "load 2", "load 2", "mul", "store 3",
    "s_inner:", "load 3", "load 0", "lt", "jz s_next",
    "load 1", "load 3", "push 1", "astore",
    "load 3", "load 2", "add", "store 3", "jmp s_inner",
    "s_next:", "load 2", "push 1", "add", "store 2", "jmp s_outer",
    "s_done:", "load 4", "ret"
  ]),
  fn("fibloop", 1, 4, [
    "push 0", "store 1", "push 1", "store 2",
    "f_loop:", "load 0", "push 0", "eq", "jz f_body", "load 1", "ret",
    "f_body:", "load 1", "load 2", "add", "store 3",
    "load 2", "store 1", "load 3", "store 2",
    "load 0", "push 1", "sub", "store 0", "jmp f_loop"
  ]),
  fn("fibrec", 1, 1, [
    "load 0", "push 2", "lt", "jz r_rec", "load 0", "ret",
    "r_rec:", "load 0", "push 1", "sub", "call fibrec",
    "load 0", "push 2", "sub", "call fibrec", "add", "ret"
  ]),
  fn("gcd", 2, 2, [
    "load 1", "push 0", "eq", "jz g_rec", "load 0", "ret",
    "g_rec:", "load 1", "load 0", "load 1", "mod", "call gcd", "ret"
  ]),
  fn("collatz", 1, 4, [
    "push 0", "store 3",                       // total steps
    "c_outer:", "load 0", "push 1", "lt", "jz c_go", "load 3", "ret",
    "c_go:", "load 0", "store 1", "push 0", "store 2",
    "c_inner:", "load 1", "push 1", "eq", "jz c_step", "jmp c_next",
    "c_step:", "load 1", "push 2", "mod", "jz c_even",
    "load 1", "push 3", "mul", "push 1", "add", "store 1", "jmp c_cnt",
    "c_even:", "load 1", "push 2", "div", "store 1",
    "c_cnt:", "load 2", "push 1", "add", "store 2", "jmp c_inner",
    "c_next:", "load 3", "load 2", "add", "store 3",
    "load 0", "push 1", "sub", "store 0", "jmp c_outer"
  ])
];

function buildProgram(n) {
  var asm = new Assembler();
  asm.assemble(buildSource(n));
  for (var f = 0; f < FUNCS.length; f++) {
    var F = FUNCS[f];
    asm.labels[F.name] = asm.code.length;
    asm.code.push(F.nargs, F.nlocals);
    asm.assemble(F.body.join("\n"));
  }
  return asm.link();
}

function disassembleLength(code) {
  var count = 0, pc = 0;
  var withArg = [0, 1, 2, 10, 11, 12, 21, 22];
  while (pc < code.length) {
    var op = code[pc];
    count++;
    pc += withArg.indexOf(op) >= 0 ? 2 : 1;
  }
  return count;
}

function main() {
  var total = 0, steps = 0, outputs = [];
  for (var round = 0; round < SCALE; round++) {
    var n = 2000 + round * 37;
    var code;
    try {
      code = buildProgram(n);
    } catch (e) {
      console.log("assembly failed: " + e.message);
      return;
    }
    var vm = new VM(code, 4);
    vm.run(0);
    steps += vm.steps;
    for (var i = 0; i < vm.output.length; i++) total = (total * 31 + vm.output[i]) | 0;
    if (round === SCALE - 1) outputs = vm.output;
    total = (total + disassembleLength(code)) | 0;
  }
  // Error path: a program that divides by zero.
  var bad = new Assembler().assemble("push 1\npush 0\ndiv\nhalt").link();
  var caught = "none";
  try { new VM(bad, 0).run(0); } catch (e) { caught = e.message; }
  return "out=" + outputs.join(",") + " steps=" + steps + " hash=" + total + " err=" + caught;
}

console.log(main());
