import helder.engine.css.CssUrl;
import helder.engine.ui.access.AccessNode;

// A page as its accessibility tree: each node's role and name, its element's
// tag, its box in the document
@:access(helder.engine.ui.Page)
class Tree {
	public static function of(tab:Tab):Dynamic {
		var page = tab.page, tree = page.accessTree();
		var node:AccessNode->Dynamic = null;
		function children(n:AccessNode):Array<Dynamic>
			return [for (id in n.children) node(tree.nodes.get(id))];
		node = n -> {
			var el = page.accessible?.element(n.id), o:Dynamic = {role: n.role.aria()};
			if (n.role == Label) o.text = n.name else if (n.name != "") o.name = n.name;
			if (el != null) o.tag = el.localName;
			o.rect = [for (v in [n.x + page.scrollX, n.y + page.scrollY, n.width, n.height]) Math.round(v * 100) / 100];
			if (n.href != null) o.href = CssUrl.resolve(tab.base, n.href);
			if (n.value != null) o.value = n.value;
			if (n.description != null) o.description = n.description;
			if (n.level != null) o.level = n.level;
			if (n.checked != null) o.checked = n.checked;
			if (n.selected != null) o.selected = n.selected;
			if (n.expanded != null) o.expanded = n.expanded;
			if (n.disabled) o.disabled = true;
			if (n.children.length > 0) o.children = children(n);
			return o;
		}
		var root = tree.nodes.get(tree.root);
		return {title: page.document.title ?? "", url: tab.url, viewport: [page.width, page.height], scrollHeight: tab.height, nodes: children(root)};
	}
}
