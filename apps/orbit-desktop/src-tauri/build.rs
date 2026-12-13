fn main() {
    if std::env::var("CARGO_CFG_TARGET_OS").as_deref() == Ok("macos") {
        // Tauri embeds the Dock icon in the development executable.
        println!("cargo:rerun-if-changed=icons/icon.icns");
        println!("cargo:rerun-if-changed=src/dictation.m");
        cc::Build::new()
            .file("src/dictation.m")
            .flag("-fobjc-arc")
            .flag("-fblocks")
            .compile("orbit_speech");
        println!("cargo:rustc-link-lib=framework=Speech");
        println!("cargo:rustc-link-lib=framework=Foundation");
    }
    tauri_build::build()
}
