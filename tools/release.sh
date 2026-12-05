#!/usr/bin/env bash
# Builds the launcher for six platforms and (with --publish) releases it on
# gremstard/hazo-launcher. The release FILES go up first, manifest.json LAST,
# so no running launcher is ever pointed at files that aren't there yet.
#
#   tools/release.sh            build + package + manifest into build/dist
#   tools/release.sh --publish  ...then release, then push manifest.json
#
# Bump config/version in project.godot first (0.1, 0.2, ... 1.0; src/version.gd).
#
# Downloads, named so the right one is obvious:
#   HAZO-Launcher-<v>-windows-x64.zip          most Windows PCs
#   HAZO-Launcher-<v>-windows-arm64.zip        Windows on ARM (native)
#   HAZO-Launcher-<v>-macos-apple-silicon.zip  M-series Macs
#   HAZO-Launcher-<v>-macos-intel.zip          Intel Macs
#   HAZO-Launcher-<v>-linux-x64.tar.gz         Linux PCs, Steam Deck
#   HAZO-Launcher-<v>-linux-arm64.tar.gz       ARM Linux
set -euo pipefail
cd "$(dirname "$0")/.."

REPO=gremstard/hazo-launcher
PUBLISH=0
[ "${1:-}" = "--publish" ] && PUBLISH=1

VERSION=$(sed -nE 's/^config\/version="(.*)"/\1/p' project.godot)
# Plain MAJOR.MINOR[.PATCH] from 0.1 on (src/version.gd); the game's stages
# don't apply to the launcher.
[[ "$VERSION" =~ ^[0-9]+\.[0-9]+(\.[0-9]+)?$ ]] || { echo "bad version '$VERSION'" >&2; exit 1; }
NUMERIC=$VERSION; [[ "$VERSION" =~ ^[0-9]+\.[0-9]+$ ]] && NUMERIC="$VERSION.0"
PRETTY=$VERSION
# What delta.0.0 launchers read (they only understand stage.X.Y): constant,
# and newer than them, so they update. Must match HazoVersion.LEGACY_LATEST.
LEGACY_LATEST=delta.0.1
echo "==> HAZO Launcher $PRETTY ($VERSION)"

# Firebase web config, from outside the repo (never committed).
python3 tools/make_firebase_config.py

# Same template rule as the game: the editor's Godot if its templates are
# complete, else 4.7.1 (TODO.md §4 in hazo-source).
TEMPLATES="$HOME/Library/Application Support/Godot/export_templates"
NEED=(macos.zip windows_release_x86_64.exe windows_release_arm64.exe linux_release.x86_64 linux_release.arm64)
pick() {
	local bin=$1 ver
	ver=$("$bin" --version 2>/dev/null | sed -E 's/^([0-9.]+\.[a-z]+).*/\1/')
	for f in "${NEED[@]}"; do [ -f "$TEMPLATES/$ver/$f" ] || return 1; done
	echo "$bin"
}
GODOT=$(pick "${GODOT:-$HOME/apps/GD2.app/Contents/MacOS/Godot}" \
	|| pick /Applications/Godot.app/Contents/MacOS/Godot) \
	|| { echo "no Godot with a full template set" >&2; exit 1; }
echo "==> exporting with $("$GODOT" --version)"
"$GODOT" --headless --path . --import > /dev/null 2>&1 || true

sed -i '' -E \
	-e "s/^application\/file_version=.*/application\/file_version=\"$NUMERIC.0\"/" \
	-e "s/^application\/product_version=.*/application\/product_version=\"$NUMERIC.0\"/" \
	-e "s/^application\/short_version=.*/application\/short_version=\"$NUMERIC\"/" \
	-e "s/^application\/version=.*/application\/version=\"$NUMERIC\"/" \
	export_presets.cfg

OUT=build
DIST=$OUT/dist
rm -rf "$OUT"
mkdir -p "$DIST"
APP="HAZO Launcher"

TARGETS=(
	"macos-apple-silicon|macOS Apple Silicon|$APP.app"
	"macos-intel|macOS Intel|$APP.app"
	"windows-x64|Windows x64|$APP/$APP.exe"
	"windows-arm64|Windows arm64|$APP/$APP.exe"
	"linux-x64|Linux x64|$APP/$APP.x86_64"
	"linux-arm64|Linux arm64|$APP/$APP.arm64"
)
for t in "${TARGETS[@]}"; do
	IFS='|' read -r key preset file <<< "$t"
	dest="$OUT/$key/$file"
	mkdir -p "$(dirname "$dest")"
	echo "==> $key"
	LOG="$OUT/$key.log"
	if ! "$GODOT" --headless --path . --export-release "$preset" "$dest" > "$LOG" 2>&1 \
			|| grep -q "ERROR: Project export for preset" "$LOG" || [ ! -e "$dest" ]; then
		grep ERROR "$LOG" | head -5 >&2
		echo "export failed: $key" >&2
		exit 1
	fi
	name="HAZO-Launcher-$VERSION-$key"
	if [[ $key == macos-* ]]; then
		# macos.zip is universal only: thin to this chip.
		arch=arm64; [ $key = macos-intel ] && arch=x86_64
		bin="$dest/Contents/MacOS/$APP"
		lipo "$bin" -thin $arch -output "$bin.thin" && mv "$bin.thin" "$bin"
		codesign --force --deep --timestamp=none --sign - "$dest"
		codesign --verify --deep --strict "$dest"
		(cd "$OUT/$key" && ditto -c -k --keepParent "$APP.app" "../dist/$name.zip")
	elif [[ $key == windows-* ]]; then
		(cd "$OUT/$key" && zip -qr "../dist/$name.zip" "$APP")
	else
		chmod +x "$dest"
		tar -czf "$DIST/$name.tar.gz" -C "$OUT/$key" "$APP"
	fi
done

echo "==> smoke test (macOS, headless)"
BIN="$OUT/macos-apple-silicon/$APP.app/Contents/MacOS/$APP"
SMOKE=$("$BIN" --headless --quit-after 120 2>&1 || true)
if ! grep -q "Godot Engine" <<< "$SMOKE" || grep -E "SCRIPT ERROR|^ERROR:" <<< "$SMOKE"; then
	echo "smoke test FAILED" >&2
	exit 1
fi

echo "==> manifest"
python3 - "$VERSION" "$REPO" "$DIST" "$LEGACY_LATEST" <<'PY'
import hashlib, json, os, sys, datetime
version, repo, dist, legacy = sys.argv[1:5]
builds = {}
for f in sorted(os.listdir(dist)):
    if not f.startswith("HAZO-Launcher-"):
        continue
    key = f[len(f"HAZO-Launcher-{version}-"):].removesuffix(".zip").removesuffix(".tar.gz")
    p = os.path.join(dist, f)
    builds[key] = {"file": f, "url": f"https://github.com/{repo}/releases/download/{version}/{f}",
                   "sha256": hashlib.sha256(open(p, "rb").read()).hexdigest(),
                   "size": os.path.getsize(p)}
json.dump({"game": "HAZO Launcher", "version": version, "latest": legacy,
           "released": datetime.date.today().isoformat(),
           "page": f"https://github.com/{repo}/releases/tag/{version}",
           "builds": builds}, open(os.path.join(dist, "manifest.json"), "w"), indent=2)
print(f"{len(builds)} builds")
PY
ls -lh "$DIST"

[ $PUBLISH = 1 ] || { echo "==> built (not published)"; exit 0; }

echo "==> publishing $VERSION"
gh release view "$VERSION" --repo "$REPO" >/dev/null 2>&1 \
	&& { echo "release $VERSION exists - bump the version" >&2; exit 1; }
NOTES="release-notes/$VERSION.md"
[ -f "$NOTES" ] || { NOTES=$(mktemp); echo "HAZO Launcher $PRETTY" > "$NOTES"; }
gh release create "$VERSION" --repo "$REPO" --title "HAZO Launcher $PRETTY" \
	--notes-file "$NOTES" --draft
# One file at a time: a dropped connection loses one upload, not all six.
for f in "$DIST"/HAZO-Launcher-*; do
	echo "  uploading $(basename "$f")"
	gh release upload "$VERSION" "$f" --repo "$REPO" --clobber
done
gh release edit "$VERSION" --repo "$REPO" --draft=false --latest

# Manifest last: from here on, older launchers update themselves.
cp "$DIST/manifest.json" manifest.json
git add manifest.json
git commit -qm "Release $VERSION

Co-Authored-By: Claude Opus 5.5 <noreply@anthropic.com>"
git push -q origin HEAD      # the release itself made the tag
echo "==> released $VERSION"
