class_name Races
## The playable races: what the client shows of them (name, display stats,
## body models by sex). Shared by the create screen, the character list and
## the bodies entity_manager.gd builds.

# Playable races, by races.json id (stone_gaze) — the ids the server uses. Stats copied from races.json for display only; the
# server applies the real ones.
const ALL := [
	{ "name": "Human",     "hp": 10.0, "hp_multi": 1.0, "mana": 10.0, "mana_multi": 1.0, "swim": 0.40, "climb": 0.3,
	  "models": ["res://assets/characters/human_male/HumanMale.tscn", "res://assets/characters/human_female/HumanFemale.tscn"],
	  "blurb": "Even-handed in body and mind." },
	{ "name": "Homunculi", "hp": 5.0,  "hp_multi": 0.8, "mana": 15.0, "mana_multi": 1.2, "swim": 0.45, "climb": 0.25,
	  "models": ["res://assets/characters/homunculus/Homunculus.tscn"],
	  "blurb": "Frail, but brimming with mana." },
	{ "name": "Elf",       "hp": 7.5,  "hp_multi": 0.9, "mana": 12.5, "mana_multi": 1.1, "swim": 0.50, "climb": 0.3,
	  "models": ["res://assets/characters/elf_male/ElfMale.tscn", "res://assets/characters/elf_female/ElfFemale.tscn"],
	  "blurb": "Leans toward magic, swims well." },
	{ "name": "Orc",       "hp": 12.5, "hp_multi": 1.1, "mana": 7.5,  "mana_multi": 0.9, "swim": 0.35, "climb": 0.3,
	  "blurb": "Tough, with little patience for spells." },
	{ "name": "Ogre",      "hp": 15.0, "hp_multi": 1.2, "mana": 15.0, "mana_multi": 1.2, "swim": 0.30, "climb": 0.4,
	  "blurb": "Huge and strong; sinks like a stone." },
	{ "name": "Naga",      "hp": 12.5, "hp_multi": 1.1, "mana": 15.0, "mana_multi": 1.2, "swim": 0.90, "climb": 0.25,
	  "blurb": "At home in the water, clumsy on ledges." },
]
const MALE := 0
const FEMALE := 1
const SEX_NAMES := ["Male", "Female"]

# Bodies by sex for races without "models" of their own yet, and for unknown
# ids. A race with a single model uses it for both sexes.
const _DEFAULT_MODELS := ["res://assets/characters/human_male/HumanMale.tscn", "res://assets/characters/human_female/HumanFemale.tscn"]


# `race`: races.json id (-1 / unknown = the default human body);
# `sex`: MALE or FEMALE.
static func model(race: int, sex: int) -> PackedScene:
	var paths: Array = _DEFAULT_MODELS
	if race >= 0 and race < ALL.size():
		paths = ALL[race].get("models", _DEFAULT_MODELS)
	return load(paths[clampi(sex, 0, paths.size() - 1)])
