<!--
SPDX-FileCopyrightText: 2026 Luke Galea
SPDX-License-Identifier: MIT
-->

# AshSignatures

<!-- package-card:overview:start -->

Signature requests for Ash: ask people to sign or acknowledge exact document versions, in order or all at once, and keep an append-only record of who signed what.

- **Status:** early. Version 0.1.0, git only, nothing tagged.
- **On the [spectrum](https://github.com/lukegalea/ash_enterprise/blob/main/docs/manifesto/08-models-observe-declarations-decide.md#the-spectrum):** a person or an open-ended model. A person signs; no model takes part. The package records the act through declared states and append-only events.
- **Where it fits:** [the domain map](https://github.com/lukegalea/ash_enterprise/blob/main/docs/DOMAIN-MAP.md).

<!-- package-card:overview:end -->

## The idea in thirty seconds

A request asks people to sign or acknowledge exact document versions, in order or all at once. Each signer acts on
their own row, every act is an append-only event with its own hash, and a completed request has one completion record whose hash
covers what was signed, by whom, over which hashes.

The package ships Spark fragments. You include them on resources built from your own base resource:

```elixir
defmodule MyClinic.Consent.Request do
  use MyClinic.Resource, fragments: [AshSignatures.Request]

  signature_request do
    request_document MyClinic.Consent.RequestDocument
    signer MyClinic.Consent.Signer
    signer_event MyClinic.Consent.SignerEvent
    completion MyClinic.Consent.Completion
    document_version MyClinic.Records.DocumentVersion
  end

  # Your table, tenancy and policies.
end

defmodule MyClinic.Consent.Signer do
  use MyClinic.Resource, fragments: [AshSignatures.Signer]

  signatures do
    request MyClinic.Consent.Request
  end
end
```

Draft a request, add its documents and signers, send it, and let each signer `view`, `consent` and `sign` in turn, or
in any order when the request was drafted with `routing: :parallel`.
A signed paper copy goes to the request's `receive_signed_copy`. See [usage-rules.md](usage-rules.md) and
[what the host supplies](documentation/topics/what-the-host-supplies.md).

A signature here is a simple electronic signature: identity is whatever your application uses to let the signer reach
their row.

## Installation

Not yet on Hex, and there is no tagged release. As a git dependency:

```elixir
def deps do
  [
    {:ash_signatures, github: "lukegalea/ash_signatures"}
  ]
end
```

It needs Elixir 1.20 or later. CI runs on OTP 27. The data layer is yours; the test host uses AshPostgres on
Postgres 16.

## Works with

<!-- package-card:works-with:start -->

| With | You get | How it arrives | Where they join |
|---|---|---|---|
| `ash_state_machine` | The request and each signer move only through declared states. | required dependency | [code](lib/ash_signatures/request.ex) |
| `ash_cloak` | A host can encrypt the signer's personal fields, and each event's hash still covers them. | development and tests | [code](lib/ash_signatures/signer_event/hash.ex) |

<!-- package-card:works-with:end -->

## What it adds

<!-- package-card:surfaces:start -->

| Surface | Kind |
|---|---|
| [`AshSignatures.Request`](lib/ash_signatures/request.ex) | fragment: the request and its states |
| [`AshSignatures.RequestDocument`](lib/ash_signatures/request_document.ex) | fragment: one document version signers are shown |
| [`AshSignatures.Signer`](lib/ash_signatures/signer.ex) | fragment: one person, in order |
| [`AshSignatures.SignerEvent`](lib/ash_signatures/signer_event.ex) | fragment: append-only, hashed events |
| [`AshSignatures.Completion`](lib/ash_signatures/completion.ex) | fragment: the completion record and `record_hash` |
| [`AshSignatures.Provider`](lib/ash_signatures/provider.ex) | behaviour for whoever runs the signing |
| [`Providers.InPlatform`, `Providers.Upload`](lib/ash_signatures/providers/upload.ex) | providers: your own screen, or an uploaded paper copy; neither makes a network call |
| [`AshSignatures.Stamp`](lib/ash_signatures/stamp.ex) | optional behaviour: your code puts each signature into the documents |

<!-- package-card:surfaces:end -->

## See it working

<!-- package-card:journeys:start -->

- [Acknowledge a policy](https://github.com/lukegalea/ash_enterprise/blob/main/docs/journeys/en/acknowledge_a_policy.md)

A worked example that CI runs: [`test/ash_signatures/in_platform_test.exs`](test/ash_signatures/in_platform_test.exs).

<!-- package-card:journeys:end -->

## What it does not do

<!-- package-card:limits:start -->

- A simple electronic signature only: no cryptographic seals, trusted timestamps or hosted e-signature providers.
- It does not draw into a PDF. Your `AshSignatures.Stamp` does, if you want that.
- Signers act in order, or all at once. There are no signing groups (some at once, then the next).
- No signer account model: how a signer is identified is yours.
- It schedules nothing. You run `expire` and reminders from your own triggers, and send the messages.
- The fragments contain no policies. You supply data layer, tenancy, policies, consent wording and retention.

<!-- package-card:limits:end -->

## Guides

- [What the host supplies](documentation/topics/what-the-host-supplies.md): the decisions that are yours, and the
  writes the package makes for an act.
- [The boundary](documentation/topics/the-boundary.md): what the package may not depend on.
- [Usage rules](usage-rules.md): the rules to follow when you wire it into a host.

## Development

`mix test` needs a Postgres server. `scripts/check-boundary.sh` checks the dependency boundary. CI runs both.

## Licence

MIT. See [LICENSE](LICENSE).
