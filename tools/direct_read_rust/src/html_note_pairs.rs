//! 只修正简化排版里的链接目标。原文、锚点和 CSS 选择器看到的属性全部保留。
use super::*;
use std::collections::HashMap;

struct Marker {
    node: usize,
    id: String,
    href: String,
}

// 注释区的段首回链和正文上标必须分开计数。普通目录中的数字链接不能参与配对。
fn note_start(node: &Handle, marker: &str) -> bool {
    let mut parent = node.parent.borrow().upgrade();
    while let Some(p) = parent {
        match tag(&p) {
            "p" | "li" | "dd" | "aside" => {
                let hint = attr(&p, "class").unwrap_or_default().to_ascii_lowercase();
                if !hint
                    .split_whitespace()
                    .any(|s| matches!(s, "fncontent" | "footnote" | "endnote" | "note" | "fn"))
                    && !matches!(
                        attr(&p, "epub:type").as_deref(),
                        Some("footnote" | "endnote")
                    )
                    && !matches!(
                        attr(&p, "role").as_deref(),
                        Some("doc-footnote" | "doc-endnote")
                    )
                {
                    return false;
                }
                return text_of(&p)
                    .trim_start()
                    .strip_prefix(marker)
                    .is_some_and(|rest| !rest.trim().is_empty());
            }
            "sup" | "span" | "small" | "font" | "b" | "strong" | "i" | "em" => {}
            _ => return false,
        }
        parent = p.parent.borrow().upgrade();
    }
    false
}

pub(super) fn resolve(dom: &Dom, metadata: &Value) -> HashMap<usize, String> {
    let mut result = HashMap::new();
    let Some(path) = metadata["documentPath"].as_str() else {
        return result;
    };
    let mut ids = HashSet::new();
    let mut duplicate = HashSet::new();
    let mut pairs: HashMap<String, [Vec<Marker>; 2]> = HashMap::new();
    let mut numbers = HashMap::new();
    for node in dom.nodes.borrow().iter() {
        let Some(id) = attr(node, "id").filter(|s| !s.is_empty()) else {
            continue;
        };
        if !ids.insert(id.clone()) {
            duplicate.insert(id.clone());
        }
        if tag(node) != "a" {
            continue;
        }
        let Some(href) = attr(node, "href") else {
            continue;
        };
        let raw = text_of(node);
        let label = raw.trim();
        if !looks_like_note_marker(label) {
            continue;
        }
        let number = note_marker_text(label);
        let note = note_start(node, label);
        if !note && !superscript_note_marker(node) {
            continue;
        }
        numbers.insert(id.clone(), (number.to_owned(), note));
        pairs.entry(number.to_owned()).or_default()[note as usize].push(Marker {
            node: node.id,
            id,
            href,
        });
    }

    // 仅接受同一文件内已确认的错号或纯 X 占位。遇到跨章注释、重复编号、
    // 另一处有效的同号引用时，保留原书落点，不能按 id 后缀猜编号。
    for (number, [refs, notes]) in pairs {
        let ([reference], [note]) = (refs.as_slice(), notes.as_slice()) else {
            continue;
        };
        if duplicate.contains(&reference.id) || duplicate.contains(&note.id) {
            continue;
        }
        let compatible = |from: &Marker, to: &Marker, to_note: bool| {
            let href = from.href.as_str();
            if href.len() >= 4 && href.bytes().all(|c| c == b'X') {
                return true;
            }
            let Some((_, dest)) = href.split_once('#') else {
                return false;
            };
            if metadata["links"][href].as_str() != Some(path) || duplicate.contains(dest) {
                return false;
            }
            dest == to.id
                || numbers
                    .get(dest)
                    .is_some_and(|(other, kind)| *kind == to_note && *other != number)
        };
        if !compatible(reference, note, true) || !compatible(note, reference, false) {
            continue;
        }
        for (from, to) in [(reference, note), (note, reference)] {
            if !from.href.split_once('#').is_some_and(|(_, id)| id == to.id) {
                result.insert(from.node, format!("{path}#{}", to.id));
            }
        }
    }
    result
}
