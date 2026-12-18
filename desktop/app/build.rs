//! The relay's address, its public key and the pairing page come from the Mac app's Info.plist.
fn main() {
    const PLIST: &str = "../../Resources/Info.plist";
    println!("cargo:rerun-if-changed={PLIST}");
    let text = std::fs::read_to_string(PLIST).unwrap_or_default();
    for (key, var) in [("SupabaseURL", "RELAY_URL"), ("SupabaseAnonKey", "RELAY_KEY"), ("PairingPageURL", "PAIRING_PAGE")] {
        let value = text.split_once(&format!("<key>{key}</key>")).and_then(|(_, r)| r.split_once("<string>")).and_then(|(between, r)| between.trim().is_empty().then_some(r))
            .and_then(|r| r.split_once("</string>")).map(|(v, _)| v.trim().replace("&amp;", "&")).unwrap_or_default();
        println!("cargo:rustc-env={var}={value}");
    }
    tauri_build::build()
}
