package helder.ui;

// helder.ui for TypeScript programs (helder.typescript): windows and their
// markup (HTML's elements: see helder/view), the events handlers are given,
// the keys. Each class is the Haxe class `__haxe` names.
@:typescript("helder/ui")
@:typescript.classes(helder.ui.UiWindow, helder.ui.Event, helder.ui.Key, helder.ui.VirtualScroll, helder.ui.Selection, helder.ui.Clock, helder.ui.platform.WebViewEvent, helder.ui.platform.WebContent, helder.ui.platform.WebResponse)
@:typescript.classes(helder.ui.Node, helder.ui.TextNode, helder.ui.SafeArea)
@:typescript.types(helder.gfx.Color, helder.ui.Style, helder.ui.Theme, helder.ui.Token, helder.ui.EventType, helder.ui.TextAlign, helder.ui.ImageFit, helder.ui.PointerEvents, helder.ui.actions.ActionState, helder.ui.Placement, helder.ui.menu.Menu.MenuItem, helder.canvas.Svg,
	helder.ui.SizeClass)
@:typescript.functions(Surface = helder.ui.UiWindow.Surface)
@:typescript.functions(item = helder.ui.menu.Menus.menuItem, separator = helder.ui.menu.Menus.menuSeparator, submenu = helder.ui.menu.Menus.menuSubmenu,
	role = helder.ui.menu.Menus.menuRole, popup = helder.ui.menu.Menus.popup, resolve = helder.ui.menu.Menus.menuResolve)
@:build(helder.typescript.api.Manifest.build())
class TypeScript {}
