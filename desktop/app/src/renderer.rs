//! Translate each desktop engine's renderer-exit event into one safe recovery.

use std::sync::Arc;

#[cfg(any(target_os = "linux", target_os = "windows"))]
use tauri::WebviewWindow;
use tauri::{AppHandle, Manager};

use crate::diagnostics::Diagnostics;

pub fn stopped(app: &AppHandle, label: &str) {
    let Some(guard) = app.try_state::<Arc<Diagnostics>>() else { return };
    app.state::<crate::open_events::OpenEvents>().discard_navigation(label);
    if !guard.renderer_failed(label) {
        return;
    }
    // Schedule outside the engine callback, so navigation isn't reentrant.
    let (handle, label) = (app.clone(), label.to_string());
    let _ = app.run_on_main_thread(move || {
        let Some(window) = handle.get_webview_window(&label) else { return };
        let library = format!("{}/", crate::security::ORIGIN).parse().expect("valid desktop origin");
        if window.navigate(library).is_err() {
            handle.state::<Arc<Diagnostics>>().record("could-not-reopen-library-after-renderer-stop");
        }
    });
}

#[cfg(target_os = "linux")]
pub fn observe(window: &WebviewWindow) {
    use webkit2gtk::WebViewExt;

    let (app, label) = (window.app_handle().clone(), window.label().to_string());
    let _ = window.with_webview(move |platform| {
        platform.inner().connect_web_process_terminated(move |_, _| stopped(&app, &label));
    });
}

#[cfg(target_os = "windows")]
pub fn observe(window: &WebviewWindow) {
    use webview2_com::Microsoft::Web::WebView2::Win32::*;
    use webview2_com::ProcessFailedEventHandler;

    let (app, label) = (window.app_handle().clone(), window.label().to_string());
    let _ = window.with_webview(move |platform| {
        let report = app.clone();
        let handler = ProcessFailedEventHandler::create(Box::new(move |_, args| {
            if let Some(args) = args {
                let mut kind = COREWEBVIEW2_PROCESS_FAILED_KIND::default();
                // SAFETY: WebView2 invokes the handler in the webview's COM
                // apartment. The output pointer is valid for this call.
                if unsafe { args.ProcessFailedKind(&mut kind) }.is_ok()
                    && matches!(
                        kind,
                        COREWEBVIEW2_PROCESS_FAILED_KIND_BROWSER_PROCESS_EXITED
                            | COREWEBVIEW2_PROCESS_FAILED_KIND_RENDER_PROCESS_EXITED
                            | COREWEBVIEW2_PROCESS_FAILED_KIND_FRAME_RENDER_PROCESS_EXITED
                    )
                {
                    stopped(&app, &label);
                }
            }
            Ok(())
        }));
        let mut token = 0;
        // SAFETY: with_webview runs in the controller's COM apartment. The
        // WebView2 instance owns the handler registration until it closes.
        let registered = unsafe {
            platform.controller().CoreWebView2().and_then(|view| view.add_ProcessFailed(&handler, &mut token))
        };
        if registered.is_err() {
            report.state::<Arc<Diagnostics>>().record("could-not-observe-renderer");
        }
    });
}
