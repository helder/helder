package helder.engine.ui;

import helder.core.Color;

#if macro
import haxe.macro.Context;
import haxe.macro.Expr;
#else
import haxe.ds.IntMap;
import haxe.ds.ObjectMap;
import haxe.ds.Vector;
import helder.core.css.Css;
import helder.engine.css.CssComputed.CssComputeContext;
import helder.engine.css.CssResolver.CssCandidate;
import helder.engine.css.CssSheet.CssDeclared;
import helder.engine.css.CssTerm.CssSpecified;
import helder.engine.css.CssSelector.CssPseudoElement;
import helder.engine.css.CssCounting;
import helder.engine.css.CssDisplay;
import helder.engine.css.CssMatcher;
import helder.engine.css.CssMatcher.CssHasCache;
import helder.engine.css.CssMedia;
import helder.engine.css.CssMedia.CssMediaContext;
import helder.engine.css.CssProperties;
import helder.engine.css.CssProperty;
import helder.engine.css.CssResolver;
import helder.engine.css.CssSelector;
import helder.engine.css.CssSharing;
import helder.engine.css.CssSheet;
import helder.engine.css.CssSheetData;
import helder.engine.css.CssStyles;
import helder.engine.css.CssTerm;
import helder.engine.dom.Document;
import helder.engine.dom.Element;
import helder.engine.dom.Node;
import helder.engine.dom.Tags;
import helder.engine.ui.box.BoxStyle;
import helder.engine.ui.box.CompiledBoxStyle;
import helder.engine.ui.box.ComputedBoxStyle;
import helder.engine.ui.box.DocumentStyles;
import helder.engine.ui.box.DocumentView;
import helder.engine.ui.box.FontMatch;
#end

// A closed world's styles (DocumentStyles): its sheets compiled when the
// program was built (CompiledSheet: HTML's user agent sheet in parts by
// tag, each installed with what makes its tag, the CSS modules, literal
// style attributes), their values computed then where they read nothing
// of the element. Each class gets a dense integer slot ID (0..N-1) and
// rules are indexed into fixed Vector arrays by slot ID and HTML tag ID
// for O(1) lookup with zero runtime string hashing; single-compound rules
// (classes, compound classes, tags, :hover/:focus/:active/:not) match via
// integer bitmasks without walking CssMatcher. Results are cached in an
// integer trie per parent style.
class CompiledStyles #if !macro implements DocumentStyles #end {
	#if macro
	// a tag's part of HTML's user agent sheet, compiled: installed with what makes the tag
	public static function partOf(tag:String):Expr {
		var p = helder.engine.css.CssUserAgentParts.split().get(tag);
		if (p == null) return macro null;
		var c = CompiledSheet.compile(@:privateAccess new helder.engine.css.CssSheet(UserAgent, null, p.rules));
		// (its @page rules and the like left out: a screen's; every tag's part's fixed boxes popovers' and their
		// backdrops', which hold as the page scrolls only where something else links movers: a program's own fixed or
		// sticky CSS, the open world; its scrollers the same, the document's layer kept as tiles under them only so)
		var kinds = tag == "" ? [for (k in c.kinds) if (k != "movers" && k != "scrollers") k] : c.kinds;
		return macro {
			$b{CompiledValues.links(kinds)};
			helder.engine.ui.CompiledStyles.sheet($v{"ua:" + tag}, $v{c.data}, $v{p.order});
		}
	}

	// Register compile-time dense integer slot IDs (0..N-1) and pre-bound class strings
	// from TypeScript --css-modules builds. Only emits a class when CompiledStyles is
	// actually linked, preserving closed-world tree-shaking.
	public static function defineSlots(spec:{tokens:Array<String>, bindings:Array<{value:String, slots:Array<Int>}>}) {
		if (spec == null || spec.tokens.length == 0) return;
		Context.onAfterTyping(types -> {
			var hasCompiled = Lambda.exists(types, t -> switch t {
				case TClassDecl(c): c.toString() == "helder.engine.ui.CompiledStyles";
				case _: false;
			});
			if (!hasCompiled) return;
			var hash = haxe.crypto.Md5.encode(spec.tokens.join("\n")).substr(0, 8);
			var name = "CssModuleSlots_" + hash;
			var full = "helder.engine.ui." + name;
			if ((try Context.getType(full) catch (_:Dynamic) null) != null) return;
			var exprs:Array<Expr> = [
				macro helder.engine.ui.CompiledStyles.registerSlots($v{spec.tokens})
			];
			for (b in spec.bindings)
				exprs.push(macro helder.engine.ui.CompiledStyles.bindClass($v{b.value}, $v{b.slots}));
			var cls = macro class $name {
				static function __init__()
					$b{exprs};
			};
			cls.pack = ["helder", "engine", "ui"];
			cls.meta = [{name: ":keep", pos: Context.currentPos()}];
			Context.defineType(cls);
		});
	}
	#end

	public static macro function part(tag:String):Expr
		return partOf(tag);

	#if !macro
	// Dense integer slot tables: 0 = main element, 1 = ::before, 2 = ::after, 3 = ::marker
	static var tableMain = new SlotTable();
	static var tableBefore = new SlotTable();
	static var tableAfter = new SlotTable();
	static var tableMarker = new SlotTable();
	static final selectors:Array<CssSelector> = [];
	static final installed = new Map<String, Bool>();
	static final layers = new Map<String, Int>();
	static final literals = new Map<String, Literal>();
	static final mediaGroups:Array<Array<CssMedia>> = [];
	static var count = 0;
	static var entries = 0;

	// Dense class slot registry (0..N-1)
	static final classToSlot = new Map<String, Int>();
	static final lowerToSlots = new Map<String, Array<Int>>();
	static final slotToClass:Array<String> = [];
	static final classBindings = new Map<String, ResolvedSlots>();
	static final prebound:Array<{value:String, slots:Array<Int>}> = [];
	static var slotTableVersion = 1;
	static final EMPTY_SLOTS:Array<Int> = [];
	static final EMPTY_RESOLVED = new ResolvedSlots(EMPTY_SLOTS, 0, 0);

	// (rules added since an instance last watched their selectors: CssSharing's)
	static var version = 0;
	var watched = 0;

	// (the kinds of values computed when the program runs, each installed where a sheet has one: CompiledValues)
	@:allow(helder.engine.ui, helder.platform) static var lengths = false;
	@:allow(helder.engine.ui, helder.platform) static var computing:Null<(p:CssProperty, t:Array<CssTerm>, ctx:CssComputeContext) -> Array<CssTerm>> = null;
	@:allow(helder.engine.ui, helder.platform) static var mediaMatches:Null<(m:CssMedia, ctx:CssMediaContext) -> Bool> = null;

	// (sheets and literals given before the statics are made, a module's __init__'s: taken in when first needed)
	static var slotQueue:Null<Array<() -> Void>>;
	static var queue:Null<Array<() -> Void>>;

	// Pre-register compile-time dense integer slot IDs (0..N-1) so they take slots first in deterministic order.
	public static function registerSlots(tokens:Array<String>)
		(slotQueue ??= []).push(() -> {
			for (tok in tokens) internSlot(tok);
		});

	// Pre-bind a compiled class attribute string (including multi-class `composes` expansions) to its dense slot IDs.
	public static function bindClass(value:String, slots:Array<Int>)
		(slotQueue ??= []).push(() -> {
			prebound.push({value: value, slots: slots});
			var r = makeResolved(slots);
			classBindings.set(value, r);
		});

	// Dense integer slot ID (0..N-1) for a compiled class name, or -1 if no compiled rule references it.
	public static function slotOf(className:String):Int {
		take();
		var id = classToSlot.get(className);
		return id == null ? -1 : id;
	}

	// Number of allocated dense integer class slots.
	public static function slotCount():Int {
		take();
		return slotToClass.length;
	}

	// Directly bind dense integer slot IDs to an element while keeping className/classList in sync.
	// Subsequent style lookups read el.slotIds / el.slotMaskLo / el.slotMaskHi in O(1) with zero string work.
	public static function setElementSlots(el:Element, slots:Array<Int>) {
		take();
		var ids:Array<Int> = [], names:Array<String> = [];
		var lo = 0, hi = 0;
		for (sid in slots) {
			if (sid < 0 || sid >= slotToClass.length) continue;
			if (sid < 32) {
				var bit = 1 << sid;
				if ((lo & bit) != 0) continue;
				lo |= bit;
			} else if (sid < 64) {
				var bit = 1 << (sid - 32);
				if ((hi & bit) != 0) continue;
				hi |= bit;
			} else {
				if (ids.contains(sid)) continue;
			}
			ids.push(sid);
			names.push(slotToClass[sid]);
		}
		if (names.length == 0) el.removeAttribute("class") else el.setAttribute("class", names.join(" "));
		el.slotIds = ids.length == 0 ? EMPTY_SLOTS : ids;
		el.slotMaskLo = lo;
		el.slotMaskHi = hi;
		el.slotVersion = slotTableVersion;
	}

	static function internSlot(name:String):Int {
		var id = classToSlot.get(name);
		if (id != null) return id;
		id = slotToClass.length;
		slotToClass.push(name);
		classToSlot.set(name, id);
		var lo = Css.lower(name);
		var list = lowerToSlots.get(lo);
		if (list == null) lowerToSlots.set(lo, [id]) else list.push(id);
		classBindings.clear();
		for (b in prebound) classBindings.set(b.value, makeResolved(b.slots));
		slotTableVersion++;
		return id;
	}

	static function makeResolved(slots:Array<Int>):ResolvedSlots {
		if (slots.length == 0) return EMPTY_RESOLVED;
		var ids:Array<Int> = [], lo = 0, hi = 0;
		for (sid in slots) {
			if (sid < 0) continue;
			if (sid < 32) {
				var bit = 1 << sid;
				if ((lo & bit) != 0) continue;
				lo |= bit;
			} else if (sid < 64) {
				var bit = 1 << (sid - 32);
				if ((hi & bit) != 0) continue;
				hi |= bit;
			} else {
				if (ids.contains(sid)) continue;
			}
			ids.push(sid);
		}
		return ids.length == 0 ? EMPTY_RESOLVED : new ResolvedSlots(ids, lo, hi);
	}

	static function parseClassSlots(raw:String):ResolvedSlots {
		var ids:Null<Array<Int>> = null;
		var lo = 0, hi = 0;
		var i = 0, n = raw.length;
		while (i < n) {
			while (i < n && isWs(StringTools.fastCodeAt(raw, i))) i++;
			var start = i;
			while (i < n && !isWs(StringTools.fastCodeAt(raw, i))) i++;
			if (i > start) {
				var tok = raw.substring(start, i);
				var sid = classToSlot.get(tok);
				if (sid != null) {
					if (sid < 32) {
						var bit = 1 << sid;
						if ((lo & bit) != 0) continue;
						lo |= bit;
					} else if (sid < 64) {
						var bit = 1 << (sid - 32);
						if ((hi & bit) != 0) continue;
						hi |= bit;
					} else {
						if (ids != null && ids.contains(sid)) continue;
					}
					if (ids == null) ids = [];
					ids.push(sid);
				}
			}
		}
		return ids == null ? EMPTY_RESOLVED : new ResolvedSlots(ids, lo, hi);
	}

	static function parseClassSlotsQuirks(raw:String):ResolvedSlots {
		var ids:Null<Array<Int>> = null;
		var lo = 0, hi = 0;
		var i = 0, n = raw.length;
		while (i < n) {
			while (i < n && isWs(StringTools.fastCodeAt(raw, i))) i++;
			var start = i;
			while (i < n && !isWs(StringTools.fastCodeAt(raw, i))) i++;
			if (i > start) {
				var tok = Css.lower(raw.substring(start, i));
				var list = lowerToSlots.get(tok);
				if (list != null) for (sid in list) {
					if (sid < 32) {
						var bit = 1 << sid;
						if ((lo & bit) != 0) continue;
						lo |= bit;
					} else if (sid < 64) {
						var bit = 1 << (sid - 32);
						if ((hi & bit) != 0) continue;
						hi |= bit;
					} else {
						if (ids != null && ids.contains(sid)) continue;
					}
					if (ids == null) ids = [];
					ids.push(sid);
				}
			}
		}
		return ids == null ? EMPTY_RESOLVED : new ResolvedSlots(ids, lo, hi);
	}

	static inline function isWs(c:Int):Bool
		return c == 0x20 || c == 0x09 || c == 0x0A || c == 0x0C || c == 0x0D;

	static function resolveElementSlots(el:Element) {
		if (el.slotVersion == slotTableVersion) return;
		var raw = el.getAttribute("class");
		if (raw == null || raw == "") {
			el.slotIds = EMPTY_SLOTS;
			el.slotMaskLo = 0;
			el.slotMaskHi = 0;
			el.slotVersion = slotTableVersion;
			return;
		}
		var doc = el.ownerDocument;
		if (doc != null && doc.mode == Quirks) {
			var q = parseClassSlotsQuirks(raw);
			el.slotIds = q.ids;
			el.slotMaskLo = q.maskLo;
			el.slotMaskHi = q.maskHi;
			el.slotVersion = slotTableVersion;
			return;
		}
		var cached = classBindings.get(raw);
		if (cached == null) {
			cached = parseClassSlots(raw);
			classBindings.set(raw, cached);
		}
		el.slotIds = cached.ids;
		el.slotMaskLo = cached.maskLo;
		el.slotMaskHi = cached.maskHi;
		el.slotVersion = slotTableVersion;
	}

	// a compiled sheet's rules (CompiledSheet's data), once by its key; order: each rule's place (a user agent part's in html.css)
	public static function sheet(key:String, data:String, ?order:Array<Int>)
		(queue ??= []).push(() -> add(key, data, order));

	static function take() {
		var sq = slotQueue;
		if (sq != null) {
			slotQueue = null;
			for (f in sq) f();
		}
		var q = queue;
		if (q == null) return;
		queue = null;
		for (f in q) f();
		tableMain.finalize();
		tableBefore.finalize();
		tableAfter.finalize();
		tableMarker.finalize();
	}

	static function add(key:String, data:String, order:Null<Array<Int>>) {
		if (installed.exists(key)) return;
		installed.set(key, true);
		#if hxmc.dev
		sheets.push({key: key, data: data, order: order});
		helder.engine.css.CssModule.swapped = swap;
		#end
		install(data, order);
	}

	#if hxmc.dev
	// (helder dev: the sheets in the order they came, a CSS module's swapped for its edit)
	static final sheets:Array<{key:String, data:String, order:Null<Array<Int>>}> = [];

	// a CSS module's sheet edited (CssModule.reload): compiled, its rules in
	// its place, every page styled again; what a closed world can't hold
	// needs a build, said so
	static function swap(key:String, sheet:CssSheet):Null<String> {
		take();
		var c = CompiledSheet.compile(sheet);
		if (c.why != null) return '${c.why}: the cascade needs a build';
		for (s in sheets) if (s.key == key) s.data = c.data;
		tableMain = new SlotTable();
		tableBefore = new SlotTable();
		tableAfter = new SlotTable();
		tableMarker = new SlotTable();
		selectors.resize(0);
		layers.clear();
		mediaGroups.resize(0);
		Entry.every.resize(0);
		count = 0;
		entries = 0;
		slotTableVersion++;
		for (s in sheets) install(s.data, s.order);
		tableMain.finalize();
		tableBefore.finalize();
		tableAfter.finalize();
		tableMarker.finalize();
		version++;
		helder.engine.ui.Page.restyleAll();
		return null;
	}
	#end

	static function install(data:String, order:Null<Array<Int>>) {
		var s = CssSheetData.decodeCompiled(data), k = 0;
		function add(list:Array<CssSheetRule>, layer:Null<String>, media:Array<CssMedia>)
			for (r in list) switch r {
				case Style(sels, declarations):
					var at = order == null ? 1000000 + count : order[k];
					k++;
					count++;
					var mediaId = -1;
					if (media.length > 0) {
						mediaId = mediaGroups.length;
						mediaGroups.push(media);
					}
					var rule = new Rule(s.origin, declarations, layerOf(s.origin, layer), at, media.length == 0 ? null : media, mediaId);
					for (sel in sels) {
						var tbl = switch sel.pseudo {
							case null: tableMain;
							case Before: tableBefore;
							case After: tableAfter;
							case Marker: tableMarker;
							case _: continue;
						}
						tbl.add(sel, new Entry(rule, cast sel.specificity, entries++), internSlot);
						selectors.push(sel);
					}
					version++;
				case Media(m, inner): add(inner, layer, media.concat([m]));
				case Layer(name, inner):
					var full = name ?? 'anonymous ${count++}';
					var l = layer == null ? full : '$layer.$full';
					layerOf(s.origin, l);
					if (inner != null) add(inner, l, media);
				case _:
			}
		add(s.rules, null, []);
	}

	// (a layer's order by its first appearance; unlayered: last)
	static function layerOf(origin:CssOrigin, name:Null<String>):Int {
		if (name == null) return CssResolver.UNLAYERED;
		var key = origin.getIndex() + name, l = layers.get(key);
		if (l == null) layers.set(key, l = Lambda.count(layers));
		return l;
	}

	// a literal style attribute's declarations (CompiledSheet's data of `*{...}`), by its text
	public static function literal(text:String, data:String)
		(queue ??= []).push(() -> literalNow(text, data));

	static function literalNow(text:String, data:String) {
		if (literals.exists(text)) return;
		var s = CssSheetData.decodeCompiled(data);
		var ds = [for (r in s.rules) switch r {
			case Style(_, d): d;
			case _: continue;
		}];
		declare(text, ds.length == 0 ? [] : ds[0]);
	}

	// a style attribute's declarations made by code, values computed (Computed), by its text
	public static function declare(text:String, declarations:Array<CssDeclared>)
		(queue ??= []).push(() -> if (!literals.exists(text)) literals.set(text, new Literal(Lambda.count(literals), declarations)));

	final made = new ObjectMap<Element, CompiledBoxStyle>();
	// (each parent's children's styles indexed by matched entry IDs in an integer trie: zero string allocation)
	final kept = new ObjectMap<CompiledBoxStyle, RuleCacheNode>();
	var media:Null<CssMediaContext>;
	final mediaCache:Array<Int> = [];
	var rootSize = 16.0;
	final matched:Array<SlotEntry> = [];
	final revalBuf:Array<CssSelector> = [];
	final resultsBuf:Array<Bool> = [];
	final sharer = new CssSharing<CompiledBoxStyle>();
	final bloom = new helder.engine.css.CssBloom();

	static final NONE = new CompiledBoxStyle(new IntMap(), null);
	static var based = false;

	public function new(?media:CssMediaContext) {
		this.media = media;
		if (!based) {
			based = true;
			// (what any element matches; a document's own: its root, head and body)
			part("");
			part("html");
			part("head");
			part("body");
		}
	}

	public function style(el:Element):BoxStyle
		return of(el);

	function of(el:Element):CompiledBoxStyle {
		take();
		if (watched != version) {
			watched = version;
			kept.clear();
			mediaCache.resize(0);
			sharer.unwatch();
			sharer.clear();
			for (sel in selectors) sharer.watch(sel);
		}
		var s = made.get(el);
		if (s != null) return s;
		var p = el.parentElement;
		s = compute(el, null, p == null ? null : of(p));
		if (p == null) rootSize = s.fontSize();
		made.set(el, s);
		return s;
	}

	static inline function pseudoIndex(which:Null<String>):Int
		return switch which {
			case null: 0;
			case "before": 1;
			case "after": 2;
			case "marker": 3;
			case _: 4;
		}

	static inline function tableFor(which:Null<String>):Null<SlotTable>
		return switch which {
			case null: tableMain;
			case "before": tableBefore;
			case "after": tableAfter;
			case "marker": tableMarker;
			case _: null;
		}

	inline function under(mediaId:Int):Bool
		return mediaId < 0 ? true : (mediaId < mediaCache.length && mediaCache[mediaId] != 0 ? mediaCache[mediaId] == 2 : evalMedia(mediaId));

	function evalMedia(mediaId:Int):Bool {
		var m = mediaMatches;
		var ok = true;
		if (m != null && media != null) {
			for (q in mediaGroups[mediaId]) if (!m(q, media)) {
				ok = false;
				break;
			}
		}
		while (mediaCache.length <= mediaId) mediaCache.push(0);
		mediaCache[mediaId] = ok ? 2 : 1;
		return ok;
	}

	// (el's style, or a pseudo-element's: a sibling's or cousin's taken
	// before matching (CssSharing), else its rules matched via O(1) slot
	// tables, its style the one made before for them under this parent)
	function compute(el:Element, pseudo:Null<String>, parent:Null<CompiledBoxStyle>):CompiledBoxStyle {
		var root = el.parentElement == null && pseudo == null;
		var attribute = pseudo == null ? el.getAttribute("style") : null;
		var sig = pseudo == null && !root ? sharer.signature(el) : null;
		if (sig != null) {
			var c = sharer.share(el, parent, attribute, "", sig);
			if (c != null) return c.style;
		}
		matched.resize(0);
		revalBuf.resize(0);
		resultsBuf.resize(0);
		var tbl = tableFor(pseudo);
		if (tbl != null && tbl.count > 0) {
			resolveElementSlots(el);
			if (pseudo == null && tbl.hasComplex) bloom.moveTo(el);
			tbl.match(el, matched, pseudo == null && tbl.hasComplex ? bloom : null, sharer.hasCache, revalBuf, resultsBuf);
		}
		var parentKey = parent ?? NONE;
		var node = kept.get(parentKey);
		if (node == null) kept.set(parentKey, node = new RuleCacheNode());
		node = node.next((root ? 1 : 0) | (pseudoIndex(pseudo) << 1));
		var mineCount = 0;
		for (i in 0...matched.length) {
			var e = matched[i];
			if (!under(e.entry.rule.mediaId)) continue;
			if (mineCount != i) matched[mineCount] = e;
			mineCount++;
			node = node.next(e.entry.id);
		}
		var lit = attribute == null ? null : literals.get(attribute);
		if (lit != null) node = node.next(-2 - lit.id);
		var s = node.style;
		if (s == null) node.style = s = make(matched, mineCount, lit, parent, root, pseudo);
		if (sig != null && revalBuf.length <= CssSharing.REVALIDATE) {
			var reval = revalBuf.length == 0 ? EMPTY_REVAL : revalBuf.copy();
			var results = resultsBuf.length == 0 ? EMPTY_RESULTS : resultsBuf.copy();
			sharer.remember(el, parent, attribute, "", sig, s, reval, results, false);
		}
		return s;
	}

	static final EMPTY_REVAL:Array<CssSelector> = [];
	static final EMPTY_RESULTS:Array<Bool> = [];

	// (a style of these rules: cascaded per property, computed, display blockified, overflow paired)
	function make(mine:Array<SlotEntry>, mineCount:Int, lit:Null<Literal>, parent:Null<CompiledBoxStyle>, root:Bool, pseudo:Null<String>):CompiledBoxStyle {
		var out:Array<CssCandidate> = [], n = 0;
		for (i in 0...mineCount) {
			var e = mine[i].entry;
			var r = e.rule;
			for (d in r.declarations) out.push(CssResolver.candidate(d, r.origin, false, r.layer, e.specificity, r.order * 4096 + n++));
		}
		if (lit != null) for (d in lit.declarations) out.push(CssResolver.candidate(d, Author, true, CssResolver.UNLAYERED, 0, n++));
		CssResolver.rank(out);
		var own = new IntMap<Array<CssTerm>>(), s = new CompiledBoxStyle(own, parent);
		var parentOf:Null<CssProperty->Array<CssTerm>> = parent == null ? null : parent.get;
		// (each property's winner, revert and revert-layer to the origin below)
		var won = new IntMap<CssSpecified>(), below = new IntMap<Int>();
		function take(c:CssCandidate, id:Int) {
			if (won.exists(id)) return;
			var o = c.rank <= 2 ? c.rank : 5 - c.rank;
			if (below.exists(id) && o >= below.get(id)) return;
			switch c.d.value {
				case Wide("revert" | "revert-layer"): below.set(id, o);
				case v: won.set(id, v);
			}
		}
		for (c in out) if (c.d.id == (Direction : Int)) take(c, c.d.id);
		var dir = won.exists(Direction) ? resolve(Direction, won.get(Direction), s, parent, parentOf) : parent == null ? [] : parent.get(Direction);
		var rtl = dir.length == 1 && dir[0].match(Keyword("rtl"));
		for (c in out) if (c.d.id >= 0 && c.d.id != (Direction : Int)) take(c, CssProperties.physical(cast c.d.id, rtl));
		// (font-size first, line-height next: what the rest's em and lh read)
		for (p in [FontSize, LineHeight]) if (won.exists(p)) own.set(p, resolve(p, won.get(p), s, parent, parentOf));
		for (id => v in won) if (!own.exists(id)) own.set(id, resolve(cast id, v, s, parent, parentOf));
		// (float under an absolute position: none; display blockified, CSS 2.1 §9.7, Display 3 §2.7)
		var position = s.keyword("position"), positioned = position == "absolute" || position == "fixed";
		if (positioned && s.keyword("float") != "none") own.set(CssProperty.Float, [Keyword("none")]);
		if (pseudo != "marker") {
			var d = s.get(Display), clamped = CssResolver.clamped(d, s.keyword("continue"), s.keyword("-webkit-box-orient"));
			if (clamped != null) {
				own.set(Display, clamped);
				s.original = d;
			}
			var inner = parent == null ? null : @:privateAccess CssDisplay.of(parent.get(Display)).inner;
			if (root || positioned || s.keyword("float") != "none" || inner == Flex || inner == Grid || inner == GridLanes) {
				var now = s.get(Display), b = CssResolver.blockOf(now, root);
				if (b != null) {
					own.set(Display, b);
					s.original = d;
				}
			}
		}
		var x = s.get(OverflowX), y = s.get(OverflowY);
		var px = CssResolver.paired(x, y), py = CssResolver.paired(y, x);
		if (px != null) own.set(OverflowX, px);
		if (py != null) own.set(OverflowY, py);
		if ((pseudo == "before" || pseudo == "after") && s.keyword("content") == "normal") own.set(Content, [Keyword("none")]);
		return s;
	}

	// (a winner's computed terms)
	function resolve(p:CssProperty, v:CssSpecified, s:CompiledBoxStyle, parent:Null<CompiledBoxStyle>, parentOf:Null<CssProperty->Array<CssTerm>>):Array<CssTerm>
		return switch v {
			case Computed(t): t;
			case Terms(t): CssResolver.fromParent(p, t, parentOf) ?? computed(p, t, s, parent);
			case Wide("initial"): CompiledBoxStyle.initial(p);
			case Wide("inherit"): parent == null ? CompiledBoxStyle.initial(p) : parent.get(p);
			case _: parent != null && CssProperties.inherits(p) ? parent.get(p) : CompiledBoxStyle.initial(p);
		}

	// (a value that reads the element, computed by its kind: CompiledValues')
	function computed(p:CssProperty, t:Array<CssTerm>, s:CompiledBoxStyle, parent:Null<CompiledBoxStyle>):Array<CssTerm> {
		var parentSize = parent == null ? 16 : parent.fontSize();
		var ctx:CssComputeContext = {
			fontSize: p == FontSize ? parentSize : s.fontSize(),
			parentFontSize: parentSize,
			rootFontSize: parent == null ? (p == FontSize ? 16 : s.fontSize()) : rootSize,
			lineHeight: p == FontSize || p == LineHeight ? (parent == null ? null : parent.lineHeight()) : s.lineHeight(),
			viewport: media == null ? {width: 800, height: 600} : {width: media.width, height: media.height}
		};
		var c = computing;
		if (c != null) return c(p, t, ctx);
		return lengths ? CompiledValues.lengths(t, ctx) : t;
	}

	public function pseudo(el:Element, which:String):Null<BoxStyle> {
		if (which != "marker" && which != "before" && which != "after") return null;
		take();
		// (no rule for it: no ::before or ::after)
		if (which == "before" && tableBefore.count == 0) return null;
		if (which == "after" && tableAfter.count == 0) return null;
		var own = of(el);
		// (a list item's marker: none where its type and image are none, as the cascade's counters make none)
		if (which == "marker" && (!own.listItem || own.keyword("list-style-type") == "none" && own.keyword("list-style-image") == "none")) return null;
		var s = compute(el, which, own);
		return which != "marker" && s.keyword("content") == "none" ? null : s;
	}

	public function word(s:BoxStyle, name:String):String
		return (cast s : ComputedBoxStyle).keyword(name);

	public function keyword(el:Element, property:CssProperty):Null<String> {
		var k = of(el).keyword(CssProperties.name(property));
		return k == "" ? null : k;
	}

	public function generated(el:Element, which:String):String {
		var s = pseudo(el, which);
		if (s == null) return "";
		var out = new StringBuf();
		for (t in (cast s : CompiledBoxStyle).get(Content)) switch t {
			case Str(v): out.add(v);
			case Func("attr", [Ident(n)]) | Func("attr", [Keyword(n)]): out.add(el.getAttribute(n) ?? "");
			case _:
		}
		return out.toString();
	}

	// (the page's: a closed world's lists, ListCounters, which read no styles)
	public function counting(make:Null<CssStyles->CssCounting>):CssCounting
		return make == null ? new helder.engine.css.CssNoCounters() : make(null);

	public function crossReferences():Bool
		return false;

	public function counted(el:Element, limit:Int):Bool
		return false;

	public function running(el:Element):Null<String>
		return null;

	public function svg(el:Element):Null<helder.engine.ui.svg.Svg>
		return null;

	public function prepare(fonts:FontMatch, theme:Null<Map<String, Array<helder.core.css.CssValue>>>, font:Null<(url:String) -> Null<haxe.io.Bytes>>) {}

	// (whether its rules' media queries hold in another context alike)
	public function holds(next:CssMediaContext):Bool {
		var m = mediaMatches;
		if (m == null || media == null) return true;
		for (q in queries()) if (m(q, media) != m(q, next)) return false;
		return true;
	}

	// (every media query its rules are under)
	static function queries():Array<CssMedia> {
		var out = [];
		for (e in Entry.every) if (e.rule.media != null) for (q in e.rule.media) if (!out.contains(q)) out.push(q);
		return out;
	}

	public function shadowed() {}

	public function updateSheets(?later:Element->Bool):Null<Array<Element>>
		return null;

	public function resize(next:CssMediaContext, ?later:Element->Bool):Null<Array<Element>> {
		var same = holds(next);
		media = next;
		mediaCache.resize(0);
		if (same) return [];
		kept.clear();
		sharer.clear();
		var out = [for (el in made.keys()) el];
		made.clear();
		return out;
	}

	public function retheme(tokens:Null<Map<String, Array<helder.core.css.CssValue>>>):Array<Element>
		return [];

	public function rematch(el:Element):Array<Element>
		return [el];

	public function settle() {}

	public function measure(size:Element->Null<Array<Float>>):Bool
		return false;

	public function requery():Array<Element>
		return [];

	public function cached(el:Element):Null<BoxStyle>
		return made.get(el);

	public function forget(els:Array<Element>) {
		for (el in els) made.remove(el);
		sharer.forget(els);
		sharer.hasCache.clear();
	}

	public function drop(el:Element) {
		made.remove(el);
		sharer.clear();
	}

	public function extend(tracker:helder.engine.ui.box.DocumentStyles.DocumentRestyle):Bool
		return false;

	public function inherit(el:Element, old:BoxStyle, now:BoxStyle):Bool
		return false;

	// (whether its children may style differently: what they inherit, or its
	// display, which blockifies flex and grid items; under the same parent
	// only what either sets)
	public function passesDown(old:BoxStyle, now:BoxStyle):Bool {
		if (old == now) return false;
		var a:CompiledBoxStyle = cast old, b:CompiledBoxStyle = cast now;
		if (@:privateAccess a.parent != @:privateAccess b.parent) return true;
		function differs(k:Int):Bool
			return (k == (Display : Int) || CssProperties.inherits(cast k)) && !alike(a.get(cast k), b.get(cast k));
		for (k in @:privateAccess a.own.keys()) if (differs(k)) return true;
		for (k in @:privateAccess b.own.keys()) if (differs(k)) return true;
		return false;
	}

	public function level(old:BoxStyle, now:BoxStyle):Int {
		if (old == now) return DocumentView.NOTHING;
		var a:CompiledBoxStyle = cast old, b:CompiledBoxStyle = cast now;
		var most:Int = cast helder.engine.css.CssProperties.CssImpact.None, tree = false, reach = false;
		function compare(p:CssProperty) {
			var x = a.get(p), y = b.get(p);
			if (x == y || alike(x, y)) return;
			var i:Int = cast CssProperties.impact(p);
			if (i < most) most = i;
			if (STRUCTURAL.contains(p)) tree = true;
			// (a clip-path or a mask where there was none, or none now: its layer in the order)
			if (REACH.contains(p) || (p == ClipPath || p == MaskImage) && (x[0].match(Keyword("none")) || y[0].match(Keyword("none")))) reach = true;
		}
		// (under the same parent only what either sets differs: a state's, a class's change)
		if (@:privateAccess a.parent == @:privateAccess b.parent) {
			for (k in @:privateAccess a.own.keys()) compare(cast k);
			for (k in @:privateAccess b.own.keys()) if (!@:privateAccess a.own.exists(k)) compare(cast k);
		} else for (k in 0...CssProperties.COUNT) compare(cast k);
		if (most == (cast helder.engine.css.CssProperties.CssImpact.None : Int)) return DocumentView.NOTHING;
		if (most <= (cast helder.engine.css.CssProperties.CssImpact.Text : Int)) return tree ? DocumentView.TREE : DocumentView.LAYOUT;
		if (most == (cast helder.engine.css.CssProperties.CssImpact.Composite : Int)) return DocumentView.ORDER;
		return reach ? DocumentView.ORDER : DocumentView.PAINT;
	}

	public function compositeOnly(old:BoxStyle, now:BoxStyle):Bool {
		if (old == now) return false;
		var a:CompiledBoxStyle = cast old, b:CompiledBoxStyle = cast now;
		var most:Int = cast helder.engine.css.CssProperties.CssImpact.None;
		function compare(p:CssProperty) {
			var x = a.get(p), y = b.get(p);
			if (x == y || alike(x, y)) return;
			var i:Int = cast CssProperties.impact(p);
			if (i < most) most = i;
		}
		for (k in @:privateAccess a.own.keys()) compare(cast k);
		for (k in @:privateAccess b.own.keys()) if (!@:privateAccess a.own.exists(k)) compare(cast k);
		return most == (cast helder.engine.css.CssProperties.CssImpact.Composite : Int);
	}

	// (alike terms; another kind of term, or a colour from another, unlike: styled again)
	static function alike(a:Array<CssTerm>, b:Array<CssTerm>):Bool {
		if (a.length != b.length) return false;
		for (k in 0...a.length) if (!term(a[k], b[k])) return false;
		return true;
	}

	static function term(x:CssTerm, y:CssTerm):Bool
		return switch [x, y] {
			case [Keyword(a), Keyword(b)] | [Ident(a), Ident(b)] | [Str(a), Str(b)] | [Raw(a), Raw(b)]: a == b;
			case [Number(a, i), Number(b, j)]: a == b && i == j;
			case [Percentage(a), Percentage(b)]: a == b;
			case [Dimension(a, u), Dimension(b, v)]: a == b && u == v;
			case [Delim(a), Delim(b)]: a == b;
			case [Color(a), Color(b)]: a.keyword == b.keyword && a.space == b.space && a.alpha == b.alpha && a.c.join(",") == b.c.join(",") && a.parts == null
				&& b.parts == null && a.from == null && b.from == null && a.mix == null && b.mix == null;
			case [Func(n, a), Func(m, b)] | [Part(n, a), Part(m, b)]: n == m && alike(a, b);
			case _: false;
		}

	// (a change of these remakes boxes: their kind, generated content, counters; these reach past the box)
	static final STRUCTURAL:Array<CssProperty> = [Display, CssProperty.Float, Position, Content, ListStyleType, ListStyleImage, ListStylePosition, CounterReset,
		CounterIncrement, CounterSet, Quotes, StringSet];
	static final REACH:Array<CssProperty> = [OutlineStyle, OutlineWidth, OutlineOffset, BoxShadow];

	public function same(box:BoxStyle, old:BoxStyle):Bool
		return box == old || box.anonymous && (cast box : CompiledBoxStyle).sameAs(cast old);

	public function restyled(box:BoxStyle, now:BoxStyle):BoxStyle
		return box.anonymous ? (cast box : CompiledBoxStyle).restyled(cast now) : now;

	public function tracker(document:Document):DocumentRestyle {
		take();
		return new CompiledRestyle(document, helder.engine.css.CssInvalidation.of(selectors));
	}

	// (its selectors compiled: the same at any size)
	public function rules():Int
		return 0;

	public function fastReady(tracker:DocumentRestyle):Bool
		return false;

	public function fastInline(el:Element, old:BoxStyle, oldAttr:String, newAttr:String):Null<BoxStyle>
		return null;

	public function fastInlineMask():Int
		return 0;
	#end
}

#if !macro
// Pre-resolved dense class slots + 64-bit bitmask for an element's class attribute.
private class ResolvedSlots {
	public final ids:Array<Int>;
	public final maskLo:Int;
	public final maskHi:Int;

	public function new(ids:Array<Int>, maskLo:Int, maskHi:Int) {
		this.ids = ids;
		this.maskLo = maskLo;
		this.maskHi = maskHi;
	}
}

// Integer-keyed trie caching CompiledBoxStyle per matched entry sequence under a parent style.
private class RuleCacheNode {
	public var style:Null<CompiledBoxStyle> = null;
	var firstKey:Int = -1;
	var firstChild:Null<RuleCacheNode> = null;
	var rest:Null<IntMap<RuleCacheNode>> = null;

	public function new() {}

	public inline function next(key:Int):RuleCacheNode {
		if (firstChild == null) {
			firstKey = key;
			return firstChild = new RuleCacheNode();
		}
		if (firstKey == key) return firstChild;
		if (rest == null) rest = new IntMap();
		var c = rest.get(key);
		if (c == null) rest.set(key, c = new RuleCacheNode());
		return c;
	}
}

// AOT-classified rule entry stored in a dense SlotTable bucket.
private class SlotEntry {
	public final selector:CssSelector;
	public final entry:Entry;
	public final order:Int;
	public final fast:Bool;
	public final reqTag:Int;
	public final reqTagName:Null<String>;
	public final reqLo:Int;
	public final reqHi:Int;
	public final reqExtra:Null<Array<Int>>;
	public final negLo:Int;
	public final negHi:Int;
	public final negExtra:Null<Array<Int>>;
	public final stateMask:Int;
	public final negStateMask:Int;

	public function new(selector:CssSelector, entry:Entry, order:Int, fast:Bool, reqTag:Int, reqTagName:Null<String>, reqLo:Int, reqHi:Int,
			reqExtra:Null<Array<Int>>, negLo:Int, negHi:Int, negExtra:Null<Array<Int>>, stateMask:Int, negStateMask:Int) {
		this.selector = selector;
		this.entry = entry;
		this.order = order;
		this.fast = fast;
		this.reqTag = reqTag;
		this.reqTagName = reqTagName;
		this.reqLo = reqLo;
		this.reqHi = reqHi;
		this.reqExtra = reqExtra;
		this.negLo = negLo;
		this.negHi = negHi;
		this.negExtra = negExtra;
		this.stateMask = stateMask;
		this.negStateMask = negStateMask;
	}
}

// Dense O(1) Vector-indexed rule table for closed-world styles (class slot IDs & HTML tag IDs).
private class SlotTable {
	final classBuckets:Array<Null<Array<SlotEntry>>> = [];
	final tagBuckets:Array<Null<Array<SlotEntry>>> = [];
	var classVec:Null<Vector<Null<Array<SlotEntry>>>> = null;
	var tagVec:Null<Vector<Null<Array<SlotEntry>>>> = null;
	var otherTagBuckets:Null<Map<String, Array<SlotEntry>>> = null;
	var idBuckets:Null<Map<String, Array<SlotEntry>>> = null;
	var attrBuckets:Null<Array<{written:String, lower:String, entries:Array<SlotEntry>}>> = null;
	final rootBucket:Array<SlotEntry> = [];
	final universalBucket:Array<SlotEntry> = [];
	public var count(default, null) = 0;
	public var hasComplex(default, null) = false;
	var dirty = false;

	public function new() {}

	public function add(sel:CssSelector, entry:Entry, internSlot:String->Int) {
		var order = count++;
		dirty = true;
		var fast = sel.compounds.length == 1 && sel.relative == null;
		var reqTag = 0;
		var reqTagName:Null<String> = null;
		var reqLo = 0, reqHi = 0;
		var reqExtra:Null<Array<Int>> = null;
		var negLo = 0, negHi = 0;
		var negExtra:Null<Array<Int>> = null;
		var stateMask = 0, negStateMask = 0;
		var primarySlot = -1;

		if (fast) {
			var comp = sel.compounds[0];
			for (s in comp) switch s {
				case Class(name):
					var sid = internSlot(name);
					if (primarySlot < 0) primarySlot = sid;
					if (sid < 32) reqLo |= 1 << sid
					else if (sid < 64) reqHi |= 1 << (sid - 32)
					else {
						if (reqExtra == null) reqExtra = [];
						if (!reqExtra.contains(sid)) reqExtra.push(sid);
					}
				case Type(name, AnyNamespace):
					var low = Css.lower(name);
					var tid = Tags.id(low);
					if (tid > 0 && (reqTag == 0 || reqTag == tid)) {
						reqTag = tid;
						reqTagName = name;
					} else fast = false;
				case Universal(AnyNamespace):
				case Pseudo(State(bits, _)):
					stateMask |= bits;
				case Pseudo(Not(list)):
					for (ns in list) {
						if (ns.compounds.length == 1 && ns.relative == null && ns.compounds[0].length == 1) {
							switch ns.compounds[0][0] {
								case Class(name):
									var sid = internSlot(name);
									if (sid < 32) negLo |= 1 << sid
									else if (sid < 64) negHi |= 1 << (sid - 32)
									else {
										if (negExtra == null) negExtra = [];
										if (!negExtra.contains(sid)) negExtra.push(sid);
									}
								case Pseudo(State(bits, _)):
									negStateMask |= bits;
								case _:
									fast = false;
							}
						} else {
							fast = false;
						}
					}
				case _:
					fast = false;
			}
		}

		// File into single bucket matching CssSelector.bucket
		var slotForBucket = -1;
		switch sel.bucket {
			case ByClass(_):
				var last = sel.compounds[sel.compounds.length - 1];
				for (s in last) switch s {
					case Class(name):
						slotForBucket = internSlot(name);
						break;
					case _:
				}
				// Primary slot is guaranteed present when iterating classBuckets[slotForBucket]
				if (fast && slotForBucket >= 0) {
					if (slotForBucket < 32) reqLo &= ~(1 << slotForBucket)
					else if (slotForBucket < 64) reqHi &= ~(1 << (slotForBucket - 32))
					else if (reqExtra != null) {
						reqExtra.remove(slotForBucket);
						if (reqExtra.length == 0) reqExtra = null;
					}
				}
			case _:
		}

		if (!fast) hasComplex = true;
		var se = new SlotEntry(sel, entry, order, fast, reqTag, reqTagName, reqLo, reqHi, reqExtra, negLo, negHi, negExtra, stateMask, negStateMask);

		switch sel.bucket {
			case ById(k):
				if (idBuckets == null) idBuckets = new Map();
				var a = idBuckets.get(k);
				if (a == null) idBuckets.set(k, a = []);
				a.push(se);
			case ByClass(_):
				while (classBuckets.length <= slotForBucket) classBuckets.push(null);
				var a = classBuckets[slotForBucket];
				if (a == null) classBuckets[slotForBucket] = a = [];
				a.push(se);
			case ByTag(keys):
				for (k in keys) {
					var tid = Tags.id(k);
					if (tid > 0) {
						while (tagBuckets.length <= tid) tagBuckets.push(null);
						var a = tagBuckets[tid];
						if (a == null) tagBuckets[tid] = a = [];
						a.push(se);
					} else {
						if (otherTagBuckets == null) otherTagBuckets = new Map();
						var a = otherTagBuckets.get(k);
						if (a == null) otherTagBuckets.set(k, a = []);
						a.push(se);
					}
				}
			case ByRoot:
				rootBucket.push(se);
			case ByAttribute(name):
				var lower = Css.lower(name);
				if (attrBuckets == null) attrBuckets = [];
				var found:Null<Array<SlotEntry>> = null;
				for (ab in attrBuckets) if (ab.lower == lower) {
					found = ab.entries;
					break;
				}
				if (found == null) attrBuckets.push({written: name, lower: lower, entries: [se]}) else found.push(se);
			case Anywhere:
				universalBucket.push(se);
		}
	}

	public function finalize() {
		if (!dirty) return;
		dirty = false;
		classVec = classBuckets.length == 0 ? null : Vector.fromArrayCopy(classBuckets);
		tagVec = tagBuckets.length == 0 ? null : Vector.fromArrayCopy(tagBuckets);
	}

	static function hasAllSlots(slots:Null<Array<Int>>, req:Array<Int>):Bool {
		if (slots == null) return false;
		for (r in req) if (!slots.contains(r)) return false;
		return true;
	}

	static function hasAnySlot(slots:Null<Array<Int>>, neg:Array<Int>):Bool {
		if (slots == null) return false;
		for (r in neg) if (slots.contains(r)) return true;
		return false;
	}

	public function match(el:Element, out:Array<SlotEntry>, bloom:Null<helder.engine.css.CssBloom>, hasCache:Null<CssHasCache>,
			reval:Array<CssSelector>, results:Array<Bool>) {
		var slots = el.slotIds;
		var mLo = el.slotMaskLo, mHi = el.slotMaskHi;
		var st = el.state;
		var tid = el.htmlTagId();
		var doc = el.ownerDocument;
		var isHtmlDoc = doc == null || doc.contentType == "text/html";

		inline function check(list:Null<Array<SlotEntry>>) {
			if (list != null) for (i in 0...list.length) {
				var e = list[i];
				if (e.fast) {
					if (e.stateMask != 0 && (st & e.stateMask) != e.stateMask) continue;
					if (e.negStateMask != 0 && (st & e.negStateMask) != 0) continue;
					if (e.reqTag != 0 && (tid == e.reqTag ? !isHtmlDoc : el.localName != e.reqTagName)) continue;
					if ((mLo & e.reqLo) != e.reqLo || (mHi & e.reqHi) != e.reqHi) continue;
					if (e.reqExtra != null && !hasAllSlots(slots, e.reqExtra)) continue;
					if ((mLo & e.negLo) != 0 || (mHi & e.negHi) != 0) continue;
					if (e.negExtra != null && hasAnySlot(slots, e.negExtra)) continue;
					out.push(e);
				} else {
					if (bloom != null && !bloom.mightMatch(e.selector)) continue;
					var yes = CssMatcher.matches(e.selector, el, null, hasCache, null);
					if (!e.selector.local) {
						reval.push(e.selector);
						results.push(yes);
					}
					if (yes) out.push(e);
				}
			}
		}

		// 1. O(1) dense class slot lookup via Vector
		var cv = classVec;
		if (cv != null && slots != null) {
			var cvLen = cv.length;
			for (k in 0...slots.length) {
				var sid = slots[k];
				if (sid >= 0 && sid < cvLen) check(cv[sid]);
			}
		}

		// 2. O(1) dense HTML tag lookup via Vector
		var tv = tagVec;
		if (tv != null) {
			if (tid > 0) {
				if (tid < tv.length) check(tv[tid]);
			} else {
				var low = Css.lower(el.localName);
				var lowTid = Tags.id(low);
				if (lowTid > 0 && lowTid < tv.length) check(tv[lowTid]);
				if (otherTagBuckets != null) check(otherTagBuckets.get(low));
			}
		} else if (otherTagBuckets != null) {
			check(otherTagBuckets.get(Css.lower(el.localName)));
		}

		// 3. ID bucket (only if any rule uses #id)
		if (idBuckets != null) {
			var id = el.getAttribute("id");
			if (id != null && id != "") check(idBuckets.get(Css.lower(id)));
		}

		// 4. Attribute buckets (only if any rule is bucketed by attribute)
		if (attrBuckets != null) {
			for (ab in attrBuckets)
				if (el.hasAttributeNS(null, ab.written) || (ab.lower != ab.written && el.hasAttributeNS(null, ab.lower)))
					check(ab.entries);
		}

		// 5. :root and universal buckets
		if (rootBucket.length > 0 && el.parentNode != null && el.parentNode.nodeType == Node.DOCUMENT_NODE) check(rootBucket);
		if (universalBucket.length > 0) check(universalBucket);

		// Insertion sort matched entries by registration order (few items, mostly already ordered)
		for (i in 1...out.length) {
			var e = out[i], j = i;
			while (j > 0 && out[j - 1].order > e.order) {
				out[j] = out[j - 1];
				j--;
			}
			out[j] = e;
		}
	}
}

// (a compiled style rule: its origin, declarations, layer, order, media queries)
private class Rule {
	public final origin:CssOrigin;
	public final declarations:Array<CssDeclared>;
	public final layer:Int;
	public final order:Int;
	public final media:Null<Array<CssMedia>>;
	public final mediaId:Int;

	public function new(origin, declarations, layer, order, media, mediaId) {
		this.origin = origin;
		this.declarations = declarations;
		this.layer = layer;
		this.order = order;
		this.media = media;
		this.mediaId = mediaId;
	}
}

// (a rule under one of its selectors: that selector's specificity)
private class Entry {
	public static final every:Array<Entry> = [];
	public final rule:Rule;
	public final specificity:Int;
	public final id:Int;

	public function new(rule, specificity, id) {
		this.rule = rule;
		this.specificity = specificity;
		this.id = id;
		every.push(this);
	}
}

private class Literal {
	public final id:Int;
	public final declarations:Array<CssDeclared>;

	public function new(id, declarations) {
		this.id = id;
		this.declarations = declarations;
	}
}

private class CompiledRestyle extends helder.engine.css.CssRestyle implements DocumentRestyle {}
#end
