# Research: Can a terminal host confirm a cleanup?

> Researched 2026-12-15 for #112. Research only: Review approval is outside the delivery scope, and nothing here is built.

## Decision

**No terminal or agent host qualifies.** If Review disposal is ever built, Whole itself must show the exact selection and
ask for fresh Touch ID or the Mac login password through macOS. The
[deferred contract](../STACK.md#cleanup-boundaries) retains these requirements.

Hosts can show good prompts. What's missing is **proof that reaches Whole**: every mechanism available today ends in an
unsigned "accept", or in the command simply running, and an agent's shell can produce both by itself.

## What a host would have to prove

1. Its own interface asks, outside what the model can write or run.
2. It shows and binds the exact selection.
3. Whole can tell a person's answer from an automatic, remembered or bypassed one.
4. The answer works once and expires with the plan.
5. The user turned the host on in Whole, and an agent can't.

| Mechanism | Why it fails |
|---|---|
| The host's command prompt, then `whole` runs | Whole sees the same process whether or not anyone was asked |
| `whole` asks on the TTY | An agent can own the pseudo-terminal |
| A form shown by the host for a local server | A hook, a saved answer or full access can give the same reply |
| A tool marked as needing a person | A strong prompt, but the call carries no proof of it |
| A host's own signed verification | Not offered to other apps, and the text shown isn't what's signed |

## Forgery attempts

Run on macOS 27.2.1 with throwaway scripts, made-up items and temporary keys. No Whole app, plan, real file or credential
was involved, and no real host prompt was opened.

| Attempt | Result |
|---|---|
| A hook answers instead of the person | **Forged.** Identical data in both cases |
| A script starts the server under a host's name | **Forged.** The client name is only a claim |
| Answer a `/dev/tty` prompt through a pseudo-terminal | **Forged.** Every TTY check passed |
| Invent approval fields on Whole's socket | Refused, nothing run, plan still usable (`nothingInARequestApprovesAReviewItem`) |
| Sign a proof with an agent-made key | Refused by a pinned key |
| Reuse a signed proof, late or for a smaller selection | Refused |
| Get the right key to sign while showing unrelated text | **Accepted.** A signature can't show what the person read |

Checking the host's code signature doesn't help: an agent can start the real, signed program in a pseudo-terminal and
type the answer. The signature says which program asked, not who pressed the key.

## What stays required

- Cancellation, failure, unavailable authentication, expiry or a changed selection denies. A click alone never approves.
- Approvals are single-use and end with the plan. Whole and the CLI never collect credentials.
- A host's name, environment, parent process, TTY or code signature never counts as approval.

**Known limit:** this stops a mistaken or prompt-injected agent that uses Whole's commands or socket. It doesn't stop
malware running as the user.

## What would change this

Reopen the question if a host offers other local apps a documented, stable confirmation with all of these: a signature
over Whole's digest, a one-time nonce and the expiry; a key that needs the user's presence each time; on-screen text that
comes from the signed bytes; and no automatic answer that can produce the signature.
