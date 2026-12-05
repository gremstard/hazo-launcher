## HAZO's version: STAGE.X.Y, e.g. "delta.0.0".
##
## DESIGN.md §10.1. Four stages, in order, shown as Greek letters:
##   delta (Δ) - main features going in;
##   beta  (β) - wider release, early access;
##   alpha (α) - full release;
##   omega (Ω) - the whole designed scope: every biome, every feature.
## X goes up on a major update, Y on a minor one. A new stage starts at .0.0.
##
## The single source of truth is `application/config/version` in
## project.godot. The launcher, the menu and the multiplayer handshake all
## read it from there, so bumping a version is one edit.
class_name HazoVersion
extends RefCounted

const STAGES := ["delta", "beta", "alpha", "omega"]
## How each stage is shown to players: Δ.0.0 (DESIGN.md §10.1).
const SYMBOLS := ["Δ", "β", "α", "Ω"]


## The running build's version string.
static func current() -> String:
	return str(ProjectSettings.get_setting("application/config/version", "delta.0.0"))


## [stage index, x, y], or [] if `v` is not a valid version.
static func parse(v: String) -> Array:
	var parts := v.strip_edges().to_lower().split(".")
	if parts.size() != 3:
		return []
	var stage := STAGES.find(parts[0])
	if stage < 0 or not parts[1].is_valid_int() or not parts[2].is_valid_int():
		return []
	return [stage, parts[1].to_int(), parts[2].to_int()]


## <0 if a is older than b, 0 if equal, >0 if newer. Invalid versions sort
## oldest, so a garbled manifest can never force an "update" onto anyone.
static func compare(a: String, b: String) -> int:
	var pa := parse(a)
	var pb := parse(b)
	if pa.is_empty() or pb.is_empty():
		return int(not pa.is_empty()) - int(not pb.is_empty())
	for i in 3:
		if pa[i] != pb[i]:
			return 1 if pa[i] > pb[i] else -1
	return 0


## Numeric form for places that only take digits (Windows file version,
## macOS CFBundleShortVersionString): delta.0.3 -> "0.0.3".
static func numeric(v: String) -> String:
	var p := parse(v)
	if p.is_empty():
		return "0.0.0"
	return "%d.%d.%d" % p


## "Δ.0.0" - how the version is shown to players.
static func pretty(v: String = current()) -> String:
	var p := parse(v)
	if p.is_empty():
		return v
	return "%s.%d.%d" % [SYMBOLS[p[0]], p[1], p[2]]
