package helder.scene.input;

// What drives an action (InputMap.bind): a key (helder.app.os's KeySym: a Latin-1
// key's unshifted character, 0xFF51..0xFF54 the arrows, 0x20 Space), a
// mouse button (1 left, 2 middle, 3 right; the first finger or pen down
// that no control took is the left button while it is down), a region of
// the window held down by the mouse or such a finger
// (x0, y0, x1, y1 from 0 to 1 of its width and height: on-screen
// buttons), keys as an axis's two directions (negative, positive), a
// gamepad's button or one of its sticks' axes, times scale (any pad;
// helder.app.os.Gamepads' standard layout: PadButton(0) is A, PadAxis(1, -1) the
// left stick up), past a dead zone. Fingers and pens (helder.app.os.Pointers,
// a press taken by the first zone it began in, held until it lifts): a
// finger held in a zone (Touch: the old Region, per finger), a look zone's
// drag as an axis (TouchDelta: axis 0 x, 1 y; the points dragged over a
// step times scale), an on-screen stick's axis (Stick: 0 x right, 1 y up),
// an on-screen button (Button).
@:typescript
enum Binding {
	Key(key:Int);
	Mouse(button:Int);
	Region(x0:Float, y0:Float, x1:Float, y1:Float);
	KeyAxis(negative:Int, positive:Int);
	PadButton(button:Int);
	PadAxis(axis:Int, scale:Float);
	Touch(zone:Zone);
	TouchDelta(axis:Int, zone:Zone, scale:Float);
	Stick(stick:VirtualStick, axis:Int);
	Button(button:VirtualButton);
}
