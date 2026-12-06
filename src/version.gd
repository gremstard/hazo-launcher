## The LAUNCHER's version: plain MAJOR.MINOR[.PATCH], starting at 0.1
## (user, 2026-12-05). The game's stages (Δ/α/γ/Ω, delta.X.Y) are about the
## game; the launcher doesn't go through them.
##
## Launcher delta.0.0 - the first release - used the game's scheme. It can
## only read a manifest "latest" of the form stage.X.Y, so every manifest
## also carries LEGACY_LATEST, which that build sees as newer than itself and
## updates from. New launchers read "version" instead (tools/release.sh).
##
## Source of truth: `application/config/version` in project.godot.
class_name HazoVersion
extends RefCounted

## What delta.0.0 launchers read. Never changes: any newer-looking value
## makes them update to whatever builds the manifest lists.
const LEGACY_LATEST := "delta.0.1"


static func current() -> String:
	return str(ProjectSettings.get_setting("application/config/version", "0.1"))


## [major, minor, patch], or [] if `v` is not a version.
static func parse(v: String) -> Array:
	var parts := v.strip_edges().split(".")
	if parts.size() < 2 or parts.size() > 3:
		return []
	var out := []
	for s in parts:
		if not s.is_valid_int() or s.to_int() < 0:
			return []
		out.append(s.to_int())
	if out.size() == 2:
		out.append(0)
	return out


## <0 older, 0 equal, >0 newer. Invalid versions sort oldest, so a garbled
## manifest can never force an "update" onto anyone.
static func compare(a: String, b: String) -> int:
	var pa := parse(a)
	var pb := parse(b)
	if pa.is_empty() or pb.is_empty():
		return int(not pa.is_empty()) - int(not pb.is_empty())
	for i in 3:
		if pa[i] != pb[i]:
			return 1 if pa[i] > pb[i] else -1
	return 0


## Three numbers, for Windows file versions and macOS bundle versions.
static func numeric(v: String) -> String:
	var p := parse(v)
	return "0.0.0" if p.is_empty() else "%d.%d.%d" % p


## How it is shown: as written ("0.1").
static func pretty(v: String = current()) -> String:
	return v


## The GAME's version as people read it: "delta.7.3" -> "Δ.7.3" (the game's
## HazoVersion.pretty, which the launcher doesn't have).
static func pretty_game(v: String) -> String:
	var p := v.split(".")
	var stages := {"delta": "Δ", "alpha": "α", "gamma": "γ", "omega": "Ω"}
	if p.size() == 3 and stages.has(p[0]):
		return "%s.%s.%s" % [stages[p[0]], p[1], p[2]]
	return v
