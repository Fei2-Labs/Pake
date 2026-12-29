//! Printing the page with the paper size on the print panel.
//!
//! Wry's own print leaves `NSPrintPanel` at its default options, and those hide
//! the paper size, orientation and scaling, so a label page could only be
//! printed on whatever paper the printer defaults to.

use tauri::WebviewWindow;

/// Open the system print panel for `window`.
#[cfg(target_os = "macos")]
pub fn print_window(window: &WebviewWindow) -> tauri::Result<()> {
    window.with_webview(|webview| run_print_panel(&webview))
}

#[cfg(not(target_os = "macos"))]
pub fn print_window(window: &WebviewWindow) -> tauri::Result<()> {
    window.print()
}

#[cfg(target_os = "macos")]
fn panel_options(
    current: objc2_app_kit::NSPrintPanelOptions,
) -> objc2_app_kit::NSPrintPanelOptions {
    use objc2_app_kit::NSPrintPanelOptions as Options;

    current
        | Options::ShowsCopies
        | Options::ShowsPageRange
        | Options::ShowsPaperSize
        | Options::ShowsOrientation
        | Options::ShowsScaling
        | Options::ShowsPreview
}

#[cfg(target_os = "macos")]
fn run_print_panel(webview: &tauri::webview::PlatformWebview) {
    use objc2::msg_send;
    use objc2::rc::Retained;
    use objc2::runtime::AnyObject;
    use objc2_app_kit::{NSPrintInfo, NSPrintOperation, NSWindow};

    let view = webview.inner() as *mut AnyObject;
    let ns_window = webview.ns_window() as *mut NSWindow;
    if view.is_null() || ns_window.is_null() {
        eprintln!("[Pake] Failed to access WKWebView for printing");
        return;
    }

    // The shared info, as Wry uses, so the chosen paper is kept for the next
    // print. Zero margins: the page's own CSS sets them.
    let info = NSPrintInfo::sharedPrintInfo();
    info.setTopMargin(0.0);
    info.setRightMargin(0.0);
    info.setBottomMargin(0.0);
    info.setLeftMargin(0.0);

    // SAFETY: with_webview runs on the main thread with a live WKWebView and
    // its window, and printOperationWithPrintInfo: exists since macOS 11.
    unsafe {
        let operation: Retained<NSPrintOperation> =
            msg_send![view, printOperationWithPrintInfo: &*info];
        operation.setCanSpawnSeparateThread(true);
        let panel = operation.printPanel();
        panel.setOptions(panel_options(panel.options()));
        operation.runOperationModalForWindow_delegate_didRunSelector_contextInfo(
            &*ns_window,
            None,
            None,
            std::ptr::null_mut(),
        );
    }
}

#[cfg(all(test, target_os = "macos"))]
mod tests {
    use super::panel_options;
    use objc2_app_kit::NSPrintPanelOptions as Options;

    #[test]
    fn print_panel_offers_paper_size_and_keeps_existing_options() {
        let options = panel_options(Options::ShowsPrintSelection);
        for expected in [
            Options::ShowsPrintSelection,
            Options::ShowsCopies,
            Options::ShowsPageRange,
            Options::ShowsPaperSize,
            Options::ShowsOrientation,
            Options::ShowsScaling,
            Options::ShowsPreview,
        ] {
            assert!(options.contains(expected), "{expected:?}");
        }
    }
}
