package helder.sprite;

import helder.view.Render;
import helder.view.graph.Graph;

// The tag for a SpriteBox in ui's markup, imported with
// import helder.sprite.SpriteTags.*:
//
//   <view flexGrow={1} onTap={tap} onPinch={pinch}>
//     <Sprites flexGrow={1} animate onReady={b -> sheet = b.add(image)} onDraw={draw}/>
//   </view>
class SpriteTags {
	public static function Sprites(props:{
		?flexGrow:Float,
		?width:helder.view.graph.Read<Dynamic>,
		?height:helder.view.graph.Read<Dynamic>,
		?style:helder.ui.Style,
		?animate:Bool,
		?density:Float,
		?background:helder.gfx.Color,
		?onReady:SpriteBatch->Void,
		?onDraw:(SpriteBatch, Float, Float) -> Void,
		?ref:SpriteBox->Void
	}):helder.ui.Node {
		var box = new SpriteBox();
		if (props.animate != null) box.animate = props.animate;
		if (props.background != null) box.background = props.background;
		if (props.density != null) box.density = props.density;
		box.onReady = props.onReady;
		box.onDraw = props.onDraw;
		if (props.flexGrow != null) box.style = box.style.with({flexGrow: props.flexGrow});
		if (props.width != null) bind(box, "width", props.width);
		if (props.height != null) bind(box, "height", props.height);
		if (props.style != null) box.style = props.style;
		Graph.onCleanup(box.dispose);
		if (props.ref != null) props.ref(box);
		return box;
	}

	static function bind(n:helder.ui.Node, name:String, v:Dynamic) {
		function set(x:Float)
			n.style = name == "width" ? n.style.with({width: x}) : n.style.with({height: x});
		Render.isReactive(v) ? Graph.renderEffect(() -> (Render.read(v) : Float), set) : set(Render.read(v));
	}
}
