"""Publish the host action and its entities alongside SideStore's shortcuts."""

import json
import sys
from pathlib import Path


destination, framework = map(Path, sys.argv[1:])
side_store = json.loads(destination.read_bytes())
support = json.loads(framework.read_bytes())

action_id = "RunGuestActionIntent"
if action_id in side_store["actions"]:
    raise ValueError(f"Action already exists: {action_id}")
side_store["actions"][action_id] = support["actions"][action_id]

for section in ("entities", "queries"):
    # The SideStoreSupport framework declares the entities and queries for
    # RunGuestActionIntent. The metadata keys are compiler generated.
    definitions = support[section]
    if not definitions:
        raise ValueError(f"No {section} generated for {action_id}")
    existing = side_store.setdefault(section, {})
    for key, definition in definitions.items():
        if key in existing and existing[key] != definition:
            raise ValueError(f"Conflicting {section} metadata: {key}")
        existing[key] = definition

destination.write_text(json.dumps(side_store, separators=(",", ":")), encoding="utf-8")
