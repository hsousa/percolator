// Chromium sub-process entry point (renderer, GPU, utility/plugin). Linked alone into the four
// "Percolator Browser Host Helper*.app" bundles CEF expects in Contents/Frameworks. Unsandboxed for now (the host
// sets settings.no_sandbox; renderer sandbox #343).
#include "include/cef_app.h"
#include "include/wrapper/cef_library_loader.h"

int main(int argc, char* argv[]) {
  CefScopedLibraryLoader loader;
  if (!loader.LoadInHelper()) return 1;
  CefMainArgs args(argc, argv);
  return CefExecuteProcess(args, nullptr, nullptr);
}
