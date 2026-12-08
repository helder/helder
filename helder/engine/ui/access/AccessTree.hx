package helder.engine.ui.access;

// The accessibility tree of a window (AccessKit's model): the nodes
// assistive technology sees, its document's elements (DocumentAccess's
// parts) under a group of the window's size; the items' places in their
// sets and the tables' rows and cells counted. changes() gives what
// changed since another tree: the incremental update an adapter applies.
class AccessTree {
	public final root:Int;
	// the focused node's id (0: none)
	public final focus:Int;
	public final nodes:Map<Int, AccessNode> = [];
	// the ids in tree order
	public final order:Array<Int> = [];

	static var nextId = 1;

	static var pageRoot = 0;

	function new(page:{width:Float, height:Float, parts:Array<AccessNode>, focus:Int}) {
		if (pageRoot == 0) pageRoot = nextId++;
		var top:AccessNode = {id: pageRoot, role: Group, width: page.width, height: page.height};
		root = top.id;
		nodes.set(top.id, top);
		order.push(top.id);
		var inner = new Map<Int, Bool>();
		for (p in page.parts) for (c in p.children) inner.set(c, true);
		for (p in page.parts) {
			if (!inner.exists(p.id)) top.children.push(p.id);
			nodes.set(p.id, p);
			order.push(p.id);
		}
		focus = nodes.exists(page.focus) ? page.focus : 0;
		counted();
	}

	// the items' places in their sets, the tables' rows and cells
	function counted() {
		for (id in order) {
			var a = nodes.get(id);
			if (a.role == Table) table(a);
			// (siblings of a kind: a set; a tree's by level, a run of them)
			var kids = a.children;
			var i = 0;
			while (i < kids.length) {
				var k = nodes.get(kids[i]), kind = setKind(k.role);
				if (kind == 0) {
					i++;
					continue;
				}
				var run = [k], j = i + 1;
				while (j < kids.length && setKind(nodes.get(kids[j]).role) == kind)
					run.push(nodes.get(kids[j++]));
				if (kind == 4) {
					// (each level's items between the items above it)
					for (x in 0...run.length) {
						var lv = run[x].level ?? 1, pos = 0, size = 0, seen = false;
						for (y in 0...run.length) {
							var l = run[y].level ?? 1;
							if (l < lv) {
								if (seen) break;
								pos = size = 0;
								continue;
							}
							if (l != lv) continue;
							size++;
							if (y <= x) pos = size;
							if (y == x) seen = true;
						}
						run[x].posInSet = pos;
						run[x].setSize = size;
					}
				} else
					for (x in 0...run.length) {
						// (given by its element: aria-posinset and aria-setsize)
						if (run[x].setSize > 0) continue;
						run[x].posInSet = x + 1;
						run[x].setSize = run.length;
					}
				i = j;
			}
		}
	}

	// (the roles counted as one set: 0, none)
	static function setKind(r:Role):Int
		return switch r {
			case ListItem | ListBoxOption: 1;
			case Tab: 2;
			case RadioButton: 3;
			case TreeItem: 4;
			case MenuItem | MenuItemCheckBox | MenuItemRadio: 5;
			case _: 0;
		}

	// a table's rows (below it, not in another table) and their cells
	function table(t:AccessNode) {
		var rows = tableRows(t.id);
		var cols = 0;
		for (i in 0...rows.length) {
			rows[i].rowIndex = i;
			var cells = rowCells(rows[i].id);
			for (j in 0...cells.length) {
				cells[j].rowIndex = i;
				cells[j].colIndex = j;
			}
			if (cells.length > cols) cols = cells.length;
		}
		t.rowCount = rows.length;
		t.colCount = cols;
	}

	// (the nodes of a kind below one, not inside another table or row)
	function find(id:Int, want:Role->Bool, out:Array<AccessNode>):Array<AccessNode> {
		for (k in nodes.get(id).children) {
			var c = nodes.get(k);
			if (want(c.role)) out.push(c) else if (c.role != Table && c.role != Row) find(k, want, out);
		}
		return out;
	}

	// a table's rows, in order
	public function tableRows(id:Int):Array<AccessNode>
		return find(id, r -> r == Row, []);

	// a row's cells (its column headers' too), in order
	public function rowCells(id:Int):Array<AccessNode>
		return find(id, r -> r == Cell || r == ColumnHeader, []);

	// a table's cell at a row and column (null: none)
	public function cellAt(table:Int, row:Int, col:Int):Null<AccessNode> {
		var rows = tableRows(table);
		if (row < 0 || row >= rows.length) return null;
		var cells = rowCells(rows[row].id);
		return col >= 0 && col < cells.length ? cells[col] : null;
	}

	// a column's header (null: none): the first row's cell there, when a ColumnHeader
	public function columnHeader(table:Int, col:Int):Null<AccessNode> {
		for (r in tableRows(table)) {
			var cells = rowCells(r.id);
			if (col < cells.length && cells[col].role == ColumnHeader) return cells[col];
		}
		return null;
	}

	// the parent of each node (the root's: 0)
	public function parents():Map<Int, Int> {
		var out = new Map<Int, Int>();
		for (id in order)
			for (k in nodes.get(id).children)
				out.set(k, id);
		return out;
	}

	// the node of an id's nearest ancestor of a role (0: none)
	public function ancestor(id:Int, role:Role, ?parents:Map<Int, Int>):Int {
		var p = parents ?? this.parents();
		var at = p.get(id);
		while (at != null) {
			if (nodes.get(at).role == role) return at;
			at = p.get(at);
		}
		return 0;
	}

	// A tree of parts alone (a window's document's, Page's): its root a group the window's size, the parts
	// that are no part's child under it; focus: the focused part's id (0: none)
	public static function ofParts(width:Float, height:Float, parts:Array<AccessNode>, focus:Int):AccessTree
		return new AccessTree({width: width, height: height, parts: parts, focus: focus});

	// An id for what is no Node (Node.accessParts'), unique in a program.
	public static function newId():Int
		return nextId++;

	// what changed since prev (null: everything): the nodes new or changed,
	// the ids gone, the root and the focus
	public function changes(prev:Null<AccessTree>):AccessChanges {
		var changed = [], removed = [];
		for (id in order) {
			var a = nodes.get(id), b = prev == null ? null : prev.nodes.get(id);
			if (b == null || !a.equals(b)) changed.push(a);
		}
		if (prev != null)
			for (id in prev.order)
				if (!nodes.exists(id)) removed.push(id);
		return {nodes: changed, removed: removed, root: root, focus: focus};
	}

	// what the live regions say since prev: each one there before whose text
	// changed, its new text (what was added at its end, when it grew)
	public function announcements(prev:Null<AccessTree>):Array<{id:Int, text:String, live:Live}> {
		var out = [];
		if (prev == null) return out;
		for (id in order) {
			var a = nodes.get(id);
			if (a.live == Off) continue;
			var b = prev.nodes.get(id);
			if (b == null || b.liveText == a.liveText || a.liveText == null || a.liveText == "") continue;
			var old = b.liveText ?? "", text = a.liveText;
			if (old != "" && StringTools.startsWith(text, old)) text = StringTools.trim(text.substr(old.length));
			if (text != "") out.push({id: id, text: text, live: a.live});
		}
		return out;
	}

	// changes as JSON (the browser adapter's update): null when nothing changed
	public function changesJson(prev:Null<AccessTree>):Null<String> {
		var c = changes(prev);
		if (prev != null && c.nodes.length == 0 && c.removed.length == 0 && c.focus == prev.focus) return null;
		return haxe.Json.stringify({
			full: prev == null,
			root: c.root,
			focus: c.focus,
			nodes: [for (n in c.nodes) n.toJson()],
			removed: c.removed
		});
	}
}

@:structInit class AccessChanges {
	public var nodes:Array<AccessNode>;
	public var removed:Array<Int>;
	public var root:Int;
	public var focus:Int;
}
