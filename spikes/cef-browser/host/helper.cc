// Chromium sub-process entry point (renderer, GPU, utility). Copied into the
// four "PercolatorCEFHost Helper*.app" bundles CEF expects on macOS.
// Unsandboxed for now (the host sets settings.no_sandbox).
#include "include/cef_app.h"
#include "include/wrapper/cef_library_loader.h"

int main(int argc, char* argv[]) {
  CefScopedLibraryLoader loader;
  if (!loader.LoadInHelper()) return 1;
  CefMainArgs args(argc, argv);
  return CefExecuteProcess(args, nullptr, nullptr);
}
