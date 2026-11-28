class_name TalentTree
extends RefCounted

# Loads and evaluates the talent tree data file (res://talents.json by
# default). Pure data/logic — no UI concerns live here.
#
# The numeric node id sent over the wire (InteractRequest/TalentSync/
# LearnTalentRequest) and the bare "key" used in requires expressions both
# come straight from the data file's id/key fields — this file must be an
# exact copy of the server's talent table (same ids). Ids are never
# reassigned by row order: they're explicit and persisted in the DB
# (character_talents.node_id), so reordering/removing an entry can't corrupt
# existing characters' learned talents.
const DEFAULT_PATH := "res://talents.json"

# Each entry: { id, key, name, tier, tags: Array[String], prereq: Requirement dict,
#   gate_skill: int (Protocol.SKILL_NAMES index, -1 = ungated), gate_min: int,
#   rank_ratio: int (the Nth skill point needs the gate skill at
#   gate_min + rank_ratio × (N-1); no limit on points), per_point / per_level:
#   Array of {stat, op, value} (added per skill point / per talent level past 1),
#   unlock_kill: String
#   ("" = known from the start), description }
# Requirement dict shapes:
#   {"type": "none"}
#   {"type": "has", "node": int}
#   {"type": "and"/"or", "children": Array[Requirement]}
#   {"type": "sum", "group": String, "threshold": int}
#   {"type": "stat", "name": String, "threshold": int}
#   {"type": "skill", "skill": int (SKILL_NAMES index), "threshold": int}
var talents: Array = []
var by_id: Dictionary = {}  # node_id -> talent dict


func load(path: String = DEFAULT_PATH) -> bool:
	talents.clear()
	by_id.clear()

	var f := FileAccess.open(path, FileAccess.READ)
	if f == null:
		push_error("TalentTree: failed to open " + path)
		return false

	var rows = JSON.parse_string(f.get_as_text())
	if typeof(rows) != TYPE_ARRAY:
		push_error("TalentTree: " + path + " is not a JSON array")
		return false

	# First pass: collect id/key pairs so the requires-tree parser (second
	# pass) can resolve references regardless of declaration order.
	var key_to_id: Dictionary = {}
	for row: Dictionary in rows:
		key_to_id[row.key] = int(row.id)

	for row: Dictionary in rows:
		var node_id: int = int(row.id)
		var talent := {
			"id": node_id,
			"key": row.key,
			"name": row.name,
			"tier": int(row.tier),
			"tags": row.get("tags", []),
			"prereq": _parse_requires(row.get("requires"), key_to_id),
			"gate_skill": -1,
			"gate_min": 0,
			"rank_ratio": int(row.get("rank_ratio", 2)),
			"unlock_kill": "",
			"bonus": row.get("bonus", []),      # Array of {stat, op, value} — gameplay is server-authoritative
			"per_point": row.get("per_point", []),  # same shape, added once per skill point spent in it
			"per_level": row.get("per_level", []),  # same shape, added once per talent level past 1
			"effects": row.get("effects", []),
			"description": row.get("description", ""),
			# Normalized 0..1 canvas position, set by dragging a node in the
			# world_editor talent tree tool — null if never manually placed,
			# in which case talent_tree_ui.gd falls back to its own
			# tier/prereq-based auto layout.
			"x": row.get("x"),
			"y": row.get("y"),
		}
		var gate = row.get("skill")
		if gate is Dictionary:
			talent.gate_skill = skill_index(gate.get("name", ""))
			talent.gate_min = int(gate.get("min", 0))
		var unlock = row.get("unlock")
		if unlock is Dictionary:
			talent.unlock_kill = str(unlock.get("kill", ""))
		talents.append(talent)
		by_id[node_id] = talent

	return true


# Converts a "requires" JSON node into the same Requirement-dict shape
# requirement_met()/prereq_nodes() evaluate:
#   null                                  -> {"type": "none"}
#   "SomeKey"                             -> {"type": "has", "node": id}
#   {"and": [...]} / {"or": [...]}        -> {"type": "and"/"or", "children": [...]}
#   {"sum": {"group": g, "threshold": n}} -> {"type": "sum", "group": g, "threshold": n}
#   {"stat": {"name": s, "at_least": n}}  -> {"type": "stat", "name": s, "threshold": n}
func _parse_requires(node, key_to_id: Dictionary) -> Dictionary:
	if node == null:
		return { "type": "none" }

	if node is String:
		if not key_to_id.has(node):
			push_error("TalentTree: unknown talent key '" + node + "' in requires")
			return { "type": "none" }
		return { "type": "has", "node": key_to_id[node] }

	if node is Dictionary:
		if node.has("and"):
			var children: Array = []
			for c in node["and"]:
				children.append(_parse_requires(c, key_to_id))
			return { "type": "and", "children": children }
		if node.has("or"):
			var children: Array = []
			for c in node["or"]:
				children.append(_parse_requires(c, key_to_id))
			return { "type": "or", "children": children }
		if node.has("sum"):
			var s: Dictionary = node["sum"]
			return { "type": "sum", "group": s.group, "threshold": int(s.threshold) }
		if node.has("stat"):
			var st: Dictionary = node["stat"]
			return { "type": "stat", "name": st.name, "threshold": int(st.at_least) }
		if node.has("skill"):
			var sk: Dictionary = node["skill"]
			return { "type": "skill", "skill": skill_index(sk.name), "threshold": int(sk.at_least) }

	push_error("TalentTree: malformed requires node: " + str(node))
	return { "type": "none" }


# A skills.json id ("fighting") as its Protocol.SKILL_NAMES index, -1 if unknown.
static func skill_index(skill_name: String) -> int:
	for i in Protocol.SKILL_NAMES.size():
		if Protocol.SKILL_NAMES[i].to_lower() == skill_name.to_lower():
			return i
	return -1


# All node ids referenced anywhere in a requirement tree (dedup'd) — what a
# talent's detail screen lists as unlocking it, not an AND/OR evaluation.
func prereq_nodes(req: Dictionary) -> Array:
	var seen: Dictionary = {}
	_collect_prereq_nodes(req, seen)
	return seen.keys()

func _collect_prereq_nodes(req: Dictionary, seen: Dictionary) -> void:
	match req.type:
		"has":
			seen[req.node] = true
		"and", "or":
			for c in req.children:
				_collect_prereq_nodes(c, seen)


# `learned`: node_id -> skill points in it (only its keys matter here).
func requirement_met(req: Dictionary, learned: Dictionary) -> bool:
	match req.type:
		"none":
			return true
		"has":
			return learned.has(req.node)
		"and":
			for c in req.children:
				if not requirement_met(c, learned):
					return false
			return true
		"or":
			for c in req.children:
				if requirement_met(c, learned):
					return true
			return false
		"sum":
			var count := 0
			for t in talents:
				if req.group in t.tags and learned.has(t.id):
					count += 1
			return count >= req.threshold
		"stat", "skill":
			# Client doesn't track character stats or skill levels — the
			# server enforces these when the learn request arrives.
			return true
	return false


# A bonus list as text: [{op "+", stat "armor", value 0.4}, {op "increased",
# stat "fire_damage", value 1}] -> "+0.4 armor, +1% fire damage".
static func bonus_text(bonuses: Array) -> String:
	var parts: Array = []
	for b in bonuses:
		var v := float(b.get("value", 0))
		var value := str(int(v)) if v == roundf(v) else String.num(v, 3)
		var stat: String = str(b.get("stat", "")).replace("_", " ")
		parts.append(("+%s%% %s" if b.get("op") == "increased" else "+%s %s") % [value, stat])
	return ", ".join(parts)
