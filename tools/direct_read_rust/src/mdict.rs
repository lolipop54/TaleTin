// Copyright (c) 2026 GT Reader contributors. GPL-3.0-only, see LICENSE.
use super::{GtScanResult, result};
use mdictlib::{KeyIndex, KeyIndexOptions, KeyOrdinal, MddFile, MdxFile};
use serde::Deserialize;
use serde_json::json;
use std::path::Path;
use std::{collections::HashSet, slice};

#[derive(Deserialize)]
struct Request {
    path: String,
    op: String,
    #[serde(default)]
    key: String,
    #[serde(default)]
    index: Option<String>,
}

// Resolve MDict redirects inside this source, preserving all physical homographs.
fn definitions(
    file: &MdxFile,
    index: Option<&KeyIndex>,
    key: &str,
    seen: &mut HashSet<String>,
    rows: &mut Vec<serde_json::Value>,
) -> Result<(), String> {
    if seen.len() >= 64 || !seen.insert(key.to_owned()) {
        return Ok(());
    }
    let located = match index {
        Some(idx) => file.locate_with_key_index(idx, key),
        None => file.locate(key),
    };
    if let Some(matches) = located.map_err(|e| e.to_string())? {
        for ordinal in matches.iter() {
            if let Some(entry) = file.entry_at(ordinal).map_err(|e| e.to_string())? {
                let html = entry.text().trim_matches('\0').trim();
                if let Some(target) = html.strip_prefix("@@@LINK=") {
                    definitions(file, index, target.trim(), seen, rows)?;
                } else {
                    rows.push(json!({"word": entry.key(), "html": html}));
                }
            }
        }
    }
    Ok(())
}

// The directory is the app-owned copy. A restored library can rebuild this cache.
fn key_index(file: &MdxFile, path: &Path) -> Result<KeyIndex, String> {
    let options =
        KeyIndexOptions::new().with_scratch_directory(path.parent().ok_or("词典缺少目录")?);
    let id = file
        .key_index_source_identity()
        .map_err(|e| e.to_string())?;
    if let Ok(index) = file.open_key_index(path, &id, &options) {
        return Ok(index);
    }
    let mut pending =
        tempfile::NamedTempFile::new_in(path.parent().unwrap()).map_err(|e| e.to_string())?;
    file.build_key_index(pending.as_file_mut(), &options, || false)
        .map_err(|e| e.to_string())?;
    pending.persist(path).map_err(|e| e.to_string())?;
    file.open_key_index(path, &id, &options)
        .map_err(|e| e.to_string())
}

// One lookup can refer to hundreds of glyphs from the same MDD. Reuse its
// key locator for the duration of the article and drop all readers on return.
static RESOURCES: std::sync::Mutex<Vec<(String, std::sync::Arc<MddFile>)>> =
    std::sync::Mutex::new(Vec::new());
fn open_resources(path: &str) -> Result<std::sync::Arc<MddFile>, String> {
    let mut cache = RESOURCES.lock().map_err(|_| "资源文件无法读取")?;
    if let Some((_, file)) = cache.iter().find(|(key, _)| key == path) {
        return Ok(file.clone());
    }
    let file = std::sync::Arc::new(MddFile::open(path).map_err(|e| e.to_string())?);
    if cache.len() >= 4 {
        cache.remove(0);
    }
    cache.push((path.to_owned(), file.clone()));
    Ok(file)
}

fn read(bytes: &[u8]) -> Result<Vec<u8>, String> {
    let req: Request = serde_json::from_slice(bytes).map_err(|e| e.to_string())?;
    if req.op == "finishResources" {
        RESOURCES
            .lock()
            .map_err(|_| "资源文件无法关闭")?
            .retain(|(path, _)| !Path::new(path).starts_with(&req.path));
        return Ok(vec![]);
    }
    if req.op == "checkMdd" {
        let file = MddFile::open(req.path).map_err(|e| e.to_string())?;
        file.key_at(KeyOrdinal::new(0)).map_err(|e| e.to_string())?;
        return Ok(vec![]);
    }
    if req.op == "resource" {
        return Ok(open_resources(&req.path)?
            .lookup(&req.key)
            .map_err(|e| e.to_string())?
            .map(|r| r.into_parts().1)
            .unwrap_or_default());
    }
    let file = MdxFile::open(req.path).map_err(|e| e.to_string())?;
    let index = req
        .index
        .as_ref()
        .map(|p| key_index(&file, Path::new(p)))
        .transpose()?;
    if req.op == "info" {
        file.entry_at(KeyOrdinal::new(0))
            .map_err(|e| e.to_string())?
            .ok_or("词典没有词条")?;
        return Ok(json!({"title": file.header().title(), "count":file.len()})
            .to_string()
            .into_bytes());
    }
    let mut rows = vec![];
    definitions(
        &file,
        index.as_ref(),
        &req.key,
        &mut HashSet::new(),
        &mut rows,
    )?;
    Ok(
        json!({"rows":rows, "styles": file.header().attribute("StyleSheet")})
            .to_string()
            .into_bytes(),
    )
}

#[unsafe(no_mangle)]
pub unsafe extern "C" fn gt_mdict_read(
    request: *const u8,
    length: usize,
    out: *mut GtScanResult,
    status: *mut u32,
) -> *mut Vec<u8> {
    let response = read(unsafe { slice::from_raw_parts(request, length) });
    unsafe {
        *status = u32::from(response.is_err());
    }
    let mut owner = Box::new(vec![]);
    result(response.unwrap_or_else(String::into_bytes), &mut owner, out);
    Box::into_raw(owner)
}

#[unsafe(no_mangle)]
pub unsafe extern "C" fn gt_mdict_close(handle: *mut Vec<u8>) {
    if !handle.is_null() {
        drop(unsafe { Box::from_raw(handle) });
    }
}
