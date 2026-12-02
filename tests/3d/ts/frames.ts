// examples/ts-scene's scenes drawn headless from TypeScript (the 3d lane:
// tests/lanes/Scene.hx's scene), each frame against a golden image by RenderCheck's
// rule (FrameCheck):
//   glow     examples/glow's scene in TypeScript: Haxe's frame, glow.png
//   tsscene  the Showcase (the sample model, a point light, glowing
//            orbs): tsscene.png, which Scenes.hx's Haxe twin draws too
//   primitives, toon  Scenes.hx's phase 1 frames in TypeScript (twins.ts):
//            every Geometry generator; toon shading: their goldens
//
//   frames <scene> <golden.png> <out.png> [--bless]
import { FrameCheck } from "./frames/frame-check";
import {loaded} from "helder/app";
import {Model} from "helder/scene";
import { Glow, Showcase } from "../scenes/scene";
import { primitives, toon } from "./twins";

// (Scenes.TIME: the glow's phase)
const TIME = 2.0;

async function main() {
	const name = FrameCheck.args()[0];
	if (name === "primitives") {
		FrameCheck.run(device => primitives(device));
	} else if (name === "toon") {
		FrameCheck.run(device => toon(device));
	} else if (name === "glow") {
		FrameCheck.run(device => {
			const glow = new Glow(device);
			glow.at(TIME);
			return enc => glow.draw(enc);
		});
	} else {
		// (scene's own loader: helder.app.asset's model(path) went with scene's root of its own, part 2a)
		const sample = await loaded(Model.load("tests/3d/scenes/sample.glb"));
		FrameCheck.run(device => {
			const scene = new Showcase(device, sample);
			scene.at(TIME);
			return enc => scene.draw(enc);
		});
	}
}
main();
