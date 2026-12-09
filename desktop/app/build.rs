fn main() {
    let static_msvc_crt = std::env::var("CARGO_CFG_TARGET_ENV").as_deref() == Ok("msvc")
        && std::env::var("CARGO_CFG_TARGET_FEATURE")
            .is_ok_and(|features| features.split(',').any(|feature| feature == "crt-static"));
    if static_msvc_crt {
        // Cargo already selects the static UCRT. Tauri's default is a hybrid
        // static VC runtime and dynamic UCRT, which conflicts with that choice.
        let attributes = tauri_build::Attributes::new()
            .windows_attributes(tauri_build::WindowsAttributes::new().static_vc_runtime(false));
        tauri_build::try_build(attributes).expect("could not prepare the Windows application");
    } else {
        tauri_build::build();
    }
}
