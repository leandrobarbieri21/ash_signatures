# SPDX-FileCopyrightText: 2026 Luke Galea
# SPDX-License-Identifier: MIT

defmodule AshSignatures.Errors.ViewAgain do
  @moduledoc """
  A signature refused because what the signer was shown is not what they would sign over.
  The host shows the documents again, calls `view`, and the signer signs.

  Raised by a signer's `sign`, inside `Ash.Error.Invalid`. Match on the struct and its
  `reason`, not on the message:

    * `:documents_changed`: the documents no longer stand as they did at the signer's last
      `view` (another signer of a parallel request signed in between, and their signature was
      stamped in).
    * `:view_not_recorded`: the signer's last `view` recorded no `viewed_sha256` (they viewed
      before the package recorded it, so what they were shown is not known).

  `signer_id` is the signer's id.

      case MyApp.sign(signer, input) do
        {:error, %Ash.Error.Invalid{errors: errors}} ->
          if Enum.any?(errors, &match?(%AshSignatures.Errors.ViewAgain{}, &1)),
            do: show_the_documents_again(signer)
      end
  """

  use Splode.Error, fields: [:reason, :signer_id], class: :invalid

  @type reason :: :documents_changed | :view_not_recorded

  @impl true
  def message(%{reason: :documents_changed}),
    do:
      "the documents changed since the signer viewed them (another signature was stamped " <>
        "in): the signer must view them again before signing"

  def message(%{reason: :view_not_recorded}),
    do: "the signer must view the documents again before signing"
end
