use crate::dom::{Dom, Handle};
use html5ever::{
    TokenizerResult,
    buffer_queue::BufferQueue,
    tokenizer::{EndTag, StartTag, Tag, Token, TokenSink, TokenSinkResult, Tokenizer},
    tree_builder::{TreeBuilder, TreeSink},
};

/// EPUB 的 XHTML 允许空的脚本、样式和标题。HTML5 会忽略这些标签的自闭合记号，
/// 接下来整章都可能被当成脚本内容。只在分词器确实要进入文本模式时补上结束标签，
/// 保留原来的节点顺序，也不会误改注释、属性值、脚本字符串或 SVG 里的标签。
struct XhtmlTree(TreeBuilder<Handle, Dom>);

impl TokenSink for XhtmlTree {
    type Handle = Handle;

    fn process_token(&self, token: Token, line: u64) -> TokenSinkResult<Handle> {
        let Token::TagToken(tag) = token else {
            return self.0.process_token(token, line);
        };
        if !tag.self_closing || tag.kind != StartTag {
            return self.0.process_token(Token::TagToken(tag), line);
        }
        let name = tag.name.clone();
        let result = self.0.process_token(Token::TagToken(tag), line);
        if !matches!(result, TokenSinkResult::RawData(_)) {
            return result;
        }
        let end = Tag {
            name,
            kind: EndTag,
            self_closing: false,
            attrs: Vec::new(),
            had_duplicate_attributes: false,
        };
        self.0.process_token(Token::TagToken(end), line)
    }

    fn end(&self) {
        self.0.end();
    }

    fn adjusted_current_node_present_but_not_in_html_namespace(&self) -> bool {
        self.0
            .adjusted_current_node_present_but_not_in_html_namespace()
    }
}

pub(super) fn parse(input: &[u8], optimized: bool) -> Dom {
    let dom = if optimized {
        Dom::with_options(true)
    } else {
        Dom::new()
    };
    let tree = TreeBuilder::new(dom, Default::default());
    let tokenizer = Tokenizer::new(XhtmlTree(tree), Default::default());
    let buffer = BufferQueue::default();
    buffer.push_back(String::from_utf8_lossy(input).as_ref().into());
    // 与 html5ever 的文档解析器一样，遇到脚本只继续解析，绝不执行。
    while !matches!(tokenizer.feed(&buffer), TokenizerResult::Done) {}
    tokenizer.end();
    tokenizer.sink.0.sink.finish()
}

#[cfg(test)]
mod tests {
    use super::super::Html;
    use serde_json::json;

    #[test]
    fn empty_raw_text_elements_preserve_the_following_chapter() {
        let head = r#"<html xmlns="http://www.w3.org/1999/xhtml"><head>"#;
        let body = r#"</head><body><p id="a">甲</p><script src="b.js"/><p>乙</p></body></html>"#;
        let empty = r#"<title/><SCRIPT data-note=">" src="a.js" /><style/>"#;
        let paired = r#"<title></title><script data-note=">" src="a.js"></script><style></style>"#;
        for optimized in [false, true] {
            let read = |source: String| {
                Html::with_options(source.as_bytes(), optimized)
                    .convert(json!({"images": {}, "links": {}}), 0)
            };
            let actual = read(format!("{head}{empty}{body}"));
            let expected = read(
                format!("{head}{paired}{body}")
                    .replace(r#"<script src="b.js"/>"#, r#"<script src="b.js"></script>"#),
            );
            assert_eq!(actual["blocks"].as_array().unwrap().len(), 2);
            assert_eq!(actual["blocks"], expected["blocks"]);
        }
    }

    #[test]
    fn raw_text_lookalikes_do_not_leak_into_body() {
        let source = r#"<body><!-- <script/> --><p data-test="<style/>">one</p>
            <script>const s='<script/><p>hidden</p>';</script><p>two</p></body>"#;
        let result = Html::new(source.as_bytes()).convert(json!({"images": {}, "links": {}}), 0);
        let blocks = &result["blocks"];
        assert_eq!(blocks.as_array().unwrap().len(), 2);
        assert!(!blocks.to_string().contains("hidden"));
    }
}
