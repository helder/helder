import helder.core.math.Vec3;
import helder.scene.*;
import helder.scene.render.InstancedMesh;
import helder.scene.render.Light;
import helder.scene.render.Mesh;
import helder.scene.render.Material;
import helder.scene.render.Sprites;
import helder.scene.view.SceneRenderer;
import helder.app.view.*;
import helder.app.view.Flow.*;
import helder.app.view.graph.Graph.*;
import helder.app.view.graph.Signal;

// helder.scene.view (bun run test 3d: natively): markup making a
// world's nodes, lights and cameras; properties bound to signals following
// them, struct values (Quat, Vec3, Vec4) inline through the typed setters,
// set props written in place (DESIGN-MARKUP.md 10.1); Show adding and removing a
// subtree; For keyed rows; <instances> attaching an InstancedMesh; a spot
// light's shadow props (Light.castShadows, Light.shadow); <lod> (Lod's
// levels, a visible range).
class SceneUiCheck implements Markup {
	static var checks = 0;
	static var failed = 0;

	static function check(what:String, ok:Bool) {
		checks++;
		if (!ok) {
			failed++;
			Sys.println('SceneUiCheck: FAIL: $what');
		}
	}

	// (a check known to fail until its milestone lands, DESIGN-MARKUP.md 11:
	// said, not counted; one that passes is said too, to be made a check)
	static function known(what:String, ok:Bool)
		Sys.println('SceneUiCheck: ' + (ok ? 'known failure now passes (make it a check): $what' : 'known failure: $what'));

	static function main() {
		var world = new World();
		var x = signal(1.0);
		var pos = signal(new Vec3(1, 0, 0));
		var shown = signal(true);
		var moons = signal(["io", "europa"]);
		var rocks = new InstancedMesh(new Mesh(), 8);
		var clouds = new Sprites(null, new Material(), 4);
		var hi = new Mesh(), lo = new Mesh();
		Render.render(<node name="planet" position={pos}>
			<instances name="belt" of={rocks}/>
			<node name="ring" scale={new Vec3(2, 0.1, 2)}/>
			<light kind="point" intensity={() -> x() * 2} range={8.0}/>
			<Show when={shown}><node name="flag"/></Show>
			<For each={moons}>{m -> <node name={m()}/>}</For>
			<hemisphereLight name="sky" sky={new helder.core.math.Vec3(0.5, 0.6, 0.9)} ground={new helder.core.math.Vec3(0.3, 0.2, 0.1)} intensity={2}/>
			<sprites name="clouds" of={clouds} mode="axis"/>
			<mesh name="post"><cylinderGeometry radiusTop={0.2} height={1} flat/><toonMaterial steps={3}/></mesh>
			<spotLight name="lamp" range={12.0} castShadows shadowSize={512} shadowBias={0.002} shadowRadius={1.5}/>
			<lod name="tree" levels={[{mesh: hi, until: 0.15}, {mesh: lo}]} hysteresis={0.2} end={80.0}/>
		</node>, SceneRenderer.root(world));
		var planet = world.root.find("planet");
		check("made", !planet.isNone && planet.parent == world.root && !world.root.find("ring").isNone);
		check("a static property", world.root.find("ring").scale.x == 2);
		check("a bound property", planet.position.x == 1);
		x(3);
		flush();
		pos(new Vec3(3, 0, 0));
		flush();
		check("follows its signal", planet.position.x == 3);
		var light:Null<Light> = null;
		for (c in planet.children())
			if (Light.of(c) != null && Light.of(c).kind == Point) light = Light.of(c);
		check("a light, its bound intensity", light != null && light.kind == Point && light.intensity == 6 && light.range == 8);
		check("Show: there", !world.root.find("flag").isNone && world.inTree(world.root.find("flag")));
		var flag = world.root.find("flag");
		shown(false);
		flush();
		check("Show: taken out", world.root.find("flag").isNone && !world.inTree(flag));
		shown(true);
		flush();
		check("Show: back", !world.root.find("flag").isNone);
		check("For: rows", !world.root.find("io").isNone && !world.root.find("europa").isNone);
		moons(["europa", "ganymede"]);
		flush();
		check("For: a row removed, one added", world.root.find("io").isNone || !world.inTree(world.root.find("io")));
		check("For: the new row", !world.root.find("ganymede").isNone && world.inTree(world.root.find("ganymede")));
		check("instances: the set on its node", InstancedMesh.of(world.root.find("belt")) == rocks);
		var sky = Light.of(world.root.find("sky"));
		check("<hemisphereLight>: a hemisphere light, its sky and ground", sky != null && sky.kind == Hemisphere && sky.groundColor.x == 0.3 && sky.intensity == 2);
		check("<sprites>: the set on its node, its mode", InstancedMesh.of(world.root.find("clouds")) == clouds && clouds.mode == Axis);
		// (its parts, the mesh's geometry and material: made once a device is there)
		var post = SceneRenderer.of(world.root.find("post"));
		check("<mesh>'s <cylinderGeometry> and <toonMaterial>: its parts", post != null && post.geometryPart != null && post.geometryPart.tag == "cylinderGeometry"
			&& post.materialPart != null && post.materialPart.tag == "toonMaterial");
		var g = post.geometryPart.geometry();
		check("<cylinderGeometry>: Geometry.cylinder of its props (flat: a vertex a corner)", g.vertexCount == g.count && Math.abs(g.bounds.max.y - 0.5) < 1e-6);
		check("<toonMaterial>: Material.toon of its props", post.materialPart.material().steps == 3);
		var lamp = Light.of(world.root.find("lamp"));
		check("<spotLight castShadows shadowSize shadowBias shadowRadius>: its shadow", lamp != null && lamp.castShadows && lamp.shadow != null
			&& lamp.shadow.size == 512 && lamp.shadow.bias == 0.002 && lamp.shadow.radius == 1.5 && lamp.shadow.strength == null);
		var tree = world.root.find("tree");
		var lod = helder.scene.render.Lod.of(tree);
		check("<lod levels>: its levels", lod != null && lod.levels.length == 2 && lod.levels[0].until == 0.15 && lod.levels[1].until == null);
		check("<lod hysteresis>", lod != null && lod.hysteresis == 0.2);
		check("<lod>: its first level drawn", helder.scene.render.MeshRenderer.of(tree) == hi);
		var range = tree.world.store(helder.scene.render.Lod.RANGE).get(tree);
		check("<lod end>: a visible range", range != null && range.end == 80 && range.begin == 0);
		typed();
		shared();
		leaks();
		Sys.println('SceneUiCheck: $checks checks, ' + (failed == 0 ? "ok" : '$failed FAILED'));
		if (failed > 0) Sys.exit(1);
	}

	// (DESIGN-MARKUP.md 10.1: struct values inline, constant and reactive,
	// through each prop's typed setter; set props written in place)
	static final up = new Vec3(0, 1, 0);

	static function typed() {
		var world = new World();
		var angle = signal(0.5), lift = signal(1.0), red = signal(0.25), power = signal(2.0), kind = signal("point");
		Render.render(<node>
			<node name="turned" rotation={helder.core.math.Quat.axisAngle(up, angle())} position={new Vec3(0, lift(), 0)} scale={new Vec3(2, 2, 2)}/>
			<node name="fixed" rotation={helder.core.math.Quat.axisAngle(up, 0.25)}/>
			<mesh name="painted" shape="box" color={new helder.core.math.Vec4(red(), 0, 0, 1)} roughness={0.75}/>
			<light name="bulb" kind={kind()} intensity={power()} range={6} castShadows/>
			<camera name="lens" fov={angle() * 2}/>
		</node>, SceneRenderer.root(world));
		var turned = world.root.find("turned"), fixed = world.root.find("fixed");
		inline function near(a:Float, b:Float)
			return Math.abs(a - b) < 1e-9;
		check("an inline Quat, reactive", near(turned.rotation.y, Math.sin(0.25)));
		check("an inline Quat, constant", near(fixed.rotation.y, Math.sin(0.125)));
		check("an inline Vec3, reactive and constant", turned.position.y == 1 && turned.scale.x == 2);
		angle(1.0);
		lift(3.0);
		flush();
		check("an inline Quat follows its signal", near(turned.rotation.y, Math.sin(0.5)));
		check("an inline Vec3 follows its signal", turned.position.y == 3);
		var painted = world.root.find("painted");
		var own = @:privateAccess SceneRenderer.of(painted).ownMaterial();
		check("an inline Vec4 on a mesh's own material", own.baseColor.x == 0.25 && own.roughness == 0.75);
		red(0.5);
		flush();
		check("its own material's colour in place", @:privateAccess SceneRenderer.of(painted).ownMaterial() == own && own.baseColor.x == 0.5);
		var bulb = world.root.find("bulb"), light = Light.of(bulb);
		check("a light's set props", light.kind == Point && light.intensity == 2 && light.range == 6 && light.castShadows);
		power(5.0);
		flush();
		check("a light's intensity in place (the same Light)", Light.of(bulb) == light && light.intensity == 5);
		kind("spot");
		flush();
		var spot = Light.of(bulb);
		check("a make prop (kind): a new light, its set props kept", spot.kind == Spot && spot.intensity == 5 && spot.range == 6 && spot.castShadows);
		var lens = Camera.of(world.root.find("lens"));
		check("a camera's fov in place", lens != null && near(lens.fovY, 2.0));
		world.dispose();
	}

	// geometry and material tags of the same props: one geometry, one
	// material (their meshes one instanced draw); a prop changed, its own
	static function shared() {
		var world = new World();
		var tint = signal(0.5);
		Render.render(<node>
			<mesh name="a"><cylinderGeometry radiusTop={0.2} height={1}/><lambertMaterial color={new helder.core.math.Vec4(1, 0, 0, 1)}/></mesh>
			<mesh name="b"><cylinderGeometry radiusTop={0.2} height={1}/><lambertMaterial color={new helder.core.math.Vec4(1, 0, 0, 1)}/></mesh>
			<mesh name="c"><cylinderGeometry radiusTop={0.2000001} height={1}/><lambertMaterial color={new helder.core.math.Vec4(tint(), 0, 0, 1)}/></mesh>
		</node>, SceneRenderer.root(world));
		inline function part(name:String)
			return SceneRenderer.of(world.root.find(name));
		var a = part("a"), b = part("b"), c = part("c");
		check("the same props: one geometry", a.geometryPart.geometry() == b.geometryPart.geometry());
		check("the same props: one material", a.materialPart.material() == b.materialPart.material());
		check("a number apart: a geometry of its own", a.geometryPart.geometry() != c.geometryPart.geometry());
		check("another colour: a material of its own", a.materialPart.material() != c.materialPart.material());
		var red = a.materialPart.material();
		tint(1.0);
		flush();
		check("a prop changed to another's: its material shared", c.materialPart.material() == red && red.baseColor.y == 0);
		tint(0.25);
		flush();
		check("changed again: its own, the others' kept", c.materialPart.material() != red && a.materialPart.material() == red
			&& b.materialPart.material() == red && c.materialPart.material().baseColor.x == 0.25);
		world.dispose();
	}

	// a <Show> of meshes toggled a hundred times and a For of them mounted and
	// unmounted: the world's live nodes where they started (2.4; M2 fixes
	// remove, which detaches its nodes but never disposes them)
	static function leaks() {
		var world = new World();
		var root = SceneRenderer.root(world);
		var shown = signal(true), rows = signal([for (k in 0...100) k]);
		var before = world.count;
		var dispose = Render.render(<node>
			<Show when={shown}><node name="a"><node name="b"/></node></Show>
			<For each={rows}>{k -> <node name="row"/>}</For>
		</node>, root);
		for (_ in 0...100) {
			shown(!shown.peek());
			flush();
		}
		rows([]);
		flush();
		rows([for (k in 0...100) k]);
		flush();
		dispose();
		flush();
		known('removed elements dispose their world nodes (${world.count - before} left of ${before} before)', world.count == before);
		world.dispose();
	}
}
