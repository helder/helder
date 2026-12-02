package helder.scene.view;

import helder.engine.canvas.Painter;
import helder.engine.dom.Element;
import helder.engine.dom.PointerEvent;
import helder.gfx.Texture;
import helder.core.math.Vec3;
import helder.scene.Node as SceneGraphNode;
import helder.scene.render.Hit;
import helder.scene.render.Pick;
import helder.scene.render.Renderer;
import helder.scene.view.SceneRenderer.SceneNode;
import helder.engine.ui.Page;
import helder.engine.ui.box.ReplacedContent;
import helder.app.view.Render;
import helder.app.view.graph.Graph;

// <Scene>: a world drawn in a document, as react-three-fiber's <Canvas>
// is: a <canvas> element whose content is the world as its camera sees
// it (a scene Renderer drawing into a texture of its box's size, on the
// window's GPU device, before the window's pass), its size a canvas's
// (width and height, 300 x 150 by default; CSS sizes it as it does a
// canvas), its children scene markup (SceneRenderer). The pointer events
// over it are the DOM's, picked against the world: each goes to the scene
// node under it (its listeners, then its ancestors'), a press's node
// keeping the pointer until it lifts. Drawn again when a scene node
// changes, or each frame while animate is set.
//
//   <Scene world={world} width={480} height={320} animate>
//     <mesh shape="box"/>
//   </Scene>
class Scene {
	public static function Scene(props:{
		?world:World,
		?camera:Camera,
		?width:Int,
		?height:Int,
		?className:String,
		?animate:Bool,
		?antialias:Bool,
		?hdr:Bool,
		?pick:ScenePick,
		?setup:Renderer->Void,
		?ref:SceneContent->Void,
		?children:SceneView
	}):Element {
		var c = new SceneContent(props.world ?? new World("scene"), props.camera);
		c.ownsWorld = props.world == null;
		if (props.animate != null) c.animate = props.animate;
		if (props.antialias != null) c.antialias = props.antialias;
		if (props.hdr != null) c.hdr = props.hdr;
		if (props.pick != null) c.picker = props.pick;
		if (props.setup != null) c.onRenderer = props.setup;
		c.resize(props.width ?? 300, props.height ?? 150);
		var el = helder.engine.ui.HtmlRenderer.element_canvas();
		if (props.className != null) (cast el : Element).setAttribute("class", props.className);
		c.attach(cast el);
		Graph.provide(SceneRenderer.WORLD, c.world, () -> Render.insert(props.children, c.root, null));
		Graph.onCleanup(c.dispose);
		if (props.ref != null) props.ref(c);
		return cast el;
	}
}

// What <Scene> shows in its <canvas> (ReplacedContent)
class SceneContent extends ReplacedContent {
	public final world:World;
	public final root:SceneNode;
	public var camera:Null<Camera>;
	// whether its world is its own, disposed with it
	public var ownsWorld = false;
	// a frame each tick (an animation outside the markup's signals)
	public var animate = false;
	// drawn multisampled (4 samples a pixel); in linear light through a post chain (hdr)
	public var antialias = true;
	public var hdr = false;
	// how a pointer's ray finds its node (null: by bounds, Pick.ray)
	public var picker:Null<ScenePicker> = null;
	// called with its renderer once made, before its first frame
	public var onRenderer:Null<Renderer->Void>;
	public var renderer(default, null):Null<Renderer>;

	var element:Null<Element> = null;
	var device:Null<helder.gfx.Device>;
	var color:Null<Texture>;
	var light:Null<Texture>;
	var depth:Null<Texture>;
	var multi:Null<Texture>;
	final retired:Array<Texture> = [];
	final retiredAt:Array<Int> = [];
	var records = 0;
	var tw = 0;
	var th = 0;
	var queued = -1;
	var fallback:Null<Camera>;
	// (where it was last drawn, the document's coordinates)
	var at = [0.0, 0.0, 0.0, 0.0];
	// (per pointer: the node its press picked; the one its release left, for its click; what the mouse is over)
	final picked = new Map<Int, SceneGraphNode>();
	final lifted = new Map<Int, SceneGraphNode>();
	final hit = new Hit();
	var pointed = SceneGraphNode.NONE;
	final event = new SceneEvent();
	final id = -(++ids);

	static var ids = 0;
	static final live:Array<SceneContent> = [];

	public function new(world:World, ?camera:Camera) {
		this.world = world;
		this.camera = camera;
		root = SceneRenderer.root(world);
		live.push(this);
		SceneRenderer.changed = () -> for (s in live) s.repaint();
	}

	// (its element: the DOM's pointer events picked against the world)
	public function attach(el:Element) {
		element = el;
		ReplacedContent.set(el, this);
		on(el, "pointerdown", e -> {
			var n = pick(e) ? hit.node : SceneGraphNode.NONE;
			picked.set(e.pointerId, n);
			send(n, DOWN, e);
		});
		on(el, "pointermove", e -> {
			var p = picked.get(e.pointerId);
			if (p != null && !p.isNone) return send(p, MOVE, e);
			var now = pick(e) ? hit.node : SceneGraphNode.NONE;
			if (now != pointed) {
				if (!pointed.isNone && pointed.valid) dispatch(event.set(pointed, null, e.pointerId), LEAVE);
				if (!now.isNone) dispatch(event.set(now, hit, e.pointerId), ENTER);
				pointed = now;
			}
			if (!now.isNone) dispatch(event.set(now, hit, e.pointerId), MOVE);
		});
		on(el, "pointerup", e -> {
			var p = picked.get(e.pointerId) ?? SceneGraphNode.NONE;
			send(p, UP, e);
			lifted.set(e.pointerId, p);
			picked.remove(e.pointerId);
		});
		on(el, "pointercancel", e -> {
			send(picked.get(e.pointerId) ?? SceneGraphNode.NONE, CANCEL, e);
			picked.remove(e.pointerId);
		});
		on(el, "click", e -> {
			send(lifted.get(e.pointerId) ?? SceneGraphNode.NONE, CLICK, e);
			lifted.remove(e.pointerId);
		});
		on(el, "pointerleave", e -> {
			if (!pointed.isNone && pointed.valid) dispatch(event.set(pointed, null, e.pointerId), LEAVE);
			pointed = SceneGraphNode.NONE;
		});
	}

	static function on(el:Element, type:String, f:PointerEvent->Void)
		el.addEventListener(type, (e:helder.engine.dom.Event) -> f(cast e));

	// (the listeners' kinds: SceneRenderer.LISTENERS's order)
	static inline var DOWN = 0;
	static inline var UP = 1;
	static inline var MOVE = 2;
	static inline var ENTER = 3;
	static inline var LEAVE = 4;
	static inline var CLICK = 5;
	static inline var CANCEL = 6;

	function send(n:SceneGraphNode, kind:Int, e:PointerEvent) {
		if (n.isNone || !n.valid) return;
		dispatch(event.set(n, hit, e.pointerId), kind);
	}

	// (se's node's listener of that kind called, then its ancestors')
	static function dispatch(se:SceneEvent, kind:Int) {
		var n = se.node;
		while (!n.isNone && !se.stopped) {
			var s = SceneRenderer.of(n);
			if (s != null && s.handlers != null) {
				var h = s.handlers[kind];
				if (h != null) {
					@:privateAccess se.current = n;
					h(se);
				}
			}
			n = n.parent;
		}
	}

	// the camera drawn with: camera, the world's first, else a default
	public function view():Camera {
		if (camera != null) return camera;
		var c = Camera.first(world);
		if (c != null) return c;
		if (fallback == null) {
			var eye = world.node("camera");
			fallback = Camera.attach(eye, Camera.perspective(0.9, 0.1, 100));
			eye.position = new Vec3(0, 2, 6);
			eye.lookAt(new Vec3(0, 0, 0));
		}
		return fallback;
	}

	final ray = new helder.scene.Camera.CameraRay();

	// (whether a node is under a pointer event: into hit)
	function pick(e:PointerEvent):Bool {
		var w = at[2], h = at[3];
		if (w <= 0 || h <= 0) return false;
		var page = element == null ? null : Page.of(element.ownerDocument);
		var lx = e.clientX + (page == null ? 0 : page.scrollX) - at[0], ly = e.clientY + (page == null ? 0 : page.scrollY) - at[1];
		var r = view().rayInto(lx / w * 2 - 1, 1 - ly / h * 2, w / h, ray);
		if (picker != null) return picker.pick(world, r.origin, r.dir, hit);
		var b = Pick.ray(world, r.origin, r.dir);
		if (b == null) return false;
		hit.node = b.node;
		hit.distance = b.distance;
		hit.point = b.point;
		hit.normal = r.dir * -1;
		hit.uv = new helder.core.math.Vec2(0, 0);
		hit.triangle = -1;
		hit.primitive = null;
		hit.instance = -1;
		return true;
	}

	public function paint(p:Painter, x:Float, y:Float, w:Float, h:Float) {
		at[0] = x;
		at[1] = y;
		at[2] = w;
		at[3] = h;
		var up = Std.downcast(p, helder.engine.ui.box.UiPainter);
		if (up == null) return;
		var canvas = up.canvas;
		// (on the GPU only: a canvas recording, a test's, draws nothing)
		var g = Std.downcast(canvas, helder.engine.ui.draw.TextureCanvas), r = helder.engine.ui.draw.GpuHost.of(canvas);
		if (g == null || r == null) return helder.engine.ui.draw.GpuPlaceholder.draw(canvas, x, y, w, h);
		if (animate) repaint();
		var pw = Std.int(Math.max(1, Math.round(w * r.scale))), ph = Std.int(Math.max(1, Math.round(h * r.scale)));
		if (renderer == null) {
			device = r.device;
			renderer = new Renderer(r.device, true, antialias ? 4 : 1, hdr);
			if (SceneRenderer.device == null) SceneRenderer.device = r.device;
			if (renderer.hdr && renderer.post == null) renderer.post = new helder.scene.render.PostProcess(r.device);
			if (onRenderer != null) onRenderer(renderer);
		}
		// (the textures a resize replaced in an earlier frame: no pass left reading them)
		if (pw != tw || ph != th) {
			for (t in [color, depth, multi, light])
				if (t != null) {
					retired.push(t);
					retiredAt.push(records);
				}
			var samples = renderer.samples, format = renderer.colorFormat;
			color = device.createTexture({width: pw, height: ph, renderTarget: true});
			light = renderer.hdr ? device.createTexture({width: pw, height: ph, format: RGBA16F, renderTarget: true}) : null;
			depth = device.createTexture({width: pw, height: ph, format: Depth32F, samples: samples});
			multi = samples > 1 ? device.createTexture({width: pw, height: ph, format: format, renderTarget: true, samples: samples}) : null;
			tw = pw;
			th = ph;
		}
		while (retired.length > 0 && records >= retiredAt[0] + 2) {
			device.destroyTexture(retired.shift());
			retiredAt.shift();
		}
		// (once a frame, with the textures there are when it records)
		if (queued != r.passKey) {
			queued = r.passKey;
			r.beforePass(record);
		}
		g.gpuTexture(color, id, x, y, w, h);
	}

	function record(enc:helder.gfx.Encoder) {
		records++;
		var sr = renderer, c = color, d = depth, m = multi, l = light;
		if (sr == null || c == null || d == null) return;
		var target = l != null ? l : c;
		if (m != null) sr.drawInto(enc, world, view(), m, d, tw, th, target) else sr.drawInto(enc, world, view(), target, d, tw, th);
		if (l != null && sr.post != null) sr.post.run(enc, l, c, tw, th, Page.now());
	}

	public function dispose() {
		live.remove(this);
		if (element != null) ReplacedContent.set(element, null);
		if (device != null) {
			for (t in [color, light, depth, multi])
				if (t != null) device.destroyTexture(t);
			for (t in retired)
				device.destroyTexture(t);
			retired.resize(0);
			retiredAt.resize(0);
			if (renderer != null) renderer.dispose();
		}
		color = depth = multi = light = null;
		renderer = null;
		if (ownsWorld) {
			SceneRenderer.disposed(root);
			world.dispose();
		}
	}
}
