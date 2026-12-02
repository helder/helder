import helder.app.ui.UiWindow;
import helder.app.view.*;

// World's report: a <table> links table layout, not the cascade
class OneTable implements Markup {
	static function main() {
		UiWindow.run(<table>
			<tr><td>a</td><td>b</td></tr>
		</table>, {title: "Table", width: 200, height: 100});
	}
}
