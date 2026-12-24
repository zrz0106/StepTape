#!/bin/sh
# Run via make notarize. Keep the local build and any previous release intact.
set -eu
app=$1
profile=${NOTARY_PROFILE:-StepTape}
identities=$(security find-identity -v -p codesigning | awk '/"Developer ID Application: / { print $2 }')
identity=${DEVELOPER_ID_SHA1:-$identities}
if [ -z "$identities" ]; then
    echo '未找到有效的 Developer ID Application 证书及配对私钥，未提交公证。' >&2
    exit 1
fi
if [ "${#identity}" -ne 40 ] || ! printf '%s\n' "$identities" | grep -Fixq -- "$identity"; then
    echo '请用 DEVELOPER_ID_SHA1 指定一个有效的 Developer ID Application 签名身份。' >&2
    exit 1
fi
out=$(mktemp -d "$(dirname "$app")/notary.XXXXXX")
echo "公证工作目录 $out"
signed="$out/StepTape.app"
ditto --noextattr --norsrc "$app" "$signed"
for item in "$signed/Contents/MacOS/steptape-cli" "$signed"; do
    codesign --force --options runtime --timestamp --sign "$identity" "$item"
done
codesign --verify --strict --deep --verbose=2 "$signed"
ditto -c -k --keepParent "$signed" "$out/submit.zip"
xcrun notarytool submit "$out/submit.zip" --keychain-profile "$profile" --wait --output-format plist > "$out/result.plist"
if [ "$(plutil -extract status raw "$out/result.plist")" != Accepted ]; then
    plutil -p "$out/result.plist" >&2
    exit 1
fi
xcrun stapler staple "$signed"
xcrun stapler validate "$signed"
spctl --assess --type execute --verbose "$signed"
version=$(plutil -extract CFBundleShortVersionString raw "$signed/Contents/Info.plist")
archive="$out/StepTape-$version-$(uname -m)-notarized.zip"
ditto -c -k --keepParent "$signed" "$archive"
ditto -x -k "$archive" "$out/check"
xcrun stapler validate "$out/check/StepTape.app"
codesign --verify --deep --strict "$out/check/StepTape.app"
shasum -a 256 "$archive"
