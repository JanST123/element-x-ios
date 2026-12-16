#!/usr/bin/env bash
set -euo pipefail

# Builds and patches the 5 local Mac Catalyst Swift package overrides in LocalPackages/:
#   1. matrix-rust-components-swift (MatrixSDKFFI built for aarch64-apple-ios-macabi)
#   2. matrix-rich-text-editor-swift (WysiwygComposerFFI built for aarch64-apple-ios-macabi)
#   3. matrix-rust-rtc              (MatrixRtcFFI C stub for arm64-apple-ios-macabi)
#   4. element-call-ios             (UnsafeMutableAudioBufferListPointer Catalyst fix)
#   5. opus-swift                   (YbridOpus Catalyst slice re-tagged from macOS arm64)
#
# Usage:
#   ./Tools/Scripts/build-catalyst-deps.sh
#
# Optional env vars:
#   WORK_DIR=/tmp/catalyst-build
#   IOS_DEPLOYMENT_TARGET=18.5
#   SDK_PROFILE=release   # "release" (small-release-stripped) or "reldbg"

REPO_ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
LOCAL_PACKAGES_DIR="${REPO_ROOT}/LocalPackages"
WORK_DIR="${WORK_DIR:-/tmp/catalyst-build}"
IOS_DEPLOYMENT_TARGET="${IOS_DEPLOYMENT_TARGET:-18.5}"
SDK_PROFILE="${SDK_PROFILE:-release}"

# Pinned upstream versions (keep in sync with project.yml)
MATRIX_RUST_COMPONENTS_VERSION="26.12.15"
MATRIX_RUST_SDK_COMMIT="de37014a3e875abd6b018146be77eef131dd74e3"

WYSIWYG_VERSION="2.42.1"
WYSIWYG_COMMIT="81735076261fc9c2be2e60a888e66cf5b603ee6f"

MATRIX_RTC_VERSION="0.6.1"
ELEMENT_CALL_VERSION="0.3.1"
SNAPSHOT_TESTING_VERSION="1.19.7"
OPUS_VERSION="0.8.4"

export PATH="$HOME/.cargo/bin:$PATH"

for cmd in git curl unzip python3 clang ar lipo vtool codesign xcodebuild rustup cargo; do
    if ! command -v "$cmd" >/dev/null 2>&1; then
        echo "error: required tool '$cmd' not found in PATH" >&2
        exit 1
    fi
done

echo "==> Ensuring Rust target aarch64-apple-ios-macabi is installed..."
rustup target add aarch64-apple-ios-macabi

mkdir -p "$WORK_DIR" "$LOCAL_PACKAGES_DIR"

clone_commit() {
    local url="$1"
    local commit="$2"
    local dest="$3"
    if [ ! -d "$dest/.git" ]; then
        mkdir -p "$dest"
        git -C "$dest" init -q
        git -C "$dest" remote add origin "$url"
    fi
    git -C "$dest" fetch --depth 1 origin "$commit"
    git -C "$dest" checkout -q FETCH_HEAD
}

download_and_unzip() {
    local url="$1"
    local dest="$2"
    local zip_path="${WORK_DIR}/$(basename "$url")"
    if [ ! -f "$zip_path" ]; then
        echo "    Downloading $url"
        curl -fsSL "$url" -o "$zip_path"
    fi
    rm -rf "$dest"
    mkdir -p "$dest"
    unzip -q "$zip_path" -d "$dest"
}

# ---------------------------------------------------------------------------
# 1. MatrixRustSDK (matrix-rust-components-swift)
# ---------------------------------------------------------------------------
echo "==> [1/5] Building MatrixSDKFFI for Mac Catalyst (${MATRIX_RUST_COMPONENTS_VERSION})..."
SDK_DIR="${WORK_DIR}/matrix-rust-sdk"
clone_commit "https://github.com/matrix-org/matrix-rust-sdk.git" "$MATRIX_RUST_SDK_COMMIT" "$SDK_DIR"

python3 - "$SDK_DIR/xtask/src/swift.rs" << 'PYEOF'
import sys
path = sys.argv[1]
with open(path, "r") as f:
    src = f.read()

if "Platform::MacCatalyst" not in src:
    src = src.replace(
        "enum Platform {\n    Macos,\n    Ios,",
        "enum Platform {\n    Macos,\n    MacCatalyst,\n    Ios,",
        1,
    )
    src = src.replace(
        'Platform::Macos => "macOS",\n            Platform::Ios => "iOS",',
        'Platform::Macos => "macOS",\n            Platform::MacCatalyst => "Mac Catalyst",\n            Platform::Ios => "iOS",',
        1,
    )
    src = src.replace(
        'Platform::Macos => "macos",\n            Platform::Ios => "ios",',
        'Platform::Macos => "macos",\n            Platform::MacCatalyst => "maccatalyst",\n            Platform::Ios => "ios",',
        1,
    )
    src = src.replace(
        '    Target {\n        triple: "aarch64-apple-ios",\n        platform: Platform::Ios,\n        status: TargetStatus::TopTier,\n        description: "iOS",\n    },',
        '    Target {\n        triple: "aarch64-apple-ios",\n        platform: Platform::Ios,\n        status: TargetStatus::TopTier,\n        description: "iOS",\n    },\n    Target {\n        triple: "aarch64-apple-ios-macabi",\n        platform: Platform::MacCatalyst,\n        status: TargetStatus::TopTier,\n        description: "Mac Catalyst (Apple Silicon)",\n    },',
        1,
    )
    with open(path, "w") as f:
        f.write(src)
PYEOF

if [ "$SDK_PROFILE" = "release" ]; then
    (cd "$SDK_DIR" && unset SDKROOT && cargo xtask swift build-framework --target aarch64-apple-ios-macabi --release --ios-deployment-target "$IOS_DEPLOYMENT_TARGET")
else
    (cd "$SDK_DIR" && unset SDKROOT && cargo xtask swift build-framework --target aarch64-apple-ios-macabi --profile "$SDK_PROFILE" --ios-deployment-target "$IOS_DEPLOYMENT_TARGET")
fi

UPSTREAM_SDK_PKG="${WORK_DIR}/matrix-rust-components-swift"
clone_commit "https://github.com/element-hq/matrix-rust-components-swift.git" "$MATRIX_RUST_COMPONENTS_VERSION" "$UPSTREAM_SDK_PKG"
UPSTREAM_SDK_XCF="${WORK_DIR}/upstream-matrix-sdk-ffi"
download_and_unzip "https://github.com/element-hq/matrix-rust-components-swift/releases/download/${MATRIX_RUST_COMPONENTS_VERSION}/MatrixSDKFFI.xcframework.zip" "$UPSTREAM_SDK_XCF"

DEST_SDK="${LOCAL_PACKAGES_DIR}/matrix-rust-components-swift"
rm -rf "$DEST_SDK"
mkdir -p "$DEST_SDK"
cp -R "${UPSTREAM_SDK_PKG}/Sources" "$DEST_SDK/"
cp "${UPSTREAM_SDK_PKG}/Package.swift" "$DEST_SDK/"
chmod -R u+w "$DEST_SDK"

xcodebuild -create-xcframework \
    -library "${SDK_DIR}/bindings/apple/generated/MatrixSDKFFI.xcframework/ios-arm64-maccatalyst/libmatrix_sdk_ffi.a" \
    -headers "${SDK_DIR}/bindings/apple/generated/MatrixSDKFFI.xcframework/ios-arm64-maccatalyst/Headers" \
    -library "${UPSTREAM_SDK_XCF}/MatrixSDKFFI.xcframework/ios-arm64/libmatrix_sdk_ffi.a" \
    -headers "${UPSTREAM_SDK_XCF}/MatrixSDKFFI.xcframework/ios-arm64/Headers" \
    -library "${UPSTREAM_SDK_XCF}/MatrixSDKFFI.xcframework/ios-arm64-simulator/libmatrix_sdk_ffi.a" \
    -headers "${UPSTREAM_SDK_XCF}/MatrixSDKFFI.xcframework/ios-arm64-simulator/Headers" \
    -output "${DEST_SDK}/MatrixSDKFFI.xcframework"

sed -i "" 's|url: url, checksum: checksum|path: "MatrixSDKFFI.xcframework"|g' "${DEST_SDK}/Package.swift"

# ---------------------------------------------------------------------------
# 2. WysiwygComposer (matrix-rich-text-editor-swift)
# ---------------------------------------------------------------------------
echo "==> [2/5] Building WysiwygComposerFFI for Mac Catalyst (${WYSIWYG_VERSION})..."
RTE_DIR="${WORK_DIR}/matrix-rich-text-editor"
clone_commit "https://github.com/matrix-org/matrix-rich-text-editor.git" "$WYSIWYG_COMMIT" "$RTE_DIR"

(cd "$RTE_DIR" && unset SDKROOT && cargo +stable build -p uniffi-wysiwyg-composer --release --target aarch64-apple-ios-macabi)

UPSTREAM_RTE_PKG="${WORK_DIR}/matrix-rich-text-editor-swift"
clone_commit "https://github.com/element-hq/matrix-rich-text-editor-swift.git" "$WYSIWYG_VERSION" "$UPSTREAM_RTE_PKG"
UPSTREAM_RTE_XCF="${WORK_DIR}/upstream-wysiwyg-ffi"
download_and_unzip "https://github.com/element-hq/matrix-rich-text-editor-swift/releases/download/${WYSIWYG_VERSION}/WysiwygComposerFFI.xcframework.zip" "$UPSTREAM_RTE_XCF"

DEST_RTE="${LOCAL_PACKAGES_DIR}/matrix-rich-text-editor-swift"
rm -rf "$DEST_RTE"
mkdir -p "$DEST_RTE"
cp -R "${UPSTREAM_RTE_PKG}/Sources" "$DEST_RTE/"
cp "${UPSTREAM_RTE_PKG}/Package.swift" "$DEST_RTE/"
chmod -R u+w "$DEST_RTE"

xcodebuild -create-xcframework \
    -library "${RTE_DIR}/target/aarch64-apple-ios-macabi/release/libuniffi_wysiwyg_composer.a" \
    -headers "${UPSTREAM_RTE_XCF}/WysiwygComposerFFI.xcframework/ios-arm64/Headers" \
    -library "${UPSTREAM_RTE_XCF}/WysiwygComposerFFI.xcframework/ios-arm64/libuniffi_wysiwyg_composer.a" \
    -headers "${UPSTREAM_RTE_XCF}/WysiwygComposerFFI.xcframework/ios-arm64/Headers" \
    -library "${UPSTREAM_RTE_XCF}/WysiwygComposerFFI.xcframework/ios-arm64_x86_64-simulator/libuniffi_wysiwyg_composer.a" \
    -headers "${UPSTREAM_RTE_XCF}/WysiwygComposerFFI.xcframework/ios-arm64_x86_64-simulator/Headers" \
    -output "${DEST_RTE}/WysiwygComposerFFI.xcframework"

python3 - "${DEST_RTE}/Package.swift" << 'PYEOF'
import sys, re
path = sys.argv[1]
with open(path, "r") as f:
    src = f.read()
src = re.sub(
    r'url:\s*url,\s*checksum:\s*checksum',
    'path: "WysiwygComposerFFI.xcframework"',
    src,
)
with open(path, "w") as f:
    f.write(src)
PYEOF

# ---------------------------------------------------------------------------
# 3. MatrixRtc (matrix-rust-rtc C stub for Mac Catalyst)
# ---------------------------------------------------------------------------
echo "==> [3/5] Generating MatrixRtcFFI Mac Catalyst stub (${MATRIX_RTC_VERSION})..."
UPSTREAM_RTC_PKG="${WORK_DIR}/matrix-rust-rtc"
clone_commit "https://github.com/element-hq/matrix-rust-rtc.git" "v${MATRIX_RTC_VERSION}" "$UPSTREAM_RTC_PKG"
UPSTREAM_RTC_XCF="${WORK_DIR}/upstream-matrix-rtc-ffi"
download_and_unzip "https://github.com/element-hq/matrix-rust-rtc/releases/download/v${MATRIX_RTC_VERSION}/MatrixRtcFFI.xcframework.zip" "$UPSTREAM_RTC_XCF"

RTC_STUB_DIR="${WORK_DIR}/matrix-rtc-stub"
mkdir -p "$RTC_STUB_DIR"
python3 - "${UPSTREAM_RTC_XCF}/MatrixRtcFFI.xcframework/ios-arm64/Headers/MatrixRtcFFI/MatrixRtcFFI.h" "$RTC_STUB_DIR" "$IOS_DEPLOYMENT_TARGET" << 'PYEOF'
import os, re, subprocess, sys

hdr, out_dir, ios_ver = sys.argv[1], sys.argv[2], sys.argv[3]
with open(hdr) as f:
    text = f.read()

stub_c = os.path.join(out_dir, "stub.c")
blocks = re.findall(r'#ifndef UNIFFI_FFIDEF_\w+\n#define UNIFFI_FFIDEF_\w+\n(.*?);\n#endif', text, re.S)

lines = ['#include "MatrixRtcFFI.h"', '#include <string.h>', '']
seen = set()
for b in blocks:
    b_clean = " ".join(b.split())
    if "typedef" in b_clean or "struct {" in b_clean:
        continue
    m = re.match(r'^([A-Za-z_][A-Za-z0-9_*\s]*?)\s+(\w+)\s*\((.*)\)$', b_clean)
    if not m:
        m = re.match(r'^([A-Za-z_][A-Za-z0-9_*\s]*\*)\s*(\w+)\s*\((.*)\)$', b_clean)
    if not m:
        continue
    ret, name, args = m.group(1).strip(), m.group(2).strip(), m.group(3).strip()
    if name in seen:
        continue
    seen.add(name)
    if ret == "void":
        body = "{ }"
    elif ret in ("RustBuffer", "ForeignBytes"):
        body = f"{{ {ret} r; memset(&r, 0, sizeof(r)); return r; }}"
    else:
        body = "{ return 0; }"
    lines.append(f"{ret} {name}({args}) {body}")

if "uniffi_matrix_rtc_ffi_fn_clone_audioframestream" not in seen:
    lines.append("void*_Nonnull uniffi_matrix_rtc_ffi_fn_clone_audioframestream(void*_Nonnull ptr, RustCallStatus *_Nonnull out_status) { return 0; }")

with open(stub_c, "w") as f:
    f.write("\n".join(lines) + "\n")

sdk = subprocess.check_output(["xcrun", "--sdk", "macosx", "--show-sdk-path"]).decode().strip()
obj = os.path.join(out_dir, "stub.o")
lib = os.path.join(out_dir, "libmatrix_rtc_ffi.a")
subprocess.check_call([
    "clang", f"-target", f"arm64-apple-ios{ios_ver}-macabi",
    "-isysroot", sdk,
    "-I", os.path.dirname(hdr),
    "-Wno-nonnull",
    "-c", stub_c, "-o", obj,
])
subprocess.check_call(["ar", "rcs", lib, obj])
PYEOF

DEST_RTC="${LOCAL_PACKAGES_DIR}/matrix-rust-rtc"
rm -rf "$DEST_RTC"
mkdir -p "$DEST_RTC"
cp -R "${UPSTREAM_RTC_PKG}/Sources" "$DEST_RTC/"
cp "${UPSTREAM_RTC_PKG}/Package.swift" "$DEST_RTC/"
chmod -R u+w "$DEST_RTC"

xcodebuild -create-xcframework \
    -library "${RTC_STUB_DIR}/libmatrix_rtc_ffi.a" \
    -headers "${UPSTREAM_RTC_XCF}/MatrixRtcFFI.xcframework/ios-arm64/Headers" \
    -library "${UPSTREAM_RTC_XCF}/MatrixRtcFFI.xcframework/ios-arm64/libmatrix_rtc_ffi.a" \
    -headers "${UPSTREAM_RTC_XCF}/MatrixRtcFFI.xcframework/ios-arm64/Headers" \
    -library "${UPSTREAM_RTC_XCF}/MatrixRtcFFI.xcframework/ios-arm64-simulator/libmatrix_rtc_ffi.a" \
    -headers "${UPSTREAM_RTC_XCF}/MatrixRtcFFI.xcframework/ios-arm64-simulator/Headers" \
    -output "${DEST_RTC}/MatrixRtcFFI.xcframework"

sed -i "" 's|url: url, checksum: checksum|path: "MatrixRtcFFI.xcframework"|g' "${DEST_RTC}/Package.swift"

# ---------------------------------------------------------------------------
# 4. ElementCall (element-call-ios)
# ---------------------------------------------------------------------------
echo "==> [4/5] Patching element-call-ios for Mac Catalyst (${ELEMENT_CALL_VERSION})..."
UPSTREAM_CALL_PKG="${WORK_DIR}/element-call-ios"
clone_commit "https://github.com/element-hq/element-call-ios.git" "$ELEMENT_CALL_VERSION" "$UPSTREAM_CALL_PKG"

DEST_CALL="${LOCAL_PACKAGES_DIR}/element-call-ios"
rm -rf "$DEST_CALL"
cp -R "$UPSTREAM_CALL_PKG" "$DEST_CALL"
rm -rf "${DEST_CALL}/.git"
chmod -R u+w "$DEST_CALL"

python3 - "$DEST_CALL" "$SNAPSHOT_TESTING_VERSION" << 'PYEOF'
import os, re, sys

root, snap_ver = sys.argv[1], sys.argv[2]

pkg = os.path.join(root, "Package.swift")
with open(pkg) as f:
    src = f.read()
src = re.sub(
    r'\.package\(url:\s*"https://github\.com/element-hq/matrix-rust-rtc",\s*exact:\s*"[^"]+"\)',
    '.package(path: "../matrix-rust-rtc")',
    src,
)
src = re.sub(
    r'\.package\(url:\s*"https://github\.com/pointfreeco/swift-snapshot-testing",\s*exact:\s*"[^"]+"\)',
    f'.package(url: "https://github.com/pointfreeco/swift-snapshot-testing", exact: "{snap_ver}")',
    src,
)
with open(pkg, "w") as f:
    f.write(src)

replacements = [
    (
        "Sources/ElementCallKit/Media/MicrophoneTap.swift",
        "        let buffers = UnsafeMutableAudioBufferListPointer(UnsafeMutablePointer(mutating: audioBufferList))\n        guard let first = buffers.first, let data = first.mData else { return noErr }",
        "        guard audioBufferList.pointee.mNumberBuffers > 0, let data = audioBufferList.pointee.mBuffers.mData else { return noErr }",
    ),
    (
        "Sources/ElementCallKit/Media/CallSoundEffectRenderer.swift",
        "        let buffers = UnsafeMutableAudioBufferListPointer(audioBufferList)\n        guard let first = buffers.first, let data = first.mData else { return noErr }",
        "        guard audioBufferList.pointee.mNumberBuffers > 0, let data = audioBufferList.pointee.mBuffers.mData else { return noErr }",
    ),
    (
        "Sources/ElementCallKit/Media/AudioPlaybackRenderer.swift",
        "        let buffers = UnsafeMutableAudioBufferListPointer(audioBufferList)\n        guard let first = buffers.first, let data = first.mData else { return noErr }",
        "        guard audioBufferList.pointee.mNumberBuffers > 0, let data = audioBufferList.pointee.mBuffers.mData else { return noErr }",
    ),
]
for rel, old, new in replacements:
    p = os.path.join(root, rel)
    with open(p) as f:
        content = f.read()
    assert old in content, f"Expected pattern not found in {p}"
    with open(p, "w") as f:
        f.write(content.replace(old, new, 1))
PYEOF

# ---------------------------------------------------------------------------
# 5. YbridOpus (opus-swift)
# ---------------------------------------------------------------------------
echo "==> [5/5] Patching YbridOpus Catalyst slice (${OPUS_VERSION})..."
UPSTREAM_OPUS_PKG="${WORK_DIR}/opus-swift"
clone_commit "https://github.com/vector-im/opus-swift.git" "$OPUS_VERSION" "$UPSTREAM_OPUS_PKG"
UPSTREAM_OPUS_XCF="${WORK_DIR}/upstream-ybrid-opus"
download_and_unzip "https://github.com/vector-im/opus-swift/releases/download/${OPUS_VERSION}/YbridOpus.xcframework.zip" "$UPSTREAM_OPUS_XCF"

DEST_OPUS="${LOCAL_PACKAGES_DIR}/opus-swift"
rm -rf "$DEST_OPUS"
mkdir -p "$DEST_OPUS"
cp -R "${UPSTREAM_OPUS_XCF}/YbridOpus.xcframework" "$DEST_OPUS/"
cp "${UPSTREAM_OPUS_PKG}/Package.swift" "$DEST_OPUS/"
chmod -R u+w "$DEST_OPUS"

lipo -thin arm64 \
    "${DEST_OPUS}/YbridOpus.xcframework/macos-arm64_x86_64/YbridOpus.framework/Versions/A/YbridOpus" \
    -output "${WORK_DIR}/YbridOpus.arm64"
vtool -set-build-version maccatalyst 14.0 14.0 -replace \
    -output "${DEST_OPUS}/YbridOpus.xcframework/ios-arm64_x86_64-maccatalyst/YbridOpus.framework/Versions/A/YbridOpus" \
    "${WORK_DIR}/YbridOpus.arm64"
codesign --force --sign - \
    "${DEST_OPUS}/YbridOpus.xcframework/ios-arm64_x86_64-maccatalyst/YbridOpus.framework/Versions/A/YbridOpus"

python3 - "${DEST_OPUS}/Package.swift" << 'PYEOF'
import sys, re
path = sys.argv[1]
with open(path) as f:
    src = f.read()
src = re.sub(
    r'url:\s*"[^"]+",\s*checksum:\s*"[^"]+"',
    'path: "YbridOpus.xcframework"',
    src,
)
with open(path, "w") as f:
    f.write(src)
PYEOF

echo ""
echo "Done! All 5 Mac Catalyst packages are ready in LocalPackages/."
if [ ! -f "${REPO_ROOT}/LocalSigning/override.yml" ]; then
    echo "Next step: copy LocalSigning/override.yml.example to LocalSigning/override.yml, set your Team ID & Bundle ID, and run 'xcodegen'."
else
    echo "Next step: run 'xcodegen' and build the ElementX scheme for 'My Mac (Mac Catalyst)'."
fi
