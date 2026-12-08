package helder.engine.ui.draw;

import helder.platform.headless.Inspector;
import helder.engine.ui.Page;
import helder.engine.ui.access.Role;

// A window's document as a headless run and a scenario's steps see it
// (helder.tools.headless): each element its accessibility tree has (Page's,
// DocumentAccess), where it is in the window, its role, name, value and
// states; a text a Label's. No pop-up menus yet (the top layer's, later).
class PageInspector implements Inspector {
	final page:Page;

	public function new(page:Page)
		this.page = page;

	public function nodes():Array<InspectedNode> {
		var out:Array<InspectedNode> = [], t = page.accessTree();
		var parents = t.parents(), made = new Map<Int, InspectedNode>();
		for (id in t.order) {
			if (id == t.root) continue;
			var a = t.nodes.get(id), up = parents.get(id), p = up == null ? null : made.get(up);
			var role = a.role.aria(), text = a.role == Role.Label;
			var n:InspectedNode = {
				id: id,
				parent: p == null ? 0 : p.id,
				depth: p == null ? 0 : p.depth + 1,
				tag: a.scrolls ? "scroll" : role,
				path: (p == null ? "" : p.path + "/") + role,
				role: role,
				label: text || a.name == "" ? null : a.name,
				identifier: a.identifier,
				text: text ? a.name : null,
				value: a.value,
				checked: a.checked,
				selected: a.selected,
				posInSet: a.posInSet,
				setSize: a.setSize,
				disabled: a.disabled,
				x: a.x,
				y: a.y,
				width: a.width,
				height: a.height,
				opacity: 1,
				fill: null,
				color: null,
				hover: false,
				press: false,
				focus: t.focus == id,
				transitioning: false
			};
			made.set(id, n);
			out.push(n);
		}
		return out;
	}

	public function menuPick(id:Null<Int>, label:Null<String>):Null<String>
		return "no pop-up menu is open";

	public function menuCancel():Bool
		return false;
}
