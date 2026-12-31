import fs from "node:fs";
import path from "node:path";
import vm from "node:vm";
import { describe, expect, it, vi } from "vitest";

const read = (file) =>
  fs.readFileSync(path.join(process.cwd(), "src-tauri", file), "utf-8");

function load(invoke) {
  const previousPrint = vi.fn();
  const window = { print: previousPrint };
  if (invoke) window.__PAKE_NATIVE__ = { core: { invoke } };
  vm.runInNewContext(read("src/inject/print.js"), { window });
  return { window, previousPrint };
}

describe("printing from the page on macOS", () => {
  it("opens Pake's print panel, which offers the paper size", async () => {
    const invoke = vi.fn(() => Promise.resolve());
    const { window, previousPrint } = load(invoke);

    expect(window.print()).toBeUndefined();
    await Promise.resolve();

    expect(invoke.mock.calls).toEqual([["print_page"]]);
    expect(previousPrint).not.toHaveBeenCalled();
  });

  it("falls back to the previous print when the command is refused", async () => {
    const { window, previousPrint } = load(() =>
      Promise.reject(new Error("not allowed")),
    );

    window.print();
    await new Promise((resolve) => setTimeout(resolve, 0));

    expect(previousPrint).toHaveBeenCalledOnce();
  });

  it("leaves window.print alone without the native bridge", () => {
    const { window, previousPrint } = load();
    expect(window.print).toBe(previousPrint);
  });

  it("is granted to the page and shared by the Print menu item", () => {
    const capability = JSON.parse(read("capabilities/default.json"));
    expect(capability.permissions).toContain("allow-print-page");
    expect(read("src/app/menu.rs")).toContain("print::print_window(&window)");
    expect(read("src/app/window.rs")).toContain("../inject/print.js");
  });
});
