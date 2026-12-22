// Copyright (c) 2026 GT Reader contributors. GPL-3.0-only, see LICENSE.
//! 在实际纸面环境中重算样式；不再解析正文，也不改变任何正文坐标。
use super::selector::ElementRef;
use super::{Computed, Engine};
use serde_json::{Value, json};
use std::collections::HashMap;
pub fn evaluate(metadata: &Value) -> Value {
    let mut program = metadata["styleProgram"].clone();
    program["cssEnvironment"] = metadata["cssEnvironment"].clone();
    let Some(records) = program["nodes"].as_array() else {
        return json!({});
    };
    let dom = crate::dom::Dom::from_style_nodes(records);
    let Some(mut engine) = Engine::from_metadata(&program) else {
        return json!({"cssError":"无法恢复当前章节的条件样式"});
    };
    let mut computed: HashMap<usize, Computed> = HashMap::new();
    let mut variables: HashMap<usize, HashMap<String, String>> = HashMap::new();
    let mut result = serde_json::Map::new();
    // 分段阅读只在大章合并重复记录。小章直接返回，避免为少量样式建立索引。
    // 只数有样式的元素，不将文本和注释也算进去。
    const LARGE_SECTION: usize = 1024;
    let compact = metadata["compactSectionStyles"] == true
        && dom
            .nodes
            .borrow()
            .iter()
            .filter(|node| node.name.is_some())
            .nth(LARGE_SECTION - 1)
            .is_some();
    let mut table = compact.then(crate::style_table::StyleTable::new);
    if !engine.font_faces().is_empty() {
        result.insert("fontFaces".into(), json!(engine.font_faces()));
    }
    let mut stack = vec![dom.document.clone()];
    while let Some(node) = stack.pop() {
        if node.name.is_some() {
            let parent = node.parent.borrow().upgrade().map(|n| n.id);
            let vars = parent
                .and_then(|id| variables.get(&id))
                .cloned()
                .unwrap_or_default();
            let (style, vars) = engine.compute(
                &ElementRef::new(node.clone()),
                parent.and_then(|id| computed.get(&id)),
                &vars,
            );
            let mut record = style.to_json();
            record["fontSizeDeclared"] = json!(style.font_size_declared);
            // 显式设为继承字号与完全未声明的标题可能显示不同，须在登记之前写入。
            if let Some(table) = &mut table {
                record = json!(table.intern(record));
            }
            result.insert(node.id.to_string(), record);
            computed.insert(node.id, style);
            variables.insert(node.id, vars);
        }
        stack.extend(node.children.borrow().iter().rev().cloned());
    }
    if let Some(table) = table {
        result.insert("sectionStyles".into(), table.to_json());
    }
    Value::Object(result)
}
