use std::{fs, path::Path};

fn stage_assets(source: &Path, destination: &Path, names: &[&str]) {
    fs::create_dir_all(destination).expect("create asset directory");
    for name in names {
        let asset = source.join(name);
        println!("cargo:rerun-if-changed={}", asset.display());
        let target = destination.join(name);
        let contents = fs::read(asset).expect("read shared asset");
        if fs::read(&target).as_deref().ok() != Some(contents.as_slice()) {
            fs::write(target, contents).expect("stage shared asset");
        }
    }
}

fn main() {
    let resources = Path::new("../macos/Sources/PocketSSH/Resources");
    stage_assets(
        &resources.join("Editor"),
        Path::new("ui/editor-engine"),
        &["editor.js", "editor.css", "NOTICES.txt"],
    );
    stage_assets(
        &resources.join("Fonts"),
        Path::new("ui/fonts"),
        &["SourceCodePro-Regular.ttf", "SourceCodePro-LICENSE.md"],
    );
    tauri_build::build();
}
