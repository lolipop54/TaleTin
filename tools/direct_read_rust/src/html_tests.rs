use super::*;
#[cfg(test)]
mod unified_css_tests {
    use super::*;
    use serde_json::json;

    fn convert(html: &str, css: &str) -> Value {
        let document = Html::new(html.as_bytes());
        document.convert(
            json!({
                "images": {},
                "links": {},
                "displaySource": true,
                "cssSources": [{"path": "OEBPS/ch.xhtml", "text": css, "inline": true}],
                "cssFiles": {},
            }),
            0,
        )
    }

    #[test]
    fn legacy_style_table_still_feeds_old_path() {
        let document = Html::new(b"<body><p>a</p></body>");
        let result = document.convert(
            json!({
                "images": {},
                "links": {},
                "styles": {
                    "v": 1,
                    "rules": [
                        {"sel": [{"t": "p"}], "spec": 1, "order": 0, "p": {"a": 2}}
                    ]
                }
            }),
            0,
        );
        assert_eq!(result["blocks"][0]["align"], "center");
    }

    #[test]
    fn author_css_reaches_block_and_runs() {
        let result = convert(
            r#"<body><p class="lead">普通 <b>粗</b> <span style="color: #00ff00">绿</span></p></body>"#,
            r#"
            p { color: #ff0000; font-size: 1.5em; margin: 1em 0; text-indent: 0; }
            .lead { text-align: center; }
            b { font-weight: normal; }
            "#,
        );
        let blocks = result["blocks"].as_array().unwrap();
        assert_eq!(blocks.len(), 1);
        let block = &blocks[0];
        assert_eq!(block["align"], "center");
        assert_eq!(block["noIndent"], true);
        let runs = block["runs"].as_array().unwrap();
        let text = runs
            .iter()
            .map(|run| {
                run["text"]
                    .as_str()
                    .unwrap_or_else(|| run.as_str().unwrap())
            })
            .collect::<String>();
        // 样式边界裁掉两侧空格，这是旧转换器的既有正文口径；新 CSS 不能改它。
        assert_eq!(text, "普通粗绿");
        // b 被 CSS 改成 normal：语义标签的粗体要被明确覆盖，最终没有 bold run。
        assert!(text.contains("粗"));
        assert!(
            !runs
                .iter()
                .any(|run| run.get("bold") == Some(&Value::Bool(true)))
        );
        // 行内样式颜色进入 run；字号倍数继承 1.5。
        let green = runs
            .iter()
            .find(|run| run["text"] == "绿")
            .expect("green run");
        assert_eq!(green["c"].as_u64(), Some(0xff00ff00));
        assert_eq!(green["fs"], 1.5);
    }

    #[test]
    fn important_beats_inline_normal_but_not_inline_important() {
        let result = convert(
            r#"<body><p style="color: blue">a</p><p style="color: blue">b</p></body>"#,
            r#"p { color: red !important; } p + p { color: green !important; }"#,
        );
        let blocks = result["blocks"].as_array().unwrap();
        let first = blocks[0]["runs"][0]["c"].as_u64().unwrap();
        let second = blocks[1]["runs"][0]["c"].as_u64().unwrap();
        assert_eq!(first, 0xffff0000);
        assert_eq!(second, 0xff008000);
    }

    #[test]
    fn variables_are_scoped_to_ancestors() {
        let result = convert(
            r#"<body><div style="--x: #ff0000"><p>a</p></div><p>b</p></body>"#,
            r#"p { color: var(--x, #0000ff); }"#,
        );
        let blocks = result["blocks"].as_array().unwrap();
        assert_eq!(blocks[0]["runs"][0]["c"].as_u64(), Some(0xffff0000));
        assert_eq!(blocks[1]["runs"][0]["c"].as_u64(), Some(0xff0000ff));
    }
}

#[test]
fn toc_positions_keep_text_and_links() {
    let samples = [
        "<p id='a'>  甲◎😀  乙 </p><p>丙<a name='b'></a>丁</p>",
        "<h2 id='a'>首章</h2><p>引文<a href='#a'><sup>1</sup></a><span id='b'>续行</span></p>",
        "<p id='a'>甲 <b>乙</b><br/> 丙</p><p id='b'> 丁 </p>",
        "<p id='a'>甲<br/> <i>乙</i></p><p id='b'>丙</p>",
        "<p><a id='a'></a>注 释<a href='#b'>尾注</a></p><aside id='b'>正文</aside>",
        "<p id='a'> </p><p id='b'>甲\t乙\u{3000}丙</p>",
        "<p id='a'>甲<img src='x'/>乙</p><p id='b'>图注</p>",
        "<p id='a'>甲</p><table><tr><td><p id='b'>乙</p></td></tr></table>",
        "<p id='a'>甲</p><pre>  丙\n 丁</pre><p id='b'>戊</p>",
        "<p id='a'>甲 <span style='color:red'> 乙 </span> 丙 </p><p id='b'>丁</p>",
    ];
    for body in samples {
        for source in [true, false] {
            let dom =
                Html::with_options(format!("<html><body>{body}</body></html>").as_bytes(), true);
            let meta = json!({"images":{"x":{"resource":"x","width":32,"height":26}},"links":{},"displaySource":source,"anchors":["a","b","missing"]});
            let old = dom.build(meta.clone(), 2, false);
            let new = dom.build(meta.clone(), 2, true);
            assert_eq!(new.positions_only, !source);
            if source || body.contains("<img") || body.contains("<br") {
                // 需要绘制数据的查询，以及带图或换行的首块保留完整内容。
                assert_eq!(new.blocks.first(), old.blocks.first(), "{body}");
            }
            assert_eq!(old.maps, new.maps, "{body}");
            assert_eq!(old.blocks.len(), new.blocks.len(), "{body}");
            let old_positions = crate::html_anchors::positions(
                &dom.dom,
                &old.blocks,
                &old.maps,
                meta["anchors"].as_array().unwrap(),
            );
            let actual = dom.anchor_positions(meta);
            assert_eq!(actual, old_positions, "{body}");
        }
    }
}
