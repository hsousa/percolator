import Foundation

/// Objective-C source of the in-simulator helper (`xcrun simctl spawn <udid> <helper> set|get|status …`), compiled
/// lazily by `AXSettingsHelper` and cached by SHA-256 of this text + the SDK identity: any edit here recompiles.
/// Symbols were discovered with `grep` on the iphonesimulator SDK's `libAccessibility.tbd`: the exported Mach-O names
/// are `__AXS…`, so `dlsym` needs the name with ONE leading underscore (the table below stores them without it and
/// `sym` prepends it). Output: `key=value` lines on stdout. Exit 0 ok, 1 usage (validated before the library is
/// touched), 2 library/symbol missing. `-DAX_LIB_PATH="…"` overrides the dlopen path (host tests only).
public enum AXSettingsSource {
    public static let text = #"""
    #import <Foundation/Foundation.h>
    #include <dlfcn.h>
    #include <stdio.h>
    #include <string.h>

    #ifndef AX_LIB_PATH
    #define AX_LIB_PATH "/usr/lib/libAccessibility.dylib"
    #endif

    typedef void (*SetFn)(Boolean);
    typedef Boolean (*GetFn)(void);
    typedef void (*IntensityFn)(double);
    typedef struct { const char *key; const char *setter; const char *getter; } Toggle;
    typedef struct { const char *key; const char *setter; const char *getter; const char *intensity; } Filter;

    static const Toggle kToggles[] = {
        {"reduceMotion", "AXSSetReduceMotionEnabled", "AXSReduceMotionEnabled"},
        {"reduceTransparency", "AXSSetEnhanceBackgroundContrastEnabled", "AXSEnhanceBackgroundContrastEnabled"},
        {"buttonShapes", "AXSSetButtonShapesEnabled", "AXSButtonShapesEnabled"},
        {"voiceOver", "AXSVoiceOverTouchSetEnabled", "AXSVoiceOverTouchEnabled"},
    };

    // Colour filters share one master switch (display filter category) and are mutually exclusive (the filter type is
    // a single preference). The intensity setters take a double in [0, 1].
    static const char *kMasterSetter = "AXSDisplayFilterColorSetEnabled";
    static const char *kMasterGetter = "AXSDisplayFilterColorEnabled";
    static const Filter kFilters[] = {
        {"grayscale", "AXSGrayscaleSetEnabled", "AXSGrayscaleEnabled", NULL},
        {"protanopia", "AXSRedGreenFilterSetEnabled", "AXSRedGreenFilterEnabled", "AXSRedGreenFilterSetIntensity"},
        {"deuteranopia", "AXSGreenRedFilterSetEnabled", "AXSGreenRedFilterEnabled", "AXSGreenRedFilterSetIntensity"},
        {"tritanopia", "AXSBlueYellowFilterSetEnabled", "AXSBlueYellowFilterEnabled", "AXSBlueYellowFilterSetIntensity"},
    };
    #define FILTER_COUNT (sizeof(kFilters) / sizeof(kFilters[0]))

    static void *gLib;

    static void *sym(const char *name) {
        if (!gLib) {
            gLib = dlopen(AX_LIB_PATH, RTLD_NOW);
            if (!gLib) { fprintf(stderr, "libAccessibility unavailable: %s\n", dlerror()); return NULL; }
        }
        char mangled[160];
        snprintf(mangled, sizeof(mangled), "_%s", name);
        void *address = dlsym(gLib, mangled);
        if (!address) fprintf(stderr, "missing symbol %s\n", mangled);
        return address;
    }

    static const Toggle *findToggle(const char *key) {
        for (size_t i = 0; i < sizeof(kToggles) / sizeof(kToggles[0]); i++) {
            if (strcmp(kToggles[i].key, key) == 0) return &kToggles[i];
        }
        return NULL;
    }

    static int findFilterIndex(const char *name) {
        for (size_t i = 0; i < FILTER_COUNT; i++) {
            if (strcmp(kFilters[i].key, name) == 0) return (int)i;
        }
        return -1;
    }

    static int printToggle(const Toggle *t) {
        GetFn get = (GetFn)sym(t->getter);
        if (!get) return 2;
        printf("%s=%s\n", t->key, get() ? "on" : "off");
        return 0;
    }

    static int setToggle(const Toggle *t, bool on) {
        SetFn set = (SetFn)sym(t->setter);
        GetFn get = (GetFn)sym(t->getter);
        if (!set || !get) return 2;
        set(on);
        return printToggle(t);
    }

    // The effective filter: only one whose master switch AND own flag are both on.
    static int printFilter(void) {
        GetFn master = (GetFn)sym(kMasterGetter);
        GetFn getters[FILTER_COUNT];
        if (!master) return 2;
        for (size_t i = 0; i < FILTER_COUNT; i++) {
            getters[i] = (GetFn)sym(kFilters[i].getter);
            if (!getters[i]) return 2;
        }
        const char *active = "none";
        if (master()) {
            for (size_t i = 0; i < FILTER_COUNT; i++) {
                if (getters[i]()) { active = kFilters[i].key; break; }
            }
        }
        printf("colorFilter=%s\n", active);
        return 0;
    }

    // Resolves every symbol first (no partial state when one is missing). Disables the other filters FIRST, then sets the
    // intensity, enables the chosen filter and finally the master: `_AXSGrayscaleSetEnabled` also drives the master, so
    // a late grayscale(false) would switch a just-enabled colour filter back off.
    static int setFilter(int chosen) {
        SetFn setters[FILTER_COUNT];
        SetFn masterSet = (SetFn)sym(kMasterSetter);
        IntensityFn intensity = NULL;
        if (!masterSet) return 2;
        for (size_t i = 0; i < FILTER_COUNT; i++) {
            setters[i] = (SetFn)sym(kFilters[i].setter);
            if (!setters[i] || !sym(kFilters[i].getter)) return 2;
        }
        if (!sym(kMasterGetter)) return 2;
        if (chosen >= 0 && kFilters[chosen].intensity) {
            intensity = (IntensityFn)sym(kFilters[chosen].intensity);
            if (!intensity) return 2;
        }
        if (chosen >= 0) {
            for (size_t i = 0; i < FILTER_COUNT; i++) {
                if ((int)i != chosen) setters[i](false);
            }
            if (intensity) intensity(1.0);
            setters[chosen](true);
            masterSet(true);
        } else {
            for (size_t i = 0; i < FILTER_COUNT; i++) setters[i](false);
            masterSet(false);
        }
        return printFilter();
    }

    static int usage(void) {
        fprintf(stderr, "usage: set <key> <value> | get <key> | status\n");
        return 1;
    }

    int main(int argc, const char *argv[]) {
        @autoreleasepool {
            if (argc < 2) return usage();
            const char *cmd = argv[1];
            if (strcmp(cmd, "status") == 0 && argc == 2) {
                for (size_t i = 0; i < sizeof(kToggles) / sizeof(kToggles[0]); i++) {
                    int rc = printToggle(&kToggles[i]);
                    if (rc != 0) return rc;
                }
                return printFilter();
            }
            if (strcmp(cmd, "get") == 0 && argc == 3) {
                if (strcmp(argv[2], "colorFilter") == 0) return printFilter();
                const Toggle *t = findToggle(argv[2]);
                if (!t) { fprintf(stderr, "unknown key %s\n", argv[2]); return 1; }
                return printToggle(t);
            }
            if (strcmp(cmd, "set") == 0 && argc == 4) {
                if (strcmp(argv[2], "colorFilter") == 0) {
                    int chosen = -1;
                    if (strcmp(argv[3], "none") != 0) {
                        chosen = findFilterIndex(argv[3]);
                        if (chosen < 0) { fprintf(stderr, "unknown colorFilter %s\n", argv[3]); return 1; }
                    }
                    return setFilter(chosen);
                }
                const Toggle *t = findToggle(argv[2]);
                if (!t) { fprintf(stderr, "unknown key %s\n", argv[2]); return 1; }
                bool on = strcmp(argv[3], "on") == 0;
                if (!on && strcmp(argv[3], "off") != 0) { fprintf(stderr, "value must be on|off\n"); return 1; }
                return setToggle(t, on);
            }
            return usage();
        }
    }
    """#
}
