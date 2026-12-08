package helder.view;

#if macro
import haxe.macro.Expr;

// ViewRuntime's fields, each renderer's runtime made from them
// (HostMacro.runtime): state ViewRuntime's build macro gives, apart from
// HostMacro's memos so that hxmc's module cache sees it as such (a module
// that makes a runtime is typed with ViewRuntime). Kept across a
// compilation server's builds: ViewRuntime's module may be cached.
class ViewTemplate {
	@:persistent public static var fields:Null<Array<Field>> = null;
}
#end
