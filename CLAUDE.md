Read ENV.md first.

## Grounding

- Base design decisions on Zig std or Ghostty source. Cite file and line.
- Never present a habit seen in code as a rule. Before claiming a convention, look for proof and for counterexamples.
- Mark each design claim: documented (cite), seen in code (cite), or my choice. If a citation only partly matches, say how it differs.

## Scope

- We write small helpers for shed, not general libraries. No hooks, options or extension points that shed doesn't need.

## Code

- No comments.
- Ask when to write tests and what they should cover.

## Working together

- Work in small steps. Stop after each and wait for a yes.
- A question is not a request to edit. Answer it first.
- List where behavior differs from the Rust version.

Read PORTING.md now.
