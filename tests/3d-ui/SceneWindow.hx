import helder.scene.view.Scene.*;
import helder.app.ui.UiWindow;
import helder.app.view.*;

// A <Scene> in a window's document (the 3d lane's, headless): a lit box
// drawn in its <canvas>, the frame read back, the box's pixel lit, the
// canvas's corner the clear colour, not the page's white
class SceneWindow implements Markup {
	static function main()
		UiWindow.run(<div style="padding: 10px">
			<Scene width={200} height={120}>
				<directionalLight intensity={3}/>
				<mesh shape="box"/>
			</Scene>
		</div>, {title: "Scene", width: 240, height: 160, ref: Frames.check(
			(px, w) -> [{what: "the box drawn in the middle", ok: Frames.bright(px, w, 120, 80)},
				{what: "the canvas's corner not the page's white", ok: !Frames.white(px, w, 30, 30)}])});
}
