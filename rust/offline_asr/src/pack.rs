//! Tencent CDN model archive parsing with bounded extraction and atomic install.

use std::fs::{self, File, OpenOptions};
use std::io::{self, Read};
use std::path::{Path, PathBuf};

use anyhow::{bail, ensure, Context, Result};
use zip::ZipArchive;

use crate::model::Model;

const OUTER_MODEL_FILE: &str = "ime_asr_decoder_model.zip";
const VOCAB_FILE: &str = "dict.decoder.utf8.txt";
const MAX_NESTED_ARCHIVE_BYTES: u64 = 150 * 1024 * 1024;
const MAX_MODEL_FILE_BYTES: u64 = 512 * 1024 * 1024;
const MAX_VOCAB_FILE_BYTES: u64 = 16 * 1024 * 1024;

pub fn unpack(archive_path: &Path, target_dir: &Path) -> Result<()> {
    let parent = target_dir.parent().context("模型目录缺少父路径")?;
    fs::create_dir_all(parent)?;
    let staging = sibling_path(target_dir, "staging");
    let nested_path = sibling_path(target_dir, "nested.zip");
    let backup = sibling_path(target_dir, "previous");
    remove_file_or_dir(&staging)?;
    remove_file_or_dir(&nested_path)?;
    fs::create_dir(&staging)?;

    let result = (|| -> Result<()> {
        extract_nested_zip(archive_path, &nested_path)?;
        extract_model_files(&nested_path, &staging)?;
        fs::remove_file(&nested_path)?;

        // Loading the model catches truncated or structurally incompatible xnet
        // files before replacing a previously usable installation.
        drop(Model::load(&staging)?);
        replace_directory(&staging, target_dir, &backup)?;
        Ok(())
    })();

    if result.is_err() {
        let _ = remove_file_or_dir(&staging);
        let _ = remove_file_or_dir(&nested_path);
    }
    result
}

fn extract_nested_zip(archive_path: &Path, nested_path: &Path) -> Result<()> {
    let file = File::open(archive_path).context("无法打开下载的模型包")?;
    let mut archive = ZipArchive::new(file).context("腾讯模型包格式无效")?;
    let entry = archive
        .by_name(OUTER_MODEL_FILE)
        .context("模型包中缺少识别模型")?;
    ensure!(
        entry.size() > 0 && entry.size() <= MAX_NESTED_ARCHIVE_BYTES,
        "内层模型包大小异常"
    );
    let expected = entry.size();
    let mut output = OpenOptions::new()
        .write(true)
        .create_new(true)
        .open(nested_path)?;
    let copied = io::copy(&mut entry.take(MAX_NESTED_ARCHIVE_BYTES + 1), &mut output)?;
    output.sync_all()?;
    ensure!(copied == expected, "内层模型包长度不完整");
    Ok(())
}

fn extract_model_files(nested_path: &Path, staging: &Path) -> Result<()> {
    let file = File::open(nested_path)?;
    let mut archive = ZipArchive::new(file).context("内层识别模型包格式无效")?;
    let mut model_count = 0usize;
    let mut vocab_count = 0usize;
    let mut names = Vec::new();

    for index in 0..archive.len() {
        let entry = archive.by_index(index)?;
        let Some(path) = entry.enclosed_name() else {
            bail!("模型包包含不安全路径")
        };
        let Some(name) = path.file_name().and_then(|part| part.to_str()) else {
            continue;
        };
        if !entry.is_file() {
            continue;
        }
        let is_model = name.ends_with(".xnet");
        let is_vocab = name == VOCAB_FILE;
        if !is_model && !is_vocab {
            continue;
        }
        ensure!(
            !names.iter().any(|existing| existing == name),
            "模型文件名重复"
        );
        names.push(name.to_string());
        let limit = if is_model {
            model_count += 1;
            MAX_MODEL_FILE_BYTES
        } else {
            vocab_count += 1;
            MAX_VOCAB_FILE_BYTES
        };
        ensure!(
            entry.size() > 0 && entry.size() <= limit,
            "模型文件大小异常"
        );
        let expected = entry.size();
        let destination = staging.join(name);
        let mut output = OpenOptions::new()
            .write(true)
            .create_new(true)
            .open(destination)?;
        let copied = io::copy(&mut entry.take(limit + 1), &mut output)?;
        output.sync_all()?;
        ensure!(copied == expected, "模型文件解压长度不完整");
    }

    ensure!(model_count == 1 && vocab_count == 1, "模型包内容不完整");
    Ok(())
}

fn replace_directory(staging: &Path, target: &Path, backup: &Path) -> Result<()> {
    remove_file_or_dir(backup)?;
    let had_previous = target.exists();
    if had_previous {
        fs::rename(target, backup).context("无法保留原有模型")?;
    }
    if let Err(error) = fs::rename(staging, target) {
        if had_previous {
            let _ = fs::rename(backup, target);
        }
        return Err(error).context("无法启用新模型");
    }
    if had_previous {
        remove_file_or_dir(backup)?;
    }
    Ok(())
}

fn sibling_path(path: &Path, suffix: &str) -> PathBuf {
    let name = path
        .file_name()
        .and_then(|name| name.to_str())
        .unwrap_or("model");
    path.with_file_name(format!(".{name}.{suffix}"))
}

fn remove_file_or_dir(path: &Path) -> Result<()> {
    if path.is_dir() {
        fs::remove_dir_all(path)?;
    } else if path.exists() {
        fs::remove_file(path)?;
    }
    Ok(())
}

#[cfg(test)]
mod tests {
    use std::io::Write;
    use std::sync::atomic::{AtomicUsize, Ordering};

    use zip::write::SimpleFileOptions;
    use zip::ZipWriter;

    use super::*;

    static NEXT_TEMP_ID: AtomicUsize = AtomicUsize::new(0);

    fn temp_dir(label: &str) -> PathBuf {
        let id = NEXT_TEMP_ID.fetch_add(1, Ordering::Relaxed);
        let path = std::env::temp_dir().join(format!(
            "poemath-offline-asr-{label}-{}-{id}",
            std::process::id()
        ));
        fs::create_dir_all(&path).expect("create test directory");
        path
    }

    fn write_zip(path: &Path, entries: &[(&str, &[u8])]) {
        let file = File::create(path).expect("create test archive");
        let mut writer = ZipWriter::new(file);
        for (name, contents) in entries {
            writer
                .start_file(*name, SimpleFileOptions::default())
                .expect("start archive entry");
            writer.write_all(contents).expect("write archive entry");
        }
        writer.finish().expect("finish test archive");
    }

    #[test]
    fn extracts_only_the_model_and_vocabulary_files() {
        let root = temp_dir("selected-files");
        let archive = root.join("model.zip");
        let staging = root.join("staging");
        fs::create_dir(&staging).expect("create staging directory");
        write_zip(
            &archive,
            &[
                ("models/decoder.xnet", b"xnet-data"),
                ("dict.decoder.utf8.txt", b"word\t1\n"),
                ("metadata.json", b"ignored"),
            ],
        );

        extract_model_files(&archive, &staging).expect("extract model files");

        assert_eq!(
            fs::read(staging.join("decoder.xnet")).expect("read model"),
            b"xnet-data"
        );
        assert_eq!(
            fs::read(staging.join(VOCAB_FILE)).expect("read vocabulary"),
            b"word\t1\n"
        );
        assert!(!staging.join("metadata.json").exists());
        remove_file_or_dir(&root).expect("remove test directory");
    }

    #[test]
    fn rejects_archive_entries_that_escape_the_archive_root() {
        let root = temp_dir("unsafe-path");
        let archive = root.join("model.zip");
        let staging = root.join("staging");
        fs::create_dir(&staging).expect("create staging directory");
        write_zip(
            &archive,
            &[
                ("../escape.xnet", b"must-not-be-written"),
                ("dict.decoder.utf8.txt", b"word\t1\n"),
            ],
        );

        assert!(extract_model_files(&archive, &staging).is_err());
        assert!(fs::read_dir(&staging)
            .expect("read staging directory")
            .next()
            .is_none());
        remove_file_or_dir(&root).expect("remove test directory");
    }
}
