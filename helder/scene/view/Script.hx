package helder.scene.view;

import helder.scene.Camera;
import helder.scene.World;
import helder.scene.render.Renderer;
import helder.engine.dom.Element;
import helder.scene.view.Scene.SceneContent;
// (the class by another name: this module's Scene is the function)
import helder.scene.view.Scene as SceneClass;

// helder.scene.view for TypeScript programs (helder/scene): <Scene>, a world
// drawn in a document's <canvas>, its children scene markup
@:typescript
function Scene(props:{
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
}):Element
	return SceneClass.Scene(props);
