"""Offline preflight for proposed C01 bindings. Never allocate or remap IDs."""

from uuid import UUID


def checked_bindings(existing, incoming):
    result = {}
    types = {}
    for batch in (existing, incoming):
        for source, kind, key, value in batch:
            if not all(isinstance(part, str) and part and part.strip() == part
                       for part in (source, kind, key, value)):
                raise ValueError("Missing or noncanonical identity component")
            identifier = UUID(value)
            if not identifier.int:
                raise ValueError("Empty identifier")
            lookup = (source, kind, key)
            if result.setdefault(lookup, identifier) != identifier:
                raise ValueError("Conflicting source binding")
            if types.setdefault(identifier, kind) != kind:
                raise ValueError("Identifier reused across entity types")
    return result
