// A root (a component returning RootView: <Surface>) in a renderer's
// markup is an error at its tag.
// expect: RootInMarkup.hx:15: characters
// expect: helder.app.view: <Window> is a root (it returns helder.app.view.RootView): UiWindow.run's or Render.open's content, not TestRenderer's markup
class RootInMarkup implements helder.app.view.Markup {
	static function Window(props:{}):helder.app.view.RootView
		return null;

	static function main() {
		helder.app.view.Render.render(<div>
			<p/>
			<p/>
			<p/>
			<p/>
			<Window/>
		</div>, new TestRenderer.TestNode(Element, "root"));
	}
}
