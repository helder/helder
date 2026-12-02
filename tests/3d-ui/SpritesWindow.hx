import helder.scene.sprite.SpriteBatch;
import helder.scene.sprite.Sprites.*;
import helder.app.ui.UiWindow;
import helder.app.view.*;

// <Sprites> in a window's document (the 3d lane's, headless): its batch
// filled each frame, drawn in its <canvas>, the frame read back
class SpritesWindow implements Markup {
	static var red:Null<SpriteTexture> = null;

	static function main() {
		var px = haxe.io.Bytes.alloc(8 * 8 * 4);
		for (i in 0...64) px.setInt32(i * 4, 0xFF0000FF);
		var img = new helder.web.image.Image(8, 8, px);
		UiWindow.run(<div style="padding: 10px">
			<Sprites width={200} height={120} background={0xFF203040} onReady={b -> red = b.add(img)} onDraw={(b, w, h) -> b.image(red, 0, 0, 8, 8, 20, 20, 60, 40)}/>
		</div>, {title: "Sprites", width: 240, height: 160, ref: Frames.check(
			(px, w) -> [{what: "the sprite red", ok: Frames.red(px, w, 50, 40)}, {what: "the background its colour", ok: !Frames.white(px, w, 150, 100) && !Frames.red(px, w, 150, 100)}])});
	}
}
