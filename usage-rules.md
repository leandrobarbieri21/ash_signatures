<!--
SPDX-FileCopyrightText: 2026 Luke Galea
SPDX-License-Identifier: MIT
-->

# Rules for working with AshSignatures

## Status

Built: the request, request document, signer, signer event and completion fragments; their state machines; the
provider behaviour with the in-platform and upload providers; first-copy completion with SHA-256 deduplication; the
completion record; sequential and parallel routing; a request's message to its signers and its reminders switch; the stamp seam a host uses to put each in-platform signature into the documents; what a signer
types when signing; the link events (`notified`, and `delivered` when the host reports it). Not built, and not planned
until a second use needs it: a signer principal for people without an account, PDF stamping itself (the host's
stamp does it), seals, timestamps, hosted providers.

## Understanding AshSignatures

- **The package declares** five Spark fragments with attributes, actions, changes and state machines, a provider
  behaviour and two providers.
- **The host supplies** the base resource and data layer, tenancy, ownership, policies, triggers (expiry, reminders),
  notifications, audit, erasure, and the surface signers use.

## Rules

1. Include each fragment on a resource built from your own base resource. Do not copy its attributes or actions.
2. Name the sibling resources in the request's `signature_request` section, and the request in the `signatures`
   section of the request document and signer resources.
3. The document version resource must be immutable and have a `sha256` attribute (lowercase hex of the bytes).
4. Write policies on your own resources. The fragments contain none. Signing is a person's act: never let an
   automation principal reach a signer's `sign` action. `AshSignatures.person_acts/0` names the signer's own acts
   (`view`, `consent`, `sign`, `decline`, `request_changes`); admit only the person a signer row names to them.
5. Never add an update or destroy action to the signer event or completion resources. They are append-only.
6. Seal the fields in `AshSignatures.payload_fields/1` (`:request`, `:signer`, `:signer_event`) under your erasure
   scope. Everything else (hashes, roles,
   order, event types, times, the completion record) is kept. Cloaking them with `AshCloak` works, and so does a
   seal change of your own that drops each argument once it is encrypted: the event hash reads them as the event
   is recorded, before your changes run, so it still covers them. The list includes the signer event's `salt`: seal
   it with the fields, or the hash stays a way to check a guess at them after they are erased.
7. React to a request reaching `completed` or `returned` with your own actions. The package never changes the
   subject.
8. Run `expire` from your own trigger when `expires_at` passes. The package refuses signer acts after it, but does not
   schedule anything.
9. A new provider implements `AshSignatures.Provider` and is added to `providers`. `send` calls `lookup` before
   `create`, so a provider must answer `lookup` with the reference of a request it already holds.
10. To change the documents as signers sign (a signature drawn into its field), name an `AshSignatures.Stamp` in
    `signature_request`. It must store each stamped document as a new immutable version and return it; the next
    signer is shown it, and the last one is the signed result in the completion record. Without one, the documents
    stay as they were sent.
11. Record what your mailer reports about a signer's link: `record_send` when it accepted the link for sending,
    `record_delivery` when it reports it delivered, `record_bounce` when it reports it could not be delivered. Record
    `sent` only for a send the mailer accepted, never for one it refused or failed. The package records
    `notified` itself when it becomes a signer's turn: that the turn came, not that anything was sent. A provider
    that tells no one (`notifies_signers?/0` false, as `Providers.Upload`) records no `notified` at all.
12. What a signer types (`signed_name`, `signed_title`, `authority`) is optional in the package. Require what your
    signing needs with a validation on your own resource.
13. Consequences of an act (an event, the request moving on, the completion) are written with the acting actor and
    tenant and `authorize?: false`. Your policies decide who may act. `AshSignatures.consequences/1` names those
    actions for each fragment: grant them to nobody, so no one can cause the bookkeeping without the act.
14. A signed copy that completes a request signs each signer who had not acted on it (`sign_on_copy`, a `signed`
    event with route `:upload` and the copy's SHA-256), instead of withdrawing them. Grant `sign_on_copy` to nobody,
    as every other consequence.
15. Choose the routing when you draft the request. `routing: :sequential` (the default) notifies the signer numbered
    1 at `send` and each next one when the one before signs. `routing: :parallel` notifies every signer at `send`;
    they sign in any order, the request completes when all have signed, and the first `decline` or
    `request_changes` returns it and withdraws the others. Number signers 1, 2, 3 … with no gap either way: in
    parallel it is the order you show them in. A parallel request needs a data layer that can lock a row
    with `FOR NO KEY UPDATE` (AshPostgres can); `send` refuses one otherwise.
16. Call a signer's `view` before you read the versions to show them. `view` records the documents as they stand
    (`viewed_sha256`), and `sign` is refused when they no longer stand that way: in parallel, another signer's
    signature was stamped in after this signer looked. Show the documents again and call `view` again; the signature
    is then over what the signer was last shown (`shown_sha256`), and the stamp goes on that exact version. With
    sequential routing the documents do not change under a signer, so the refusal comes only for a signer whose last
    view has no `viewed_sha256` (one who viewed before the package recorded it, with either routing). Recognise the
    refusal by its error, not its text: `sign` returns `Ash.Error.Invalid` whose `errors` hold an
    `%AshSignatures.Errors.ViewAgain{reason: reason, signer_id: id}`, `reason` being `:documents_changed` or
    `:view_not_recorded`.
17. A request's `message` is optional text to its signers, set at `draft` or with `set_message` while it is a draft,
    at most `message_max_length` characters (2000 unless you set it in `signature_request`; validate a shorter limit
    on your own resource if you need one). Put it in your invitation; a provider reads it as
    `context.request.message`. Seal it with the fields in `AshSignatures.payload_fields(:request)`, as you seal a
    signer's name and email.
18. `reminders_enabled` (default `true`, switched with `set_reminders` until the request ends) is for your own
    reminder trigger to read. The package schedules nothing and does not read it, and a signer's `remind` works with
    it off: a reminder sent by hand is a person's choice, the switch governs automatic ones. Who may call
    `set_reminders` is your policy, as for `recall`.
