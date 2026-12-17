# AGENTS.md

Guidance for working in this repository. This is a KOReader plugin, not a general framework. Keep it small, direct, and useful. The goal is less slop, not just fewer lines.

## Bias toward deletion
- Solve the actual problem with the simplest design that works. Do not add abstractions, layers, registries, factories, or configuration for hypothetical future use.
- Delete dead code and duplicated paths instead of preserving them "just in case". There is no migration or legacy-support requirement unless the user asks for one.
- Prefer the platform's existing behavior over rebuilding it. 
- Do not add dependencies or tooling unless they clearly replace more complexity than they introduce.
- Unless specified by the user, refactors must preserve behavior.

## Readable by default
- Write straightforward and maintainable code that doesn't need comments to explain itself. 
- Prefer clear control flow and meaningful names over dense tricks.
- Do not compress or minify code to cheat a LOC goal. Equally, do not pad it with repetitive comments, boilerplate, or ceremony. If two styles are equally clear, choose the shorter one.
- Comments should only explain non-obvious reasons and constraints, not restate the code, only if truly necessary. Keep them one-liners, improper grammar encouraged.
- Security-sensitive logic should be small, explicit, and easy to audit locally.

## Testing and verification
- Keep tests focused on behavior that matters: pure logic, security boundaries, parsing, persistence, and failure paths.
- Do not grow enormous mock ecosystems or copy the implementation into tests. Prefer a few high-value cases over hundreds of overlapping ones.
- Avoid development tool forests and fixture galleries unless they are actively needed by the user or CI.
- When changing repo layout or releases, verify the packaged result too, not just the working tree.

## Documentation
- Keep documentation short and truthful. No historical commentary needed - docs should reflect code as it is now.
- Default to removing or changing rather than adding.
- Documentation should reduce maintenance cost, not create another place to rot.

## Working with the user
- Ask before adding new features, options, services, or substantial structure. Default to removing and simplifying.
- When a request conflicts with keeping behavior unchanged, surface the tradeoff instead of silently dropping functionality or faking a result.
- Finish with evidence: run the relevant checks and report what actually changed.
