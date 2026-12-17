# Domain Docs

How the engineering skills should consume this repo's domain documentation when exploring the codebase.

All domain docs live under `DevDocs/` (see `AGENTS.md` §1 and §5): this repo does not use a root-level `GLOSSARY.md` or `docs/adr/`.

## Before exploring, read these

- **`DevDocs/GLOSSARY.md`**: the project glossary.
- **`DevDocs/adr/`**: read ADRs that touch the area you're about to work in.
- **`DevDocs/architecture.md`, `DevDocs/hooks-and-priority.md`, `DevDocs/features.md`, `DevDocs/preferences.md`**: the source of truth for the state machine, aggregator, priority rules and hook protocol. Read the sections relevant to your task.

If the glossary or ADR directory doesn't exist, **proceed silently**. Don't flag their absence; don't suggest creating them upfront. The `/domain-modeling` skill (reached via `/grill-with-docs` and `/improve-codebase-architecture`) creates them lazily when terms or decisions actually get resolved, at the paths above.

## File structure

Single-context repo:

```
/
├── DevDocs/
│   ├── GLOSSARY.md
│   ├── adr/
│   │   ├── 0001-<decision>.md
│   │   └── 0002-<decision>.md
│   ├── agents/
│   └── architecture.md, hooks-and-priority.md, ...
└── Sources/
```

## Use the glossary's vocabulary

When your output names a domain concept (in an issue title, a refactor proposal, a hypothesis, a test name), use the term as defined in `DevDocs/GLOSSARY.md`. Don't drift to synonyms the glossary explicitly avoids.

If the concept you need isn't in the glossary yet, that's a signal: either you're inventing language the project doesn't use (reconsider) or there's a real gap (note it for `/domain-modeling`).

## Flag ADR conflicts

If your output contradicts an existing ADR, surface it explicitly rather than silently overriding:

> _Contradicts ADR-0007 (event-sourced orders), but worth reopening because…_
