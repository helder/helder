package helder.scene.view;

import helder.gfx.Texture;
import helder.math.Vec3;
import helder.scene.Camera;
import helder.scene.Node as SceneGraphNode;
import helder.scene.World;
import helder.scene.math.MathTools;
import helder.scene.render.Pick;
import helder.scene.render.Renderer;
import helder.scene.view.SceneRenderer.SceneNode;
import helder.ui.Event;
import helder.ui.view.NodeRenderer;
import helder.ui.view.UiView;
import helder.view.graph.Graph;
import helder.view.Render;

// The boundary tags between helder.ui and helder.scene (react-three-fiber's
// <Canvas>, drei's <Html>), imported with import helder.scene.view.SceneTags.*:
//
//   <view flexDirection="row" flexGrow={1}>
//     <Scene flexGrow={1} camera={camera}>
//       <node position={pos}><mesh shape="box" onClick={e -> picked.value = e.node.name}/></node>
//       <light kind="point" intensity={6.0}/>
//       <Ui><text>Hello</text></Ui>
//     </Scene>
//   </view>
//
// <Scene> is a box in ui's layout drawing a world (its own, or world)
// as camera sees it (else the world's first camera, else one at (0, 2, 6)
// looking at the origin), its children scene nodes; ui's pointer events
// over it go to the scene node under the pointer (by bounds, Pick; with
// pick="triangles" its triangles, Raycaster: SceneEvent's normal and uv
// the triangle's), then its ancestors. <Ui> goes back to ui inside a scene: its
// children drawn by the <Scene>'s ui over the box, at its node's place.
// scale and density draw its world at fewer pixels than the box has (a
// share of them; at most so many a point), stretched over it: a phone's
// fill rate. <OrbitControls> moves its camera from the pointers over it; <Stick>
// draws an on-screen stick (helder.scene.input.VirtualStick) over the ui.
class SceneTags {
	// (the box a scene's markup is drawn in, for <Ui>)
	public static final BOX = new helder.view.graph.Context<Null<SceneBox>>(null, true);

	// a box (ui's: flexGrow, width, height, style...) of world as camera sees it
	public static function Scene(props:{
		?world:World,
		?camera:Camera,
		?flexGrow:Float,
		?width:helder.view.graph.Read<Dynamic>,
		?height:helder.view.graph.Read<Dynamic>,
		?style:Dynamic,
		?animate:Bool,
		?antialias:Bool,
		?scale:helder.view.graph.Read<Float>,
		?density:helder.view.graph.Read<Float>,
		?hdr:Bool,
		?pick:ScenePick,
		?setup:Renderer->Void,
		?ref:SceneBox->Void,
		?children:SceneView
	}):helder.ui.Node {
		var box = new SceneBox(props.world ?? new World("scene"), props.camera);
		// (a world of its own: disposed with it, below, as it is unmounted)
		box.ownsWorld = props.world == null;
		if (props.animate != null) box.animate = props.animate;
		if (props.antialias != null) box.antialias = props.antialias;
		if (props.hdr != null) box.hdr = props.hdr;
		if (props.pick != null) box.picker = props.pick;
		if (props.scale != null) {
			var v:Dynamic = props.scale;
			Render.isReactive(v) ? Graph.renderEffect(() -> (Render.read(v) : Float), (k:Float) -> box.scale = k) : box.scale = Render.read(v);
		}
		if (props.density != null) {
			var v:Dynamic = props.density;
			Render.isReactive(v) ? Graph.renderEffect(() -> (Render.read(v) : Float), (k:Float) -> box.density = k) : box.density = Render.read(v);
		}
		if (props.setup != null) box.onRenderer = props.setup;
		if (props.flexGrow != null) NodeRenderer.setProperty(box, "flexGrow", props.flexGrow);
		if (props.width != null) bind(box, "width", props.width);
		if (props.height != null) bind(box, "height", props.height);
		if (props.style != null) NodeRenderer.setStyle(box, NodeRenderer.styleValue(props.style));
		// (in this owner: what is above the boundary, contexts, seen below it)
		Graph.provide(SceneRenderer.WORLD, box.world, () -> Graph.provide(BOX, box, () -> Render.insert(props.children, box.root, null)));
		Graph.onCleanup(box.dispose);
		if (props.ref != null) props.ref(box);
		return box;
	}

	static function bind(n:helder.ui.Node, name:String, v:Dynamic)
		Render.isReactive(v) ? Graph.renderEffect(() -> Render.read(v), x -> NodeRenderer.setProperty(n, name, x)) : NodeRenderer.setProperty(n, name, Render.read(v));

	// the <Scene>'s camera orbiting target, driven by the pointers over its
	// box (OrbitControls: one finger or the left button turns it, two
	// pinch and move it, the right button moves it, the wheel zooms); its
	// props are OrbitControls' (a target bound to a signal follows it)
	public static function OrbitControls(props:{
		?camera:Camera,
		?target:Dynamic,
		?minDistance:Float,
		?maxDistance:Float,
		?minPitch:Float,
		?maxPitch:Float,
		?rotateSpeed:Float,
		?zoomSpeed:Float,
		?panSpeed:Float,
		?damping:Float,
		?enableRotate:Bool,
		?enableZoom:Bool,
		?enablePan:Bool,
		?enableTwist:Bool,
		?ref:helder.scene.view.OrbitControls->Void
	}):SceneNode {
		var box = Graph.use(BOX);
		if (box == null) throw "helder.scene: <OrbitControls> is in a <Scene>'s markup";
		var o = new helder.scene.view.OrbitControls(box, props.camera);
		if (props.minDistance != null) o.minDistance = props.minDistance;
		if (props.maxDistance != null) o.maxDistance = props.maxDistance;
		if (props.minPitch != null) o.minPitch = props.minPitch;
		if (props.maxPitch != null) o.maxPitch = props.maxPitch;
		if (props.rotateSpeed != null) o.rotateSpeed = props.rotateSpeed;
		if (props.zoomSpeed != null) o.zoomSpeed = props.zoomSpeed;
		if (props.panSpeed != null) o.panSpeed = props.panSpeed;
		if (props.damping != null) o.damping = props.damping;
		if (props.enableRotate != null) o.enableRotate = props.enableRotate;
		if (props.enableZoom != null) o.enableZoom = props.enableZoom;
		if (props.enablePan != null) o.enablePan = props.enablePan;
		if (props.enableTwist != null) o.enableTwist = props.enableTwist;
		if (props.target != null) {
			// (its value Dynamic: hxmc passes no function of a struct (Vec3) as one of another type)
			if (Render.isReactive(props.target)) Graph.renderEffect(() -> (Render.read(props.target) : Dynamic), (t:Dynamic) -> {
				o.target = t;
				o.look();
			}) else {
				o.target = Render.read(props.target);
				o.look();
			}
		}
		if (props.ref != null) props.ref(o);
		Graph.onCleanup(o.dispose);
		return SceneRenderer.createMarker("orbit-controls");
	}

	// a transform gizmo over the <Scene>'s box (TransformGizmo: a drag on a
	// handle moves, turns or scales of, the node; elsewhere the orbit's):
	// its props TransformGizmo's (of, a node or a signal of one, followed);
	// position, rotation, scale: signals a drag writes instead of the node
	public static function TransformGizmo(props:{
		?of:Dynamic,
		?mode:helder.view.graph.Read<helder.scene.view.TransformGizmo.GizmoMode>,
		?space:helder.view.graph.Read<helder.scene.view.TransformGizmo.GizmoSpace>,
		?snap:Float,
		?rotationSnap:Float,
		?scaleSnap:Float,
		?size:Float,
		?enabled:Bool,
		?position:helder.view.graph.Signal<Vec3>,
		?rotation:helder.view.graph.Signal<helder.math.Quat>,
		?scale:helder.view.graph.Signal<Vec3>,
		?onChange:helder.scene.view.TransformGizmo->Void,
		?ref:helder.scene.view.TransformGizmo->Void
	}):SceneNode {
		var box = Graph.use(BOX);
		if (box == null) throw "helder.scene: <TransformGizmo> is in a <Scene>'s markup";
		var g = new helder.scene.view.TransformGizmo(box);
		if (props.mode != null) {
			var v:Dynamic = props.mode;
			if (Render.isReactive(v)) Graph.renderEffect(() -> (Render.read(v) : Int), (m:Int) -> g.mode = cast m) else
				g.mode = Render.read(v);
		}
		if (props.space != null) {
			var v:Dynamic = props.space;
			if (Render.isReactive(v)) Graph.renderEffect(() -> (Render.read(v) : Int), (m:Int) -> g.space = cast m) else
				g.space = Render.read(v);
		}
		if (props.snap != null) g.snap = props.snap;
		if (props.rotationSnap != null) g.rotationSnap = props.rotationSnap;
		if (props.scaleSnap != null) g.scaleSnap = props.scaleSnap;
		if (props.size != null) g.size = props.size;
		if (props.enabled != null) g.enabled = props.enabled;
		// (signals written from its values, the node left to them)
		var position = props.position, rotation = props.rotation, scale = props.scale, change = props.onChange;
		g.writesNode = position == null && rotation == null && scale == null;
		g.onChange = x -> {
			if (position != null && x.mode == Translate) position(x.position);
			if (rotation != null && x.mode == Rotate) rotation(x.rotation);
			if (scale != null && x.mode == Scale) scale(x.scale);
			if (change != null) change(x);
		};
		if (props.of != null) {
			// (a node, or a signal of one: the gizmo follows it)
			if (Render.isReactive(props.of)) Graph.renderEffect(() -> (Render.read(props.of) : Dynamic), (n:Dynamic) -> g.node = n == null ? helder.scene.Node.NONE : (n : helder.scene.Node)) else
				g.node = Render.read(props.of);
		}
		if (props.ref != null) props.ref(g);
		Graph.onCleanup(g.dispose);
		return SceneRenderer.createMarker("transform-gizmo");
	}

	// an on-screen stick drawn over the ui (helder.scene.input.VirtualStick,
	// which InputMap bind): at rest at left, bottom (points from the lower
	// left), where the thumb holds it once it does; the pointer goes through
	// it (StickNode)
	public static function Stick(props:{bind:helder.scene.input.VirtualStick, ?left:Float, ?bottom:Float, ?color:helder.gfx.Color, ?knob:helder.gfx.Color}):helder.ui.Node {
		var n = new StickNode(props.bind);
		if (props.left != null) n.restLeft = props.left;
		if (props.bottom != null) n.restBottom = props.bottom;
		if (props.color != null) n.color = props.color;
		if (props.knob != null) n.knobColor = props.knob;
		Graph.onCleanup(() -> props.bind.changed = null);
		return n;
	}

	// ui inside a scene: its children ui's markup, over the <Scene>'s box at
	// its node's place (centred; position, as any node's)
	public static function Ui(props:{?position:Vec3, ?children:UiView}):SceneNode {
		var box = Graph.use(BOX);
		if (box == null) throw "helder.scene: <Ui> is in a <Scene>'s markup";
		var n = SceneRenderer.createElement("ui");
		if (props.position != null) n.node.position = props.position;
		var overlay = new helder.ui.Node("ui");
		overlay.style = helder.ui.Style.of({position: Absolute});
		box.append(overlay);
		box.overlays.push({node: n, ui: overlay, x: Math.NaN, y: Math.NaN});
		Render.insert(props.children, overlay, null);
		Graph.onCleanup(() -> {
			box.remove(overlay);
			box.overlays = box.overlays.filter(o -> o.ui != overlay);
		});
		return n;
	}
}
