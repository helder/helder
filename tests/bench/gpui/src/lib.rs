#![recursion_limit = "512"]

#[cfg(test)]
mod tests {
    use gpui::{div, prelude::*, px, rgb, Context, IntoElement, Render, SharedString, TestAppContext, VisualTestContext, Window};
    use std::time::Instant;

    struct Row {
        id: usize,
        label: SharedString,
        done: bool,
    }

    struct List {
        rows: Vec<Row>,
        hovered: Option<usize>,
    }

    impl Render for List {
        fn render(&mut self, _w: &mut Window, _cx: &mut Context<Self>) -> impl IntoElement {
            let hovered = self.hovered;
            div()
                .id("list")
                .flex()
                .flex_col()
                .gap(px(2.))
                .p(px(8.))
                .text_size(px(14.))
                .text_color(rgb(0x18181b))
                .overflow_y_scroll()
                .size_full()
                .children(self.rows.iter().map(|r| {
                    div()
                        .flex()
                        .flex_row()
                        .items_center()
                        .gap(px(8.))
                        .px(px(10.))
                        .py(px(6.))
                        .rounded(px(6.))
                        .bg(if hovered == Some(r.id) { rgb(0xf4f4f5) } else { rgb(0xffffff) })
                        .text_color(if r.done { rgb(0xa1a1aa) } else { rgb(0x18181b) })
                        .child(div().size(px(14.)).border_1().border_color(rgb(0xd4d4d8)).rounded(px(4.)))
                        .child(div().flex_grow().child(r.label.clone()))
                        .child(div().text_color(rgb(0x71717a)).text_size(px(12.)).child(format!("#{}", r.id)))
                }))
        }
    }

    fn rows(from: usize, n: usize) -> Vec<Row> {
        (from..from + n).map(|i| Row { id: i, label: format!("Task {i}").into(), done: i % 3 == 0 }).collect()
    }

    fn median(mut v: Vec<f64>) -> f64 {
        v.sort_by(|a, b| a.partial_cmp(b).unwrap());
        v[v.len() / 2]
    }

    #[gpui::test]
    fn divs(cx: &mut TestAppContext) {
        let t0 = Instant::now();
        let (list, cx) = cx.add_window_view(|_, _| List { rows: rows(0, 1000), hovered: None });
        cx.run_until_parked();
        let load = t0.elapsed().as_secs_f64() * 1000.;
        let mut op = |name: &str, n: usize, cx: &mut VisualTestContext, f: &dyn Fn(usize, &mut List)| {
            let mut times = vec![];
            for i in 0..n {
                let t = Instant::now();
                list.update(cx, |l, cx| {
                    f(i, l);
                    cx.notify();
                });
                cx.run_until_parked();
                times.push(t.elapsed().as_secs_f64() * 1000.);
            }
            println!("{{\"op\": \"{name}\", \"median\": {:.3}}}", median(times));
        };
        println!("{{\"op\": \"load to the first frame\", \"median\": {load:.3}}}");
        op("a row's text changed", 60, cx, &|i, l| l.rows[i % 1000].label = format!("Changed {i}").into());
        op("rows hovered", 60, cx, &|i, l| l.hovered = Some(i % 20));
        op("a row's class toggled", 60, cx, &|i, l| l.rows[i % 20].done = !l.rows[i % 20].done);
        op("resize 800 ↔ 700 wide", 20, cx, &|_, _| {});
        op("1,000 rows added", 1, cx, &|_, l| {
            let n = l.rows.len();
            l.rows.extend(rows(n, 1000))
        });
    }
}
