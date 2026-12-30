#!/bin/zsh
# Builds build/Snapper.app and runs the tests. Signed with the Apple Development
# certificate when there is one, so macOS keeps the permissions after a rebuild.
# ffmpeg makes the GIFs and MP3s. A copy goes inside the app; set FFMPEG to use another one.
set -euo pipefail
ffmpeg="${FFMPEG:-$(whence -p ffmpeg || print "$HOME/bin/ffmpeg")}"
project_dir="${0:A:h}"
build_dir="$project_dir/build"
bundle_dir="$build_dir/Snapper.app"
flags=(-swift-version 5 -O -target arm64-apple-macos15.0)

mkdir -p "$bundle_dir/Contents/MacOS"
# Everything but main.swift is compiled once, then linked into both the app and the tests.
sources=("${(@f)$(ls "$project_dir"/Sources/*.swift | grep -v '/main.swift$')}")
xcrun swiftc $flags -wmo -num-threads 8 -enable-testing -parse-as-library -module-name SnapperKit \
    -emit-library -static -emit-module -emit-module-path "$build_dir/SnapperKit.swiftmodule" \
    -o "$build_dir/libSnapperKit.a" $sources
link=($flags -I "$build_dir" -L "$build_dir" -lSnapperKit)
xcrun swiftc $link "$project_dir/Tests/main.swift" -o "$build_dir/tests" &
tests_build=$!
xcrun swiftc $link "$project_dir/Sources/main.swift" -o "$bundle_dir/Contents/MacOS/Snapper"
wait $tests_build
cp -L "$ffmpeg" "$bundle_dir/Contents/MacOS/ffmpeg"
cp "$project_dir/Info.plist" "$bundle_dir/Contents/Info.plist"

identity="$(security find-identity -v -p codesigning | awk '/Apple Development/ {print $2; exit}')"
codesign --force --sign "${identity:--}" "$bundle_dir/Contents/MacOS/ffmpeg"
codesign --force --sign "${identity:--}" --identifier local.ai.Snapper "$bundle_dir"

"$build_dir/tests" "$build_dir/test-output" "$ffmpeg"
print "Built: $bundle_dir"
