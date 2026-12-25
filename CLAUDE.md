Read ENV.md first.

## Grounding

- Every choice counts, however small: names, file layout, struct or function, signatures, error sets, defaults, limits.
- Before writing code, search in this order: shed's Zig code, Zig std, Ghostty. Look for counterexamples too.
- Then show the exact code and a table with one row per choice: choice, basis, source (file and line).
- Basis is one of: documented, seen in code, from Rust, my choice. If a citation only partly matches, say how it differs.
- "Seen in code" means only that it appears there. Never call it a convention without proof and a search for counterexamples.
- Never look for a source after the fact to defend a choice. If there was none, say "no basis".
- Don't assume facts about usage, size or speed. Check them or ask.

## Scope

- We write small helpers for shed, not general libraries. No hooks, options or extension points that shed doesn't need.

## Code

- No comments.
- Ask when to write tests and what they should cover.

## Working together

- PORTING.md is decided. Follow it. If the source shows it can't work, show the proof and stop.
- Work in small steps. Stop after each and wait for a yes.
- A yes covers only the code shown. If anything has to change while writing it, stop and show the change first.
- A question is not a request to edit. Answer it first, starting with the direct answer.
- When asked "why", give the real reason, even if it is "I guessed". Don't add a fix or a new proposal.
- List where behavior differs from the Rust version.

Read PORTING.md now.
