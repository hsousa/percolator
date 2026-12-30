// Chromium sub-process entry point (renderer, GPU, utility/plugin). Linked alone into the four
// "Percolator Browser Host Helper*.app" bundles CEF expects in Contents/Frameworks. Sandboxed (#343): the sandbox is
// entered first, from libcef_sandbox.dylib in the framework, before the framework itself is loaded (CEF's order:
// cef_library_loader.h); Chromium picks the seatbelt profile per process type. Failure = exit 1, never run
// unsandboxed. Measured: with --no-sandbox on our command line (the host's settings.no_sandbox, or the switch passed
// to the host) Initialize still succeeds and leaves the process unsandboxed. So the host never sets no_sandbox and
// refuses that switch and the other sandbox-off ones (launch_switches.h ForbiddenSwitches); RealBrowserHostTests #9/#10.
//
// GPU process (#325, ADR 0072): Chromium draws pages into a remote CAContext the browser process only sees the id of. With
// that API missing it hands over each frame as an IOSurface instead, which the host shows and encodes (page_surface.h).
// CEF 158 has no switch for it, so in the GPU process CAContext answers that it lacks the method Chromium asks for.
#include <objc/message.h>
#include <objc/runtime.h>

#include <cstdio>
#include <cstring>

#include "include/cef_app.h"
#include "include/cef_sandbox_mac.h"
#include "include/wrapper/cef_library_loader.h"

namespace {

BOOL Responds(id self, SEL, SEL asked) {
  if (std::strcmp(sel_getName(asked), "contextWithCGSConnection:options:") == 0) return NO;
  return class_getClassMethod(reinterpret_cast<Class>(self), asked) != nullptr;
}

void HideRemoteLayers() {
  Class context = objc_getClass("CAContext");
  if (context && class_addMethod(object_getClass(reinterpret_cast<id>(context)), sel_registerName("respondsToSelector:"),
                                 reinterpret_cast<IMP>(Responds), "c@::"))
    return;
  std::fprintf(stderr, "GPU process: CAContext not found, pages will not be shown\n");
}

}  // namespace

int main(int argc, char* argv[]) {
  CefScopedSandboxContext sandbox;
  if (!sandbox.Initialize(argc, argv)) return 1;
  for (int i = 1; i < argc; i++) {
    if (std::strcmp(argv[i], "--type=gpu-process") == 0) HideRemoteLayers();  // before Chromium asks (it asks once)
  }
  CefScopedLibraryLoader loader;
  if (!loader.LoadInHelper()) return 1;
  CefMainArgs args(argc, argv);
  return CefExecuteProcess(args, nullptr, nullptr);
}
