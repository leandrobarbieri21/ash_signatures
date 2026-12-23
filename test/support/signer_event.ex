# SPDX-FileCopyrightText: 2026 Luke Galea
# SPDX-License-Identifier: MIT

defmodule AshSignatures.Test.SignerEvent do
  @moduledoc """
  The test host's resource for the `AshSignatures.SignerEvent` fragment. Its events have a
  foreign key to the request, as a host's usually do: inserting one takes `FOR KEY SHARE` on
  the request row, which the package's request lock must not block.
  """

  use Ash.Resource,
    domain: AshSignatures.Test.Domain,
    data_layer: AshPostgres.DataLayer,
    fragments: [AshSignatures.SignerEvent]

  postgres do
    table "signature_signer_events"
    repo AshSignatures.Test.Repo
  end

  relationships do
    belongs_to :request, AshSignatures.Test.Request do
      define_attribute? false
      public? true
    end
  end
end
