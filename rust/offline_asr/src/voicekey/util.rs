use std::path::{Path, PathBuf};

pub fn data_file(data_dir: &Path, name: &str) -> PathBuf {
    data_dir.join(name)
}

pub fn now_ms() -> u64 {
    std::time::SystemTime::now()
        .duration_since(std::time::UNIX_EPOCH)
        .unwrap_or_default()
        .as_millis() as u64
}

pub fn rand_lower(n: usize) -> String {
    use rand::Rng;
    let mut rng = rand::thread_rng();
    (0..n).map(|_| rng.gen_range(b'a'..=b'z') as char).collect()
}

fn cjk(c: char) -> bool {
    matches!(c as u32, 0x2E80..=0x9FFF | 0xF900..=0xFAFF | 0xFF00..=0xFFEF)
}

pub fn join_sentences(parts: &[String]) -> String {
    let mut output = String::new();
    for text in parts.iter().filter(|text| !text.is_empty()) {
        if let (Some(left), Some(right)) = (output.chars().last(), text.chars().next()) {
            if !cjk(left) && !cjk(right) {
                output.push(' ');
            }
        }
        output.push_str(text);
    }
    output
}
