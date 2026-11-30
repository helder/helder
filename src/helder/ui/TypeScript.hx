package helder.ui;

// helder.ui for TypeScript programs (helder.typescript): windows and their
// markup (HTML's elements: see helder/view), the events handlers are given,
// the keys. Each class is the Haxe class `__haxe` names.
@:typescript("helder/ui")
@:typescript.classes(helder.ui.UiWindow, helder.ui.Page, helder.ui.Key, helder.ui.Clock)
@:typescript.renderers(helder.ui.HtmlRenderer)
@:typescript.types(helder.gfx.Color, helder.ui.Style, helder.ui.Theme, helder.ui.Token, helder.ui.TextAlign, helder.ui.ImageFit, helder.ui.PointerEvents, helder.canvas.Svg,
	helder.ui.SizeClass)
@:build(helder.typescript.api.Manifest.build())
class TypeScript {}
