// deltablue (classic)
import {bench} from './bench.mjs'

function benchDeltaBlue() {
	const NONE = 0, BACKWARD = 1, FORWARD = 2;
	class Variable {
		constructor(name, val) {
			this.name = name;
			this.value = val;
			this.constraints = [];
			this.determinedBy = null;
			this.mark = 0;
			this.walkStrength = 6;
		}
		addConstraint(c) { this.constraints.push(c); }
	}
	class Constraint {
		constructor(strength) { this.strength = strength; }
		isSatisfied() { return false; }
		execute() {}
		output() { return null; }
		markInputs(mark) {}
		inputsKnown(mark) { return true; }
		recalculate() {}
	}
	class UnaryConstraint extends Constraint {
		constructor(v, strength) {
			super(strength);
			this.myOutput = v;
			this.satisfied = true;
			v.addConstraint(this);
			v.determinedBy = this;
			v.walkStrength = strength;
		}
		isSatisfied() { return this.satisfied; }
		output() { return this.myOutput; }
		recalculate() { this.myOutput.walkStrength = this.strength; }
	}
	class EditConstraint extends UnaryConstraint {
		constructor(v, s) { super(v, s); }
		execute() {}
	}
	class BinaryConstraint extends Constraint {
		constructor(v1, v2, strength) {
			super(strength);
			this.v1 = v1;
			this.v2 = v2;
			this.direction = FORWARD;
			v1.addConstraint(this);
			v2.addConstraint(this);
			v2.determinedBy = this;
		}
		isSatisfied() { return this.direction !== NONE; }
		output() { return this.direction === FORWARD ? this.v2 : this.v1; }
		input() { return this.direction === FORWARD ? this.v1 : this.v2; }
		markInputs(mark) { this.input().mark = mark; }
		recalculate() {
			const ihn = this.input(), out = this.output();
			out.walkStrength = ihn.walkStrength < this.strength ? this.strength : ihn.walkStrength;
			this.execute();
		}
	}
	class EqualityConstraint extends BinaryConstraint {
		constructor(v1, v2, s) { super(v1, v2, s); this.execute(); }
		execute() { this.output().value = this.input().value; }
	}
	class ScaleConstraint extends BinaryConstraint {
		constructor(src, scale, offset, dst, s) {
			super(src, dst, s);
			this.scale = scale;
			this.offset = offset;
			this.execute();
		}
		execute() {
			if (this.direction === FORWARD) this.v2.value = this.v1.value * this.scale.value + this.offset.value;
			else this.v1.value = (this.v2.value - this.offset.value) / this.scale.value;
		}
	}

	function extractPlan(sources) {
		const todo = sources.slice();
		const plan = [];
		const mark = 1;
		while (todo.length > 0) {
			const c = todo.pop();
			const out = c.output();
			if (out.mark !== mark) {
				plan.push(c);
				out.mark = mark;
				const cs = out.constraints;
				for (let i = 0; i < cs.length; i++) {
					const d = cs[i];
					if (d !== c && d.isSatisfied() && d.output() !== out) todo.push(d);
				}
			}
		}
		return plan;
	}

	let sum = 0;
	for (let iter = 0; iter < 60; iter++) {
		const n = 80;
		let prev = null, first = null, last = null;
		for (let i = 0; i <= n; i++) {
			const v = new Variable("v" + i, i);
			if (prev !== null) new EqualityConstraint(prev, v, 0);
			if (i === 0) first = v;
			if (i === n) last = v;
			prev = v;
		}
		const edit = new EditConstraint(first, 1);
		const plan = extractPlan([edit]);
		for (let k = 0; k < 40; k++) {
			first.value = k + iter;
			for (let j = 0; j < plan.length; j++) plan[j].execute();
			sum += last.value;
		}
		const scale = new Variable("scale", 10);
		const offset = new Variable("offset", 1000);
		const srcs = [], dsts = [];
		for (let i = 0; i < 40; i++) {
			const src = new Variable("s" + i, i);
			const dst = new Variable("d" + i, i);
			srcs.push(src);
			dsts.push(dst);
			new ScaleConstraint(src, scale, offset, dst, 0);
		}
		const edits = srcs.map((s) => new EditConstraint(s, 1));
		const plan2 = extractPlan(edits);
		for (let k = 0; k < 20; k++) {
			for (let i = 0; i < srcs.length; i++) srcs[i].value = i + k;
			for (let j = 0; j < plan2.length; j++) plan2[j].execute();
			sum += dsts[dsts.length - 1].value;
		}
	}
	return sum;
}

bench('deltablue', benchDeltaBlue)
