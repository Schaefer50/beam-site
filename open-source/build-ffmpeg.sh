#!/bin/zsh
# Builds the FFmpeg libraries Beam's native engine uses to decode the audio
# Apple's decoders can't: DTS (core, DTS-HD MA/HRA, DTS:X core), Dolby TrueHD
# (including the core of TrueHD Atmos) and MLP — plus AAC, for the one kind
# Apple's decoder plays silent: channels described by a Program Config
# Element (channel configuration 0) — and Opus with more than two channels,
# which Apple's Opus decoder accepts and then decodes to nothing (a tester's
# HEVC + Opus 5.1 episode drifted and skipped, 2026-11-17). FFmpeg's Opus
# decoder needs libswresample. MPEG audio layers 1-3 (MP2 on European live
# channels AVPlayer refuses, which the engine plays instead).
# Video Apple has no decoder for, decoded in software by the engine
# (`FFmpegVideoDecoder`): MPEG-1/2 (DVD rips, broadcast recordings) and
# VC-1/WMV3 (Blu-ray remuxes), with their parsers for transport streams,
# and libavfilter's bwdif to deinterlace them. CEA-608 captions (`ccaption`)
# from those recordings' picture user data. Nothing else is enabled.
#
# Output: libavcodec, libavutil, libswresample and libavfilter .xcframeworks (dynamic
# frameworks — FFmpeg is LGPL 2.1, and linking it dynamically is what lets
# Beam ship it) plus include/ for the bridging header.
#
# Source: ffmpeg-9.0.3.tar.xz from https://ffmpeg.org/releases/ — SHA-256
# ca9648b3add91f598ae8fecdddc18d8e58adc210efff22fd14a3ed39664aa7da (its files
# are the same as tag n9.0.3 on github.com/FFmpeg/FFmpeg).
#
# Usage: ./build-ffmpeg.sh   (from this directory; ~5 minutes)
set -euo pipefail

HERE=${0:A:h}
VERSION=9.0.3
# Unpacked and built outside the project: it lives in iCloud Documents, and
# re-extracting thousands of source files there made iCloud leave 10,000
# "… 2" copies (2026-11-05). Only the finished frameworks land here, and
# only by `sync_in`: deleting and re-creating them in place left 174 more
# (2026-11-07). It rewrites changed files in place and leaves the rest alone.
SCRATCH=${TMPDIR:-/tmp}/beam-ffmpeg-build
mkdir -p $SCRATCH
SRC=$SCRATCH/ffmpeg-$VERSION
WORK=$SCRATCH/build
OUT=$HERE
STAGE=$SCRATCH/out

# Into the project without deleting it first: unchanged files untouched,
# changed ones rewritten in place (iCloud sees an edit), stale ones removed.
sync_in() { mkdir -p $2 && rsync -a --checksum --inplace --delete $1/ $2/; }

# A fresh copy every time, then Beam's patches in patches/ — so a patch is
# never applied twice and what ships is always the release plus these.
# They are part of the LGPL source Beam distributes for FFmpeg:
# - dca-xll-x-heights.patch (LGPL-2.1-or-later, from
#   github.com/superuser404notfound/FFmpegBuild): the decoder option
#   "x_heights" outputs a DTS:X stream's four height channels (7.1.4) and
#   takes their -3 dB fold back out of the 7.1 bed. Off by default.
# - vc1-aarch64-inverse-transform-overflow.patch (FFmpeg c81e35cf2b, in no
#   release yet at 9.1): bright VC-1 pixels came out black.
# - crc-aarch64-lgpl-header.patch (FFmpeg 2f2d6f21eb): the author's own
#   correction of a GPL header pasted by mistake. No code changes.
# Drop the last two once a release has them.
rm -rf $SRC
tar -xJf $HERE/src/ffmpeg-$VERSION.tar.xz -C $SCRATCH
for patch in $HERE/patches/*.patch(N); do
  echo "applying ${patch:t}"
  patch -d $SRC -p1 --quiet < $patch
done

# platform-name  sdk  target-triple  plist-platform
PLATFORMS=(
  "appletvos appletvos arm64-apple-tvos17.0 AppleTVOS"
  "appletvsimulator appletvsimulator arm64-apple-tvos17.0-simulator AppleTVSimulator"
  "iphoneos iphoneos arm64-apple-ios17.0 iPhoneOS"
  "iphonesimulator iphonesimulator arm64-apple-ios17.0-simulator iPhoneSimulator"
)

build_one() {
  local name=$1 sdk=$2 target=$3
  local prefix=$WORK/$name/install
  rm -rf $WORK/$name && mkdir -p $WORK/$name
  cd $WORK/$name
  $SRC/configure \
    --prefix=$prefix \
    --enable-cross-compile --target-os=darwin --arch=arm64 \
    --cc="$(xcrun -sdk $sdk -f clang)" \
    --sysroot="$(xcrun -sdk $sdk --show-sdk-path)" \
    --extra-cflags="-target $target -Os" \
    --extra-ldflags="-target $target" \
    --install-name-dir=@rpath \
    --disable-everything --disable-programs --disable-doc --disable-stripping \
    --disable-avdevice --disable-avformat --disable-swscale \
    --disable-network --disable-autodetect \
    --enable-avcodec --enable-avutil --enable-swresample --enable-avfilter \
    --enable-decoder=dca,truehd,mlp,aac,opus,mp1float,mp2float,mp3float,mpeg1video,mpeg2video,vc1,wmv3,ccaption \
    --enable-parser=mpegvideo,vc1 \
    --enable-filter=bwdif,buffer,buffersink \
    --enable-shared --disable-static --enable-pic \
    > configure.log 2>&1 || { tail -30 configure.log; exit 1; }
  make -j$(sysctl -n hw.ncpu) > make.log 2>&1 || { tail -30 make.log; exit 1; }
  make install > install.log 2>&1
}

# Wraps a dylib as a framework: iOS/tvOS apps may only embed dylibs inside
# frameworks.
make_framework() {
  local name=$1 lib=$2 plist_platform=$3 dest=$4
  local fw=$dest/$lib.framework
  rm -rf $fw && mkdir -p $fw
  local dylib=$(ls $WORK/$name/install/lib/$lib.*.dylib | grep -v "\.[0-9]*\.[0-9]*\.dylib$" | head -1)
  cp $dylib $fw/$lib
  install_name_tool -id @rpath/$lib.framework/$lib $fw/$lib
  # libavcodec and libavfilter link the others by dylib name; point them at the frameworks.
  for dep in $(otool -L $fw/$lib | awk '/@rpath\/lib(av|sw)/ {print $1}'); do
    local depname=${${dep:t}%%.*}
    install_name_tool -change $dep @rpath/$depname.framework/$depname $fw/$lib
  done
  # Debug info goes into a dSYM shipped inside the xcframework, so a
  # TestFlight crash in the DTS/TrueHD decoders symbolicates — the archive
  # used to have none for these ("Upload Symbols Failed"). Built with -g
  # (which doesn't change the generated code), split out here, then
  # stripped from the binary so what ships is the same size as before.
  # dsymutil after the install_name_tool edits, so the UUIDs match.
  dsymutil $fw/$lib -o $dest/$lib.framework.dSYM
  strip -S -x $fw/$lib
  local version=$(grep -h "#define LIB${${lib#lib}:u}_VERSION_MAJOR" $WORK/$name/install/include/$lib/version*.h | awk '{print $3}')
  cat > $fw/Info.plist <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
  <key>CFBundleExecutable</key><string>$lib</string>
  <key>CFBundleIdentifier</key><string>org.ffmpeg.$lib</string>
  <key>CFBundleName</key><string>$lib</string>
  <key>CFBundlePackageType</key><string>FMWK</string>
  <key>CFBundleShortVersionString</key><string>$VERSION</string>
  <key>CFBundleVersion</key><string>${version:-1}</string>
  <key>CFBundleSupportedPlatforms</key><array><string>$plist_platform</string></array>
  <key>MinimumOSVersion</key><string>17.0</string>
</dict></plist>
PLIST
  write_privacy_manifest $lib $fw/PrivacyInfo.xcprivacy
}

# Each framework carries its own privacy manifest (Apple's upload check
# looks per binary). libavutil links fstat — a file-timestamp API — for
# av_file_map, which Beam never calls; it can only ever look at files in
# the app's own container (C617.1). libavcodec uses no listed API. Neither
# collects anything or tracks. (QA area 8, M2.)
write_privacy_manifest() {
  local lib=$1 out=$2 apis=""
  if [[ $lib == libavutil ]]; then
    apis='<dict><key>NSPrivacyAccessedAPIType</key><string>NSPrivacyAccessedAPICategoryFileTimestamp</string><key>NSPrivacyAccessedAPITypeReasons</key><array><string>C617.1</string></array></dict>'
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

for entry in $PLATFORMS; do
  parts=(${=entry})
  echo "building ${parts[1]}…"
  build_one ${parts[1]} ${parts[2]} ${parts[3]}
done

rm -rf $STAGE && mkdir -p $STAGE
for lib in libavutil libswresample libavcodec libavfilter; do
  args=()
  for entry in $PLATFORMS; do
    parts=(${=entry})
    make_framework ${parts[1]} $lib ${parts[4]} $WORK/${parts[1]}/frameworks
    args+=(-framework $WORK/${parts[1]}/frameworks/$lib.framework
           -debug-symbols $WORK/${parts[1]}/frameworks/$lib.framework.dSYM)
  done
  xcodebuild -create-xcframework $args -output $STAGE/$lib.xcframework > /dev/null
  sync_in $STAGE/$lib.xcframework $OUT/$lib.xcframework
done
sync_in $WORK/appletvos/install/include $OUT/include
cp $SRC/COPYING.LGPLv2.1 $OUT/LICENSE-FFmpeg-LGPL-2.1.txt
echo "done: $(du -sh $OUT/libavcodec.xcframework | cut -f1) libavcodec, $(du -sh $OUT/libavutil.xcframework | cut -f1) libavutil, $(du -sh $OUT/libswresample.xcframework | cut -f1) libswresample, $(du -sh $OUT/libavfilter.xcframework | cut -f1) libavfilter"
