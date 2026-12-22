// Copyright (c) 2026 GT Reader contributors. GPL-3.0-only, see LICENSE.
use super::*;

impl Html {
    pub fn anchor_positions(&self, metadata: Value) -> Value {
        if metadata["sectionAnchors"] == true {
            let keys = crate::html_anchors::section_targets(&self.dom);
            if keys.is_empty() {
                return json!({"ok":true,"keys":[],"points":{},"blocks":{}});
            }
            let build = self.build(metadata, 2, false);
            let mut result =
                crate::html_anchors::positions(&self.dom, &build.blocks, &build.maps, &keys);
            result["keys"] = Value::Array(keys);
            return result;
        }
        let wanted = metadata["anchors"].as_array().cloned().unwrap_or_default();
        // 长章链接仍用完整转换。普通目录只传回目标位置及所在块。
        let build = self.build(metadata, 2, true);
        crate::html_anchors::positions(&self.dom, &build.blocks, &build.maps, &wanted)
    }
}

impl Builder {
    // 普通段落只在查目录位置时走这里。沿用 trim_run 的空格和换行规则。
    // 空段不能占块号。原文片段的序号不变，后续还会用它们核对块内字位。
    pub(super) fn finish_position_text(&mut self, kind: &str) {
        let run = self.runs.pop().unwrap();
        let text = run.text.trim_matches([' ', '\n']);
        let pieces = std::mem::take(&mut self.pieces);
        if !text.is_empty() {
            let id = self.next();
            self.blocks
                .push(json!({"id": id, "kind": kind, "runs": [text]}));
            self.maps.push(Value::Array(vec![
                Value::String(id),
                Value::Array(pieces),
                json!([]),
            ]));
            self.pending_margin = None;
        }
    }
}
