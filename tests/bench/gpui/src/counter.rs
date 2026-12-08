use gpui::*;

struct Counter {
    count: usize,
}

impl Render for Counter {
    fn render(&mut self, _w: &mut Window, cx: &mut Context<Self>) -> impl IntoElement {
        div()
            .flex()
            .flex_col()
            .items_center()
            .gap(px(12.))
            .p(px(24.))
            .size_full()
            .bg(rgb(0xffffff))
            .child(div().text_size(px(32.)).child(format!("{}", self.count)))
            .child(div().id("plus").child("+1").on_click(cx.listener(|this, _, _, cx| {
                this.count += 1;
                cx.notify();
            })))
    }
}

fn main() {
    Application::new().run(|cx: &mut App| {
        let bounds = Bounds::centered(None, size(px(320.), px(200.)), cx);
        cx.open_window(WindowOptions { window_bounds: Some(WindowBounds::Windowed(bounds)), ..Default::default() }, |_, cx| cx.new(|_| Counter { count: 0 }))
            .unwrap();
    });
}
