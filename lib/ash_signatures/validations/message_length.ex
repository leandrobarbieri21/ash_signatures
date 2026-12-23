# SPDX-FileCopyrightText: 2026 Luke Galea
# SPDX-License-Identifier: MIT

defmodule AshSignatures.Validations.MessageLength do
  @moduledoc """
  Refuses a request `message` longer than the host's `message_max_length` (in
  `signature_request`, 2000 characters unless the host says otherwise). Reads the `message`
  argument when the action has one, as it does once a host seals the field with
  `AshCloak`, and the attribute otherwise.
  """

  use Ash.Resource.Validation

  alias AshSignatures.Request.Info

  @impl true
  def validate(changeset, _opts, _context) do
    max = Info.message_max_length(changeset.resource)

    case message(changeset) do
      message when is_binary(message) ->
        if String.length(message) > max,
          do: {:error, field: :message, message: "must be at most #{max} characters"},
          else: :ok

      _ ->
        :ok
    end
  end

  defp message(changeset) do
    if Ash.Resource.Info.action_input?(changeset.resource, changeset.action.name, :message) and
         Map.has_key?(changeset.arguments, :message),
       do: Ash.Changeset.get_argument(changeset, :message),
       else: Ash.Changeset.get_attribute(changeset, :message)
  end
end
