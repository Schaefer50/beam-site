#!/bin/zsh
# Builds libass (ASS/SSA subtitle renderer, ISC) so the native engine can
# draw styled anime/fansub subtitles itself, with FreeType (FTL), HarfBuzz
# (MIT) and FriBidi (LGPL-2.1) linked statically into the one binary.
#
# Output: libass.xcframework — ONE dynamic framework (libass) for tvOS,
# tvOS Simulator, iOS and iOS Simulator, arm64 — plus include/ass/ for the
# bridging header and the four licence files. Dynamic because FriBidi is
# LGPL 2.1: the whole binary has to stay a replaceable framework.
#
# Sources in src/ (checksums verified when downloaded, 2026-12-12):
#   libass-0.17.5.tar.xz, freetype-2.15.0.tar.xz, harfbuzz-15.2.0.tar.xz,
#   fribidi-1.0.18.tar.xz
#
# No pkg-config/pkgconf on this Mac, and none needed: libass's meson.build
# asks for freetype2, fribidi and harfbuzz with dependency(), which falls
# back to a subproject of the same name. The three sources are unpacked into
# libass's subprojects/ and --force-fallback-for makes meson build them
# in the same build (each overrides its dependency), all as static
# libraries. --wrap-mode nodownload: with plain forcefallback, the wraps
# FreeType ships made meson download libpng and zlib (2026-12-12).
# The dylib is then linked here by hand: libass.a force-loaded,
# the deps pulled in as needed, and only libass's public API (libass.sym)
# exported. FreeType is built without HarfBuzz, so there is no cycle, and
# without HVF (Apple hierarchical variable fonts: needs libhvf, which an
# ASS font never uses and tvOS/iOS 17 may not have).
#
# Needs meson and ninja (brew install meson ninja).
# Usage: ./build-libass.sh   (from this directory; ~2 minutes)
set -euo pipefail

HERE=${0:A:h}
VERSION=0.17.5
FREETYPE=2.15.0
HARFBUZZ=15.2.0
FRIBIDI=1.0.18
# Unpacked and built outside the project: it lives in iCloud Documents, and
# re-extracting thousands of source files there made iCloud leave 10,000
# "… 2" copies (2026-11-05). Only the finished framework lands here, and
# only by `sync_in`: deleting and re-creating it in place left 174 more
# (2026-11-07). It rewrites changed files in place and leaves the rest alone.
SCRATCH=${TMPDIR:-/tmp}/beam-libass-build
mkdir -p $SCRATCH
SRC=$SCRATCH/libass-$VERSION
WORK=$SCRATCH/build
OUT=$HERE
STAGE=$SCRATCH/out

# Into the project without deleting it first: unchanged files untouched,
# changed ones rewritten in place (iCloud sees an edit), stale ones removed.
sync_in() { mkdir -p $2 && rsync -a --checksum --inplace --delete $1/ $2/; }

rm -rf $SRC
tar -xJf $HERE/src/libass-$VERSION.tar.xz -C $SCRATCH
mkdir -p $SRC/subprojects
# Directory names = the dependency names libass asks for.
for pair in "freetype-$FREETYPE freetype2" "harfbuzz-$HARFBUZZ harfbuzz" "fribidi-$FRIBIDI fribidi"; do
  parts=(${=pair})
  tar -xJf $HERE/src/${parts[1]}.tar.xz -C $SRC/subprojects
  mv $SRC/subprojects/${parts[1]} $SRC/subprojects/${parts[2]}
done

# platform-name  sdk  target-triple  plist-platform
PLATFORMS=(
  "appletvos appletvos arm64-apple-tvos17.0 AppleTVOS"
  "appletvsimulator appletvsimulator arm64-apple-tvos17.0-simulator AppleTVSimulator"
  "iphoneos iphoneos arm64-apple-ios17.0 iPhoneOS"
  "iphonesimulator iphonesimulator arm64-apple-ios17.0-simulator iPhoneSimulator"
)

# minsize = -Os with -g (the debug info goes to the dSYM, then is stripped).
MESON_OPTIONS=(
  --buildtype minsize --default-library static
  --wrap-mode nodownload --force-fallback-for freetype2,fribidi,harfbuzz -Db_ndebug=true
  -Dfontconfig=disabled -Ddirectwrite=disabled -Dcoretext=enabled -Dlibunibreak=disabled
  -Dasm=enabled -Drequire-system-font-provider=true
  -Dtest=disabled -Dcompare=disabled -Dprofile=disabled -Dfuzz=disabled -Dcheckasm=disabled
  -Dfreetype2:harfbuzz=disabled -Dfreetype2:zlib=disabled -Dfreetype2:png=disabled
  -Dfreetype2:brotli=disabled -Dfreetype2:bzip2=disabled -Dfreetype2:tests=disabled
  -Dfreetype2:hvf=disabled
  -Dfribidi:docs=false -Dfribidi:tests=false -Dfribidi:bin=false
  -Dharfbuzz:glib=disabled -Dharfbuzz:gobject=disabled -Dharfbuzz:cairo=disabled
  -Dharfbuzz:chafa=disabled -Dharfbuzz:icu=disabled -Dharfbuzz:freetype=disabled
  -Dharfbuzz:png=disabled -Dharfbuzz:zlib=disabled -Dharfbuzz:tests=disabled
  -Dharfbuzz:docs=disabled -Dharfbuzz:utilities=disabled -Dharfbuzz:introspection=disabled
  -Dharfbuzz:raster=disabled -Dharfbuzz:vector=disabled -Dharfbuzz:gpu=disabled
  -Dharfbuzz:subset=disabled -Dharfbuzz:benchmark=disabled
)

build_one() {
  local name=$1 sdk=$2 target=$3
  local dir=$WORK/$name
  rm -rf $dir && mkdir -p $dir
  local cc=$(xcrun -sdk $sdk -f clang) cxx=$(xcrun -sdk $sdk -f clang++)
  local sysroot=$(xcrun -sdk $sdk --show-sdk-path)
  cat > $dir/cross.txt <<CROSS
[binaries]
c = ['$cc', '-target', '$target', '-isysroot', '$sysroot']
cpp = ['$cxx', '-target', '$target', '-isysroot', '$sysroot']
ar = '$(xcrun -sdk $sdk -f ar)'
strip = '$(xcrun -sdk $sdk -f strip)'

[built-in options]
c_link_args = ['-target', '$target', '-isysroot', '$sysroot']
cpp_link_args = ['-target', '$target', '-isysroot', '$sysroot']

[host_machine]
system = 'darwin'
cpu_family = 'aarch64'
cpu = 'arm64'
endian = 'little'
CROSS
  meson setup $dir/meson $SRC --cross-file $dir/cross.txt $MESON_OPTIONS \
    > $dir/setup.log 2>&1 || { tail -30 $dir/setup.log; exit 1; }
  ninja -C $dir/meson > $dir/build.log 2>&1 || { tail -30 $dir/build.log; exit 1; }
}

# Links the static archives into the framework binary. iOS/tvOS apps may
# only embed dylibs inside frameworks.
make_framework() {
  local name=$1 sdk=$2 target=$3 plist_platform=$4 dest=$5
  local build=$WORK/$name/meson fw=$dest/libass.framework
  rm -rf $dest && mkdir -p $fw
  sed 's/^/_/' $SRC/libass/libass.sym > $WORK/$name/exports.txt
  local deps=(${(f)"$(find $build/subprojects -name '*.a')"})
  # clang++: HarfBuzz is C++.
  xcrun -sdk $sdk clang++ -target $target -isysroot $(xcrun -sdk $sdk --show-sdk-path) \
    -dynamiclib -o $fw/libass -install_name @rpath/libass.framework/libass \
    -Wl,-force_load,$build/libass/libass.a $build/libass/libass_asm.a(N) $deps \
    -Wl,-exported_symbols_list,$WORK/$name/exports.txt -Wl,-dead_strip \
    -framework CoreText -framework CoreFoundation -framework CoreGraphics -liconv
  # Debug info goes into a dSYM shipped inside the xcframework, so a crash
  # in libass symbolicates; then stripped from the binary that ships.
  dsymutil $fw/libass -o $dest/libass.framework.dSYM
  strip -S -x $fw/libass
  cat > $fw/Info.plist <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
  <key>CFBundleExecutable</key><string>libass</string>
  <key>CFBundleIdentifier</key><string>org.libass.libass</string>
  <key>CFBundleName</key><string>libass</string>
  <key>CFBundlePackageType</key><string>FMWK</string>
  <key>CFBundleShortVersionString</key><string>$VERSION</string>
  <key>CFBundleVersion</key><string>$VERSION</string>
  <key>CFBundleSupportedPlatforms</key><array><string>$plist_platform</string></array>
  <key>MinimumOSVersion</key><string>17.0</string>
</dict></plist>
PLIST
  write_privacy_manifest $fw/libass $fw/PrivacyInfo.xcprivacy
}

# Apple's upload check looks per binary, so the framework carries its own
# manifest, declaring only the required-reason APIs the binary actually
# imports (read from `nm -u`, so a version bump can't silently add one).
# libass and FreeType stat font files to load them — fonts in the app's own
# bundle/container only, never shown to the user or sent anywhere: C617.1.
# Nothing is collected or tracked.
write_privacy_manifest() {
  local bin=$1 out=$2 apis=""
  local imports=$(nm -u $bin)
  if print -r -- $imports | grep -qE '^_(f|l)?stat(at)?(64)?$|^_getattrlist(bulk|at)?$|^_fgetattrlist$'; then
    apis+='<dict><key>NSPrivacyAccessedAPIType</key><string>NSPrivacyAccessedAPICategoryFileTimestamp</string><key>NSPrivacyAccessedAPITypeReasons</key><array><string>C617.1</string></array></dict>'
  fi
  # Categories libass has no reason to touch: fail loudly rather than ship a
  # manifest that leaves one out.
  if print -r -- $imports | grep -qE '^_(f)?statv?fs(64)?$|^_mach_absolute_time$|^_NSUserDefaults|systemUptime'; then
    echo "libass now imports a disk-space/boot-time/UserDefaults API — add it to the privacy manifest:" >&2
    print -r -- $imports | grep -E '^_(f)?statv?fs(64)?$|^_mach_absolute_time$|^_NSUserDefaults|systemUptime' >&2
    exit 1
  fi
  cat > $out <<MANIFEST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
  <key>NSPrivacyTracking</key><false/>
  <key>NSPrivacyTrackingDomains</key><array/>
  <key>NSPrivacyCollectedDataTypes</key><array/>
  <key>NSPrivacyAccessedAPITypes</key><array>$apis</array>
</dict></plist>
MANIFEST
}

args=()
for entry in $PLATFORMS; do
  parts=(${=entry})
  echo "building ${parts[1]}…"
  build_one ${parts[1]} ${parts[2]} ${parts[3]}
  make_framework ${parts[1]} ${parts[2]} ${parts[3]} ${parts[4]} $WORK/${parts[1]}/frameworks
  args+=(-framework $WORK/${parts[1]}/frameworks/libass.framework
         -debug-symbols $WORK/${parts[1]}/frameworks/libass.framework.dSYM)
done

rm -rf $STAGE && mkdir -p $STAGE/include/ass
xcodebuild -create-xcframework $args -output $STAGE/libass.xcframework > /dev/null
sync_in $STAGE/libass.xcframework $OUT/libass.xcframework
cp $SRC/libass/ass.h $SRC/libass/ass_types.h $STAGE/include/ass/
sync_in $STAGE/include $OUT/include
cp $SRC/COPYING $OUT/LICENSE-libass.txt
cp $SRC/subprojects/freetype2/docs/FTL.TXT $OUT/LICENSE-freetype.txt
cp $SRC/subprojects/harfbuzz/COPYING $OUT/LICENSE-harfbuzz.txt
cp $SRC/subprojects/fribidi/COPYING $OUT/LICENSE-fribidi-LGPL-2.1.txt
echo "done: $(du -sh $OUT/libass.xcframework | cut -f1) libass.xcframework"
