// A component pinned to a renderer by its return type (ViewOf<R>, R's node)
// in another renderer's markup is an error at its tag.
// expect: WrongRenderer.hx:11: characters
// expect: helder.app.view: <Mark> is OtherRenderer's markup (it returns helder.app.view.ViewOf<OtherRenderer>), not TestRenderer's
class WrongRenderer implements helder.app.view.Markup {
	static function Mark(props:{}):helder.app.view.ViewOf<OtherRenderer>
		return <mark/>;

	static function main() {
		helder.app.view.Render.render(<div>
			<Mark/>
		</div>, new TestRenderer.TestNode(Element, "root"));
	}
}
