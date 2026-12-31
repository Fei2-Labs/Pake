// macOS: send the page's own print button to Pake's print command, whose panel
// offers the paper size. Tauri's replacement for window.print opens a panel
// without it. Where the page has no IPC, keep whatever was there before.
(function () {
  const invoke = window.__PAKE_NATIVE__?.core?.invoke;
  if (!invoke) return;
  const previousPrint = window.print;
  window.print = function () {
    invoke("print_page").catch(() => {
      if (typeof previousPrint === "function") previousPrint.call(window);
    });
  };
})();
