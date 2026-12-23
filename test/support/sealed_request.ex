# SPDX-FileCopyrightText: 2026 Luke Galea
# SPDX-License-Identifier: MIT

defmodule AshSignatures.Test.SealedRequest do
  @moduledoc """
  A host that seals the request's `message` (`AshSignatures.payload_fields(:request)`) with
  `AshCloak`, which turns it into an argument. In memory, since only drafting is under test.
  """

  use Ash.Resource,
    domain: AshSignatures.Test.Domain,
    data_layer: Ash.DataLayer.Ets,
    extensions: [AshCloak],
    fragments: [AshSignatures.Request]

  cloak do
    vault(AshSignatures.Test.Vault)
    attributes(AshSignatures.payload_fields(:request))
    decrypt_by_default(AshSignatures.payload_fields(:request))
  end

  signature_request do
    request_document(AshSignatures.Test.RequestDocument)
    signer(AshSignatures.Test.Signer)
    signer_event(AshSignatures.Test.SignerEvent)
    completion(AshSignatures.Test.Completion)
    document_version(AshSignatures.Test.DocumentVersion)
    message_max_length(500)
  end
end
