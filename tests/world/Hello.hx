import helder.app.ui.UiWindow;
import helder.app.view.*;

// World's report: a hello world with a CSS module's class links no opener, warns nowhere
class Hello implements Markup {
	static function main() {
		final css = helder.engine.css.CssModule.load("app.module.css");
		UiWindow.run(<div className={css.body}><h1>Hello world 123</h1></div>, {title: "Hello", width: 200, height: 100});
	}
}
