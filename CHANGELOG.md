<!--
SPDX-FileCopyrightText: 2026 Luke Galea
SPDX-License-Identifier: MIT
-->

# Change Log

All notable changes to this project will be documented in this file.
See [Conventional Commits](https://conventionalcommits.org) for commit guidelines.

<!-- changelog -->

## [Unreleased]

Nothing has been released yet.

- Clear every `mix hex.audit` advisory: lock ash 3.39.1 and the packages it forces (EEF-CVE-2026-126333, EEF-CVE-2026-135701, EEF-CVE-2026-137159, EEF-CVE-2026-140867, EEF-CVE-2026-140436, EEF-CVE-2026-128360, EEF-CVE-2026-133555).

Requires Elixir 1.20 or later.

### Behaviour changes a host must act on:

- `sign` is refused when the documents no longer stand as they did at the signer's last `view` (another signature
  was stamped in after they looked, which parallel routing allows), or when that view recorded no `viewed_sha256`.
  Call a signer's `view` before you read the versions to show them, and on this refusal show the documents again and
  call `view` again. Add the `viewed_sha256` column with `mix ash.codegen`. Match the refusal on its error, not its
  message: `Ash.Error.Invalid` holding `%AshSignatures.Errors.ViewAgain{}`, whose `reason` is `:documents_changed`
  (another signature was stamped in) or `:view_not_recorded` (no `viewed_sha256`), and whose `signer_id` is the
  signer's.
- A signer in flight when you upgrade (one who viewed but had not signed) has no `viewed_sha256`, so their next
  `sign` is refused with "view the documents again" until they view once more, with either routing.

### Features:

- The request, request document, signer, signer event and completion fragments, with state machines for the request
  and the signer.
- The `AshSignatures.Provider` behaviour, and the in-platform and upload providers.
- The first signed copy completes a request; copies are deduplicated by SHA-256 on the subject; another open request
  on the subject is superseded.
- The completion record and its `record_hash`, with no personal data in it.
- A signer event's hash covers its personal fields when the host seals them (for example with `AshCloak`, which turns
  them into arguments), and an event recorded without them still records on a sealed host.
- An event recorded with a personal field gets a random `salt` that its hash covers, listed in
  `AshSignatures.payload_fields(:signer_event)` so the host seals it with the fields. Once the host erases them, the
  hash no longer confirms a guess at them (an IPv4 address, a user agent, a short reason).
- A signed copy whose bytes are an unsigned document that any request on the same subject showed is refused, not
  only one equal to the receiving request's own document.
- `AshSignatures.person_acts/0` and `AshSignatures.consequences/1` name the signer's own acts and each fragment's
  package-written actions, so a host's policies are written from the fragments' own lists.
- `AshSignatures.Stamp`: a host may put each in-platform signature into the documents as the signer signs. The stamped
  version is how the document stands (`current_version_id`, `current_sha256`): the next signer is shown it and signs
  over its hash, and the last one becomes the signed result in the completion record. A stamp that fails fails the
  signature.
- `sign` takes what the signer typed: `signed_name`, `signed_title` and `authority`. They go on the `signed` event,
  are covered by its hash and are listed in `AshSignatures.payload_fields(:signer_event)` for the host to seal. An
  event without them hashes as it did before they existed.
- The signer whose turn it becomes gets a `notified` event, and `record_delivery` records `delivered` when the host's
  mailer reports the link delivered.
- A signer act on a request it cannot read (another tenant's) is refused with an error instead of raising.
- A signed copy that completes a request signs each signer who had not acted on it (`sign_on_copy`: a `signed` event
  with route `:upload` and the copy's SHA-256) instead of withdrawing them, so the completion record of a request
  signed on paper names its signers as signed.
- `record_send` and `record_bounce` record `sent` (the host's mailer accepted the signer's link for sending) and
  `bounced` (it reported the link could not be delivered), beside `record_delivery`, only while it is the signer's
  turn.
- A signed copy that is a version the host stamped part way through signing in the platform (one a later signer was
  shown, or how a document stands on a request that has not completed) is refused, on any request on the subject. A
  completed request's stamped result arriving as a copy changes nothing.
- A provider may say it tells no signer it is their turn (`notifies_signers?/0`, optional). `Providers.Upload` says
  so, and a paper request records no `notified` event.
- Parallel routing: a request drafted with `routing: :parallel` notifies every signer at `send`. They sign in any
  order, the request completes when all have signed, and the first decline or request for changes returns it and
  withdraws the others. Signers are still numbered 1, 2, 3 … with no gap. `send` refuses a parallel request on a data
  layer that cannot lock a row.
- A signer's `view` records `viewed_sha256`, the documents as they stand. A signature's `shown_sha256` is always what
  the signer was last shown (see the behaviour change below).
- Signing, declining, asking for changes and receiving a signed copy lock the request row first with
  `FOR NO KEY UPDATE` (when the data layer can lock), so acts that arrive at the same moment are taken one after the
  other. The lock does not block a host's foreign keys to the request.
- A decline, request for changes or completing signed copy no longer fails when another signer of the request views,
  consents or is reminded at the same moment: the package's withdraw and sign-on-copy writes take a signer in any
  state where they have not acted.
- A signer act on a request that has ended is refused with an error naming the request's status.
- A request's `message` to its signers: optional, set at `draft` or with `set_message` while it is a draft, at most
  `message_max_length` characters (a new `signature_request` option, 2000 by default). Providers read it from the
  request in their context. It is `sensitive?` and listed in `AshSignatures.payload_fields(:request)` for the host to
  seal; it is not in the completion record.
- A request's `reminders_enabled` switch (default `true`), set at `draft` or with `set_reminders` until the request
  ends. It is for the host's own reminder trigger; the package does not read it, and a signer's `remind` works with
  it off.
