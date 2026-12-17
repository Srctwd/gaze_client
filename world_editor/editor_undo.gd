class_name EdUndo
extends RefCounted

# Per-feature undo (Ctrl+Z / Ctrl+Shift+Z or Ctrl+Y) and the unsaved marker.
# Each feature keeps its own history, so undoing a wall never rewinds a
# terrain stroke. Three ways a step gets recorded:
#  - walls / cells: the tool wraps each action (with_history, or its own
#    stroke for cells) and records the state from before it.
#  - objects / water / props / biomes / spawns / entities: snapshot diff.
#    After every mouse/key release, once nothing is held or being typed, each
#    such tool's undo_snapshot() is compared with its base; a change becomes
#    one step. Panel field edits are caught the same way, one step per field.
#  - terrain: too big to copy whole, so a stroke backs up only the chunks it
#    is about to touch (EdTerrainMode.touch), the first time it reaches each.

const UndoHistory := preload("res://world_editor/undo_history.gd")
const FEATURES := ["walls", "terrain", "objects", "water", "cells", "props", "biomes", "spawns", "entities"]

var ed: WorldEditor
var _history := {}               # feature -> UndoHistory
var _history_wd: EditorWorldData # the world the histories belong to — reset when another is loaded
var _base := {}                  # snapshot-diff feature -> its state as of the last recorded step
var _pending := false            # a release happened — commit snapshot-diff features once idle
# Unsaved marker: the sum of every history's change counter at the last
# load/save, plus edits that have no undo (chunk add, fragment import).
var _saved_changes := 0
var _dirty_extra := false


func _init(editor: WorldEditor) -> void:
	ed = editor
	for f in FEATURES: _history[f] = UndoHistory.new()


# ── Features ─────────────────────────────────────────────────────────────────

# Which feature Ctrl+Z applies to — the one currently being edited.
func current_feature() -> String:
	if ed._mode == "terrain" or ed._mode == "cave": return "terrain"  # cave edits are terrain strokes
	return ed._active_tool().undo_feature()


# The place tool whose undo works by snapshot diff for `feature`, or null.
func _diff_tool(feature: String) -> PlaceTool:
	for t in ed._tools():
		if (t as PlaceTool).undo_feature() == feature and (t as PlaceTool).undo_snapshot() != null:
			return t
	return null


# Full copy of a feature's current state (null = no undo for it). Terrain's
# is only the chunks (and ocean sheets) listed in `like`, a recorded step.
func snapshot(feature: String, like: Variant = null) -> Variant:
	if ed._wd == null: return null
	match feature:
		"walls": return { "walls": ed._wd._walls.duplicate(true) }
		"cells": return ed._wd.cells_snapshot()
		"terrain": return ed._terrain_mode.capture(like) if like != null else null
	var t := _diff_tool(feature)
	return t.undo_snapshot() if t != null else null


func _restore(feature: String, snap: Variant) -> void:
	match feature:
		"walls":
			ed._wd._walls = ((snap as Dictionary)["walls"] as Array).duplicate(true)
			ed._wall_tool.on_walls_replaced()
			ed._rebuild_walls()
		"cells":
			ed._wd.cells_restore(snap)
		"terrain":
			ed._wd.terrain_restore((snap as Dictionary)["chunks"])
			ed._rebuild_water()
			ed._terrain_mode.on_terrain_restored()
		_:
			_diff_tool(feature).undo_restore(snap)
			_base[feature] = snap


func history_for(feature: String) -> UndoHistory:
	if _history_wd != ed._wd:
		clear()
		_history_wd = ed._wd
	return _history[feature] as UndoHistory


# Forget every step and re-take the snapshot-diff bases from the current
# world. Call whenever the world is replaced or rewritten in place.
func clear() -> void:
	for h in _history.values(): (h as UndoHistory).clear()
	ed._terrain_mode.drop_stroke()
	_base.clear()
	_history_wd = ed._wd
	if ed._wd == null: return
	for t in ed._tools():
		var snap: Variant = (t as PlaceTool).undo_snapshot()
		if snap != null: _base[(t as PlaceTool).undo_feature()] = snap


# ── Recording ────────────────────────────────────────────────────────────────

# Runs one user action as a single undo step — recorded only if it changed
# something. Wrap at the action's entry point (mouse release, key press),
# never inside helpers, so one action is one step.
func with_history(feature: String, action: Callable) -> void:
	var before: Variant = snapshot(feature)
	action.call()
	if before == null or before == snapshot(feature): return
	history_for(feature).record(before)


# A mouse button or key was released: an edit may have ended.
func note_release() -> void:
	_pending = true


# Commits snapshot-diff steps once a release happened and nothing is busy
# (button or key held, a field being typed in, a tool mid-drag).
func commit_when_idle(busy: bool) -> void:
	if not _pending or busy: return
	_pending = false
	commit_all()


# Snapshot-diff features: record a step for each one that changed since its
# base. Cheap enough to run on every release: these lists are small next to
# terrain, and props (the largest) only copy plain dictionaries.
func commit_all() -> void:
	if ed._wd == null: return
	history_for("objects")  # resets everything first if the world changed
	for t in ed._tools():
		var f := (t as PlaceTool).undo_feature()
		var now: Variant = (t as PlaceTool).undo_snapshot()
		if now == null: continue
		if not _base.has(f):
			_base[f] = now
		elif _base[f] != now:
			history_for(f).record(_base[f])
			_base[f] = now


func undo_redo(redo: bool) -> void:
	if ed._active_tool().is_dragging(): return
	var feature := current_feature()
	if feature == "" or ed._wd == null:
		ed._set_status("Nothing to undo here")
		return
	ed._terrain_mode.end_stroke()
	commit_all()  # an edit not yet committed would otherwise be lost
	var h := history_for(feature)
	var next: Variant = h.peek_redo() if redo else h.peek_undo()
	if next == null:
		ed._set_status("Nothing to %s (%s)" % ["redo" if redo else "undo", feature])
		return
	var current: Variant = snapshot(feature, next)
	if current == null:
		ed._set_status("Undo isn't available for %s" % feature)
		return
	_restore(feature, h.redo(current) if redo else h.undo(current))
	ed._set_status("%s %s — %d undo / %d redo left" % ["Redo" if redo else "Undo", feature, h.undo_count(), h.redo_count()])


# ── Unsaved marker ───────────────────────────────────────────────────────────

func _changes() -> int:
	var n := 0
	for h in _history.values(): n += (h as UndoHistory).changes
	return n


func is_dirty() -> bool:
	return ed._wd != null and (_dirty_extra or _changes() != _saved_changes)


# An edit that has no undo step (chunk add, fragment import, a palette or
# path fix) — still unsaved.
func mark_dirty() -> void:
	_dirty_extra = true


func mark_saved() -> void:
	_saved_changes = _changes()
	_dirty_extra = false
