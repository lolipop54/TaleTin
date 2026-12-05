//! 只从链接状态层叠中取颜色，共用普通文字样式的选择器判断。
use std::collections::HashMap;

use super::{Computed, ElementRef, Engine, LinkPseudoClass};
use crate::css::style::LinkInk;

impl Engine {
    /// 计算一个元素的作者样式。`parent` 是父元素的计算结果；返回时带上本元素的
    /// 自定义属性表，供子元素继承。
    pub fn compute(
        &mut self,
        element: &ElementRef,
        parent: Option<&Computed>,
        parent_vars: &HashMap<String, String>,
    ) -> (Computed, HashMap<String, String>) {
        let (mut computed, vars) = self.compute_style(element, parent, parent_vars, None);
        if let Some(link) = computed.link_node {
            for (index, state) in [LinkPseudoClass::Visited, LinkPseudoClass::Active]
                .into_iter()
                .enumerate()
            {
                if !self.active.link_states[index] && self.link_states[index].is_none() {
                    continue;
                }
                // 动态状态只取字色。沿用现有规则层叠，颜色变化不重新测量正文。
                let inherited = parent.and_then(|p| p.link_ink[index].as_ref());
                let state_parent = inherited.zip(parent).map(|(ink, p)| {
                    let mut p = p.clone();
                    p.color.clone_from(&ink.color);
                    p.reader_text_ink = ink.reader_text;
                    p
                });
                let (styled, state_vars) = self.compute_style(
                    element,
                    state_parent.as_ref().or(parent),
                    inherited.map_or(parent_vars, |ink| &ink.vars),
                    Some((link, state)),
                );
                computed.link_ink[index] = Some(LinkInk {
                    color: styled.color,
                    reader_text: styled.reader_text_ink,
                    vars: state_vars,
                });
            }
        }
        (computed, vars)
    }
}
