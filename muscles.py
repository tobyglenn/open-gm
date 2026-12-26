"""Which muscle an exercise mainly trains.

Speediance's `mainMuscleGroupName` often names an assisting muscle: bench presses are filed under Triceps, squats under
Hamstrings, rows under Rear Delts and curls under Forearms. Planning or counting by it gives wrong answers, so this goes by the
movement's name and uses the label only when the name says nothing (for example in another language).
"""

from __future__ import annotations

import re
from typing import Any

# The first rule that matches wins, so narrow movements come before broad ones.
_RULES = [(muscle, re.compile(pattern)) for muscle, pattern in [
    ("Calves", r"calf|calves"),
    ("Forearms", r"wrist (?:reverse )?curl"),
    ("Adductors", r"\badduct|duck squat"),
    ("Glutes", r"abduct|hip thrust|glute|donkey|pull.?through|hip extension|side step|cable kickback|leg kickback|cross over kickback"),
    ("Core", r"wood ?chop|crunch|pallof|dead bug|side bend|push twist|vita twist|row-tation|slam|plank|scissor|hip flexion|marching|to-(?:high|low) cable pull|sit.?up|russian|leg raise"),
    ("Hamstrings", r"deadlift|\brdl\b|good morning|leg curl|single-leg curl|(?<!reverse )nordic"),
    ("Biceps", r"\bcurls?\b(?<!nordic curl)"),
    ("Full body", r"thruster|push press|high pull|\bclean\b|snatch"),
    ("Quadriceps", r"squat|lunge|leg press|leg extension|single-leg extension|step.?up|nordic"),
    ("Back", r"straight.?arm (?:push|pull)"),
    ("Triceps", r"tricep|push.?down|skull|kickback|\bdips?\b|(?:narrow|close)[- ]grip.*press|overhead extension"),
    ("Rear delts", r"rear delt|reverse fly|face pull"),
    ("Chest", r"bench press|chest\s+press|\bfl(?:y|ies|yes)\b|pec deck|push.?up|(?:incline|decline).*press"),
    ("Shoulders", r"shoulder press|overhead press|arnold|z press|bradford|military|(?:lateral|front|side) raise|upright row"),
    ("Traps", r"shrug"),
    ("Back", r"\brows?\b|pull.?down|pull.?up|chin.?up|pullover|vita pull"),
]]
_LABELS = {"pecs": "Chest", "chest": "Chest", "front delts": "Shoulders", "side delts": "Shoulders", "shoulders": "Shoulders", "rear delts": "Rear delts",
           "lats": "Back", "back": "Back", "erector spinae": "Back", "trapezius": "Traps", "gluteus": "Glutes", "glutes": "Glutes", "abs": "Core",
           "obliques": "Core", "core": "Core", "quadriceps": "Quadriceps", "hamstrings": "Hamstrings", "calves": "Calves", "adductors": "Adductors",
           "biceps": "Biceps", "triceps": "Triceps", "forearms": "Forearms", "full body": "Full body"}


def main_muscle(title: str, label: str = "") -> str:
    # "Tricep rope" is the attachment, not the muscle.
    name = re.sub(r"tricep(?:s)? rope(?! triceps?)|[\u200b\s]+", " ", str(title or "").lower()).strip()
    for muscle, rule in _RULES:
        if rule.search(name):
            return muscle
    return _LABELS.get(str(label or "").strip().lower(), str(label or "").strip())


def of(exercise: dict[str, Any]) -> str:
    return main_muscle(exercise.get("title") or exercise.get("name") or "", exercise.get("mainMuscleGroupName") or exercise.get("muscle") or "")
