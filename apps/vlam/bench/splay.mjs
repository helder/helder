// splay (alloc)
import {bench} from './bench.mjs'

function benchSplay() {
	function Node(key, value) {
		this.key = key;
		this.value = value;
		this.left = null;
		this.right = null;
	}
	class SplayTree {
		constructor() { this.root = null; }
		splay(key) {
			if (this.root === null) return;
			const dummy = new Node(0, null);
			let left = dummy, right = dummy, current = this.root;
			while (true) {
				if (key < current.key) {
					if (current.left === null) break;
					if (key < current.left.key) {
						const tmp = current.left;
						current.left = tmp.right;
						tmp.right = current;
						current = tmp;
						if (current.left === null) break;
					}
					right.left = current;
					right = current;
					current = current.left;
				} else if (key > current.key) {
					if (current.right === null) break;
					if (key > current.right.key) {
						const tmp = current.right;
						current.right = tmp.left;
						tmp.left = current;
						current = tmp;
						if (current.right === null) break;
					}
					left.right = current;
					left = current;
					current = current.right;
				} else break;
			}
			left.right = current.left;
			right.left = current.right;
			current.left = dummy.right;
			current.right = dummy.left;
			this.root = current;
		}
		insert(key, value) {
			if (this.root === null) { this.root = new Node(key, value); return; }
			this.splay(key);
			if (this.root.key === key) return;
			const node = new Node(key, value);
			if (key > this.root.key) {
				node.left = this.root;
				node.right = this.root.right;
				this.root.right = null;
			} else {
				node.right = this.root;
				node.left = this.root.left;
				this.root.left = null;
			}
			this.root = node;
		}
		remove(key) {
			if (this.root === null) return null;
			this.splay(key);
			if (this.root.key !== key) return null;
			const removed = this.root;
			if (this.root.left === null) {
				this.root = this.root.right;
			} else {
				const right = this.root.right;
				this.root = this.root.left;
				this.splay(key);
				this.root.right = right;
			}
			return removed;
		}
	}

	let seed = 49734321;
	function nextRand() {
		seed = ((seed + 0x7ed55d16) + (seed << 12)) & 0xffffffff;
		seed = ((seed ^ 0xc761c23c) ^ (seed >>> 19)) & 0xffffffff;
		seed = ((seed + 0x165667b1) + (seed << 5)) & 0xffffffff;
		seed = ((seed + 0xd3a2646c) ^ (seed << 9)) & 0xffffffff;
		seed = ((seed + 0xfd7046c5) + (seed << 3)) & 0xffffffff;
		seed = ((seed ^ 0xb55a4f09) ^ (seed >>> 16)) & 0xffffffff;
		return (seed >>> 0) / 4294967296;
	}
	function payload(depth, tag) {
		if (depth === 0) return { arr: [0, 1, 2, 3], str: "leaf-" + tag };
		return { left: payload(depth - 1, tag), right: payload(depth - 1, tag) };
	}

	const tree = new SplayTree();
	const keys = [];
	for (let i = 0; i < 600; i++) {
		const k = nextRand();
		keys.push(k);
		tree.insert(k, payload(2, i & 15));
	}
	let hits = 0;
	for (let step = 0; step < 1200; step++) {
		const idx = step % keys.length;
		const removed = tree.remove(keys[idx]);
		if (removed !== null) hits++;
		const k = nextRand();
		keys[idx] = k;
		tree.insert(k, payload(2, step & 15));
	}
	return hits;
}

bench('splay', benchSplay)
