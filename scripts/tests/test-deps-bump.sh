#!/usr/bin/env bash
# Tests scripts/deps-bump.sh (#715) against a fixture checkout and stub swift/xcodebuild. Run: scripts/tests/test-deps-bump.sh
set -uo pipefail

here=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" &> /dev/null && pwd)
bump="$here/../deps-bump.sh"
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
failures=0
check() {
  if eval "$2"; then echo "ok   $1"; else echo "FAIL $1"; failures=$((failures + 1)); fi
}
export GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1 GIT_AUTHOR_NAME=t GIT_AUTHOR_EMAIL=t@t GIT_COMMITTER_NAME=t \
  GIT_COMMITTER_EMAIL=t@t

foo="https://github.com/o/Foo.git" bar="https://github.com/o/Bar" sparkle="https://github.com/sparkle-project/Sparkle"
resolved() { # file identity...
  mkdir -p "$(dirname "$1")"
  local f="$1" pins="" id
  shift
  for id in "$@"; do pins="$pins${pins:+,}{\"identity\": \"$id\", \"state\": {\"version\": \"0.0.0\"}}"; done
  echo "{\"pins\": [$pins], \"version\": 3}" > "$f"
}
project() { # dir, then "<url> <key> <version>" lines
  mkdir -p "$1"
  {
    echo '  "packages": ['
    while read -r url key version; do
      [[ -n "$url" ]] || continue
      printf '    {\n      "kind": "remote",\n      "repository": "%s",\n      "version": {\n        "%s": "%s",\n      },\n    }, {\n' \
        "$url" "$key" "$version"
    done <<< "$2"
    printf '      "kind": "local",\n      "path": "../../packages/A",\n    },\n  ],\n'
  } > "$1/project.xcproj"
}

fixture() {
  root="$work/root"
  rm -rf "$root"
  git init -q "$root"
  mkdir -p "$root/packages/A" "$root/packages/B" "$root/tools/T"
  printf '        .package(url: "%s", exact: "1.0.0"),\n        .package(url: "%s", exact: "2.0.0"),\n' "$foo" "$bar" \
    > "$root/packages/A/Package.swift"
  printf '        .package(url: "%s", exact: "2.0.0"),\n' "$bar" > "$root/packages/B/Package.swift"
  printf '        .package(url: "%s", exact: "1.0.0"),\n' "$foo" > "$root/tools/T/Package.swift"
  resolved "$root/packages/A/Package.resolved" foo bar
  resolved "$root/packages/B/Package.resolved" bar
  resolved "$root/tools/T/Package.resolved" foo
  project "$root/apps/mac/Percolator.xcodeproj" "$sparkle up-to-next-major-version 2.10.0
$foo up-to-next-major-version 1.0.0"
  resolved "$root/apps/mac/Percolator.xcodeproj/project.xcworkspace/xcshareddata/swiftpm/Package.resolved" sparkle foo bar
  project "$root/apps/ios/PercolatorCompanion.xcodeproj" ""
  resolved "$root/apps/ios/PercolatorCompanion.xcodeproj/project.xcworkspace/xcshareddata/swiftpm/Package.resolved" bar
  resolved "$root/apps/Percolator.xcworkspace/xcshareddata/swiftpm/Package.resolved" sparkle foo bar
  git -C "$root" add -A && git -C "$root" commit -q -m fixture
  rm -f "$work/calls"
}

# Stubs log "<tool> <cwd-relative-to-root> <args>"; STUB_FAIL=<tool> makes that one fail.
mkdir -p "$work/bin"
for tool in swift xcodebuild; do
  cat > "$work/bin/$tool" << EOF
#!/usr/bin/env bash
echo "$tool \$*" >> "$work/calls"
[[ "\${STUB_FAIL:-}" == $tool ]] && exit 1
exit 0
EOF
  chmod +x "$work/bin/$tool"
done
export PATH="$work/bin:$PATH"
calls() { cat "$work/calls" 2> /dev/null; }
changed() { git -C "$root" diff --name-only | sort | tr '\n' ' '; }

# A Package.swift dependency also in an app project: every pin rewritten, every package/project resolving it resolved.
fixture
export PERCOLATOR_DEPS_ROOT="$root"
out=$("$bump" foo 1.1.0 2>&1)
check "foo: exit 0" '[[ $? -eq 0 ]]'
check "foo: pins in A and T" 'grep -q "\"$foo\", exact: \"1.1.0\"" "$root/packages/A/Package.swift" &&
  grep -q "\"$foo\", exact: \"1.1.0\"" "$root/tools/T/Package.swift"'
check "foo: Bar pin untouched" 'grep -q "\"$bar\", exact: \"2.0.0\"" "$root/packages/A/Package.swift"'
check "foo: app requirement rewritten" '[[ "$(grep -A3 "$foo" "$root/apps/mac/Percolator.xcodeproj/project.xcproj")" == *"\"up-to-next-major-version\": \"1.1.0\""* ]]'
check "foo: Sparkle requirement untouched" '[[ "$(grep -A3 "$sparkle" "$root/apps/mac/Percolator.xcodeproj/project.xcproj")" == *"\"2.10.0\""* ]]'
check "foo: changed files" '[[ "$(changed)" == "apps/mac/Percolator.xcodeproj/project.xcproj packages/A/Package.swift tools/T/Package.swift " ]]'
check "foo: resolves A and T, not B" '[[ "$(calls | grep "^swift")" == "swift package resolve --package-path $root/packages/A
swift package resolve --package-path $root/tools/T" ]]'
check "foo: Mac project then workspace, not iOS" '[[ "$(calls | grep "^xcodebuild")" == "xcodebuild -resolvePackageDependencies -project $root/apps/mac/Percolator.xcodeproj -scheme Percolator
xcodebuild -resolvePackageDependencies -workspace $root/apps/Percolator.xcworkspace -scheme Percolator" ]]'
check "foo: packages before apps" '[[ "$(calls | head -n 1)" == swift* ]]'

# Identity is case-insensitive.
fixture
"$bump" Foo 1.1.0 > /dev/null 2>&1
check "Foo: same as foo" '[[ $? -eq 0 && "$(changed)" == *packages/A/Package.swift* ]]'

# An app-only dependency: its requirement's minimum moves (a resolved 2.10.1 would satisfy 2.10.0 and stay).
fixture
"$bump" sparkle 2.11.0 > /dev/null 2>&1
check "sparkle: exit 0" '[[ $? -eq 0 ]]'
check "sparkle: only the Mac project" '[[ "$(changed)" == "apps/mac/Percolator.xcodeproj/project.xcproj " ]]'
check "sparkle: requirement rewritten" '[[ "$(grep -A3 "$sparkle" "$root/apps/mac/Percolator.xcodeproj/project.xcproj")" == *"\"up-to-next-major-version\": \"2.11.0\""* ]]'
check "sparkle: no package resolve" '! calls | grep -q "^swift"'
check "sparkle: Mac project + workspace" '[[ "$(calls | grep -c "^xcodebuild")" == 2 ]]'

# Reaching an app through a local package (iOS resolves Bar only via packages/A).
fixture
"$bump" bar 2.0.1 > /dev/null 2>&1
check "bar: exit 0" '[[ $? -eq 0 ]]'
check "bar: A and B resolved" '[[ "$(calls | grep -c "^swift")" == 2 ]]'
check "bar: iOS project with its scheme" 'calls | grep -qx "xcodebuild -resolvePackageDependencies -project $root/apps/ios/PercolatorCompanion.xcodeproj -scheme PercolatorCompanion"'
check "bar: three xcodebuild resolves" '[[ "$(calls | grep -c "^xcodebuild")" == 3 ]]'

# Refusals: nothing changed, nothing run.
fixture
"$bump" nope 1.0.0 > /dev/null 2>&1
check "unknown dependency: exit 2" '[[ $? -eq 2 ]]'
check "unknown dependency: untouched, nothing run" '[[ -z "$(changed)" && -z "$(calls)" ]]'
"$bump" foo latest > /dev/null 2>&1
check "bad version: exit 64" '[[ $? -eq 64 ]]'
"$bump" foo > /dev/null 2>&1
check "missing version: exit 64" '[[ $? -eq 64 ]]'
check "refusals: untouched, nothing run" '[[ -z "$(changed)" && -z "$(calls)" ]]'

# A failed resolve stops before the apps; non-zero.
fixture
STUB_FAIL=swift "$bump" foo 1.1.0 > /dev/null 2>&1
check "resolve failure: non-zero" '[[ $? -ne 0 ]]'
check "resolve failure: no app resolve" '! calls | grep -q "^xcodebuild"'

((failures == 0)) && echo "all passed" || { echo "$failures failed"; exit 1; }
