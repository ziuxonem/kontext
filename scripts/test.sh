#!/bin/sh
# Runs the test suite. With full Xcode, plain `swift test` works; with only the
# Command Line Tools, swift-testing must be pointed at explicitly.
set -e
# Shared compiler module cache (see ~/may/app/README.md), instead of one inside .build.
CACHE="-Xswiftc -module-cache-path -Xswiftc $HOME/may/app/swift-module-cache"
CLT=/Library/Developer/CommandLineTools/Library/Developer
if [ "$(xcode-select -p)" = "/Library/Developer/CommandLineTools" ]; then
  exec swift test $CACHE -Xswiftc -F -Xswiftc "$CLT/Frameworks" \
    -Xlinker -F -Xlinker "$CLT/Frameworks" \
    -Xlinker -rpath -Xlinker "$CLT/Frameworks" \
    -Xlinker -rpath -Xlinker "$CLT/usr/lib" "$@"
fi
exec swift test $CACHE "$@"
