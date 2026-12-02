import helder.scene.World;
import helder.scene.view.SceneRenderer;
import helder.app.view.*;

// A signal bound to a prop is checked by what it reads.
// expect: PropReads.hx:11: characters
// expect: <pointLight>'s color is a helder.core.math.Vec3, not a helder.app.view.graph.Signal<Float> (it reads a Float)
class PropReads implements Markup {
	static function main() {
		var power = helder.app.view.graph.Graph.signal(1.0);
		Render.render(<pointLight color={power}/>, SceneRenderer.root(new World()));
	}
}
