use base64::{engine::general_purpose::STANDARD, Engine};
use objc2::MainThreadMarker;
use objc2_app_kit::{
    NSBitmapImageFileType, NSBitmapImageRep, NSFontWeightRegular, NSImage,
    NSImageSymbolConfiguration,
};
use objc2_foundation::{NSDictionary, NSString};
use std::{collections::BTreeMap, sync::OnceLock};

const SYMBOLS: &[(&str, &str, f64)] = &[
    ("server", "server.rack", 14.0),
    ("database", "cylinder", 14.0),
    ("note", "note.text", 14.0),
    ("auth", "number.circle", 14.0),
    ("appearance", "paintpalette", 13.0),
    ("terminal", "terminal", 13.0),
    ("sync", "arrow.triangle.2.circlepath", 13.0),
    ("about", "info.circle", 13.0),
    ("settings", "gearshape", 12.0),
    ("close", "xmark", 9.0),
    ("connected", "circle.fill", 8.0),
    ("disconnected", "circle", 11.0),
    ("warning", "exclamationmark.triangle", 11.0),
];

#[tauri::command]
pub(crate) fn workspace_macos_symbols(
    window: tauri::WebviewWindow,
) -> Result<&'static BTreeMap<&'static str, String>, String> {
    if !matches!(window.label(), "main" | "settings") || MainThreadMarker::new().is_none() {
        return Err("系统图标不可用".into());
    }

    static ICONS: OnceLock<BTreeMap<&'static str, String>> = OnceLock::new();
    Ok(ICONS.get_or_init(|| {
        SYMBOLS
            .iter()
            .filter_map(|&(id, name, size)| render_symbol(name, size).map(|png| (id, png)))
            .collect()
    }))
}

fn render_symbol(name: &str, size: f64) -> Option<String> {
    let style = NSImageSymbolConfiguration::configurationWithPointSize_weight(size * 2.0, unsafe {
        NSFontWeightRegular
    });
    let image = NSImage::imageWithSystemSymbolName_accessibilityDescription(
        &NSString::from_str(name),
        None,
    )?
    .imageWithSymbolConfiguration(&style)?;
    let tiff = image.TIFFRepresentation()?;
    let bitmap = NSBitmapImageRep::imageRepWithData(&tiff)?;
    // AppKit requires a dictionary with bitmap file property keys; this one is empty.
    let png = unsafe {
        bitmap.representationUsingType_properties(NSBitmapImageFileType::PNG, &NSDictionary::new())
    }?;
    Some(STANDARD.encode(png.to_vec()))
}
