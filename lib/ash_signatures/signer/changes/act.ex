# SPDX-FileCopyrightText: 2026 Luke Galea
# SPDX-License-Identifier: MIT

defmodule AshSignatures.Signer.Changes.Act do
  @moduledoc """
  One act on a signer's own row (`type:` the event it records): moves the signer's state,
  records the event and, for `signed`, `declined` and `changes_requested`, moves the request
  on. A signature is stamped into the documents first when the host supplies an
  `AshSignatures.Stamp`. Fenced on the signer's status not having changed since it was read.

  `signed_on_copy` is the package's own act when a signed copy completes the request: the
  signer is `signed`, and their `signed` event has the route `:upload` and the copy's
  SHA-256. Nothing is stamped and the request is not moved on: the copy already completed it.
  """

  use Ash.Resource.Change

  import Ash.Expr

  alias AshSignatures.Internal
  alias AshSignatures.Request.Info

  @types [
    :notified,
    :sent,
    :delivered,
    :bounced,
    :viewed,
    :consented,
    :signed,
    :declined,
    :changes_requested,
    :reminded,
    :withdrawn,
    :signed_on_copy
  ]

  @impl true
  def init(opts) do
    if opts[:type] in @types,
      do: {:ok, opts},
      else: {:error, "unknown signer act #{inspect(opts[:type])}"}
  end

  @impl true
  def change(changeset, opts, context) do
    type = opts[:type]
    signer = changeset.data

    changeset
    |> fence(type, signer)
    |> transition(type, signer)
    |> Ash.Changeset.before_action(&check_request(&1, type, context))
    |> Ash.Changeset.after_action(&follow(&1, &2, type, context))
  end

  # A signer's own act is fenced on the status it read. The package's withdraw and
  # sign-on-copy writes are fenced on the signer not having acted yet: another signer of the
  # same request may view at the same moment a decline or a completing copy withdraws or
  # signs them, and that must not fail the decline or the copy.
  defp fence(changeset, type, _signer) when type in [:withdrawn, :signed_on_copy],
    do: Ash.Changeset.filter(changeset, expr(status in ^Internal.open_signer_states()))

  defp fence(changeset, _type, signer),
    do: Ash.Changeset.filter(changeset, expr(status == ^signer.status))

  defp transition(changeset, :notified, _signer),
    do: changeset |> AshStateMachine.transition_state(:notified) |> stamp(:notified_at)

  defp transition(changeset, :viewed, signer) do
    changeset = AshStateMachine.transition_state(changeset, :viewed)
    if signer.viewed_at, do: changeset, else: stamp(changeset, :viewed_at)
  end

  defp transition(changeset, :consented, %{status: :viewed}), do: stamp(changeset, :consented_at)

  defp transition(changeset, :consented, _signer),
    do: invalid(changeset, "the signer must view the documents before consenting")

  defp transition(changeset, :signed, %{consented_at: nil}),
    do: invalid(changeset, "the signer has not consented to sign electronically")

  defp transition(changeset, :signed, _signer),
    do: changeset |> AshStateMachine.transition_state(:signed) |> stamp(:signed_at)

  defp transition(changeset, :signed_on_copy, _signer),
    do: changeset |> AshStateMachine.transition_state(:signed) |> stamp(:signed_at)

  defp transition(changeset, :reminded, %{status: status}) when status in [:notified, :viewed],
    do: changeset

  defp transition(changeset, :reminded, _signer),
    do: invalid(changeset, "only the signer whose turn it is can be reminded")

  defp transition(changeset, type, %{status: status})
       when type in [:sent, :delivered, :bounced] and status in [:notified, :viewed],
       do: changeset

  defp transition(changeset, type, _signer) when type in [:sent, :delivered, :bounced],
    do: invalid(changeset, "only the signer whose turn it is has a link to send or deliver")

  defp transition(changeset, type, _signer)
       when type in [:declined, :changes_requested, :withdrawn],
       do: changeset |> AshStateMachine.transition_state(type) |> stamp(:ended_at)

  # The request is read once, before the write: an act on a request that cannot be read
  # here (another tenant's, say), that has ended or has passed its `expires_at` is refused.
  # An act that moves the request on (a signature, a decline, a request for changes) reads it
  # with its row locked, so two signers of a parallel request acting at once are taken one
  # after the other.
  defp check_request(changeset, type, context)
       when type in [:viewed, :consented, :signed, :declined, :changes_requested] do
    opts = Internal.opts(changeset, context)
    request_resource = AshSignatures.Member.Dsl.request(changeset.resource)

    request =
      if type in [:signed, :declined, :changes_requested],
        do: Internal.lock_request(request_resource, changeset.data.request_id, opts),
        else: Internal.get_request(request_resource, changeset.data.request_id, opts)

    case request do
      nil ->
        invalid(changeset, "the signer's request was not found")

      request ->
        check_open_request(changeset, type, request_resource, request, opts)
    end
  end

  defp check_request(changeset, _type, _context), do: changeset

  # A view records the documents as they stand (`viewed_sha256`). A signature is over what
  # the signer last viewed: when the documents no longer stand that way (another signer of a
  # parallel request signed in between, and their signature was stamped in), it is refused
  # until the signer views them again.
  defp check_open_request(changeset, type, request_resource, request, opts) do
    cond do
      request.status not in Internal.open_request_states() ->
        invalid(changeset, "the request has ended (#{request.status})")

      request.expires_at && DateTime.compare(Internal.now(), request.expires_at) != :lt ->
        invalid(changeset, "the request expired at #{DateTime.to_iso8601(request.expires_at)}")

      type == :viewed ->
        standing = Internal.standing_sha256(request_resource, request.id, opts)
        Ash.Changeset.force_change_attribute(changeset, :viewed_sha256, standing)

      type == :signed ->
        standing = Internal.standing_sha256(request_resource, request.id, opts)

        case changeset.data.viewed_sha256 do
          ^standing ->
            Ash.Changeset.force_change_attribute(changeset, :shown_sha256, standing)

          # Viewed before `viewed_sha256` was recorded: what they were shown is not known.
          nil ->
            invalid(changeset, "the signer must view the documents again before signing")

          _ ->
            invalid(
              changeset,
              "the documents changed since the signer viewed them (another signature was " <>
                "stamped in): the signer must view them again before signing"
            )
        end

      true ->
        changeset
    end
  end

  defp follow(changeset, signer, type, context) do
    opts = Internal.opts(changeset, context)
    request_resource = AshSignatures.Member.Dsl.request(changeset.resource)

    Internal.record_event(request_resource, event(changeset, signer, type), opts)

    follow_event(request_resource, changeset, signer, type, opts)
  end

  defp follow_event(request_resource, changeset, signer, type, opts) do
    case type do
      :signed ->
        with :ok <- stamp(request_resource, changeset, signer, opts) do
          move_request(request_resource, signer, :advance, opts)
        end

      type when type in [:declined, :changes_requested] ->
        move_request(request_resource, signer, :return, opts)

      :reminded ->
        remind(request_resource, signer, opts)

      _ ->
        {:ok, signer}
    end
  end

  defp event(changeset, signer, :signed_on_copy) do
    %{
      request_id: signer.request_id,
      signer_id: signer.id,
      type: :signed,
      route: :upload,
      sha256: argument(changeset, :sha256)
    }
  end

  defp event(changeset, signer, type) do
    %{
      request_id: signer.request_id,
      signer_id: signer.id,
      type: type,
      route:
        if(type in [:viewed, :consented, :signed, :declined, :changes_requested],
          do: :in_platform
        ),
      sha256: if(type == :signed, do: signer.shown_sha256),
      ip_address: argument(changeset, :ip_address),
      user_agent: argument(changeset, :user_agent),
      reason: argument(changeset, :reason),
      signed_name: argument(changeset, :signed_name),
      signed_title: argument(changeset, :signed_title),
      authority: argument(changeset, :authority)
    }
  end

  # Each document as it stands gets the signature, and the stamped version becomes how it
  # stands. Nothing to do without a host `AshSignatures.Stamp`.
  defp stamp(request_resource, changeset, signer, opts) do
    case Info.stamp(request_resource) do
      nil -> :ok
      module -> stamp_documents(module, request_resource, changeset, signer, opts)
    end
  end

  defp stamp_documents(module, request_resource, changeset, signer, opts) do
    request = Internal.get_request!(request_resource, signer.request_id, opts)

    signature = %{
      signed_name: argument(changeset, :signed_name),
      signed_title: argument(changeset, :signed_title),
      authority: argument(changeset, :authority),
      signed_at: signer.signed_at
    }

    request_resource
    |> Internal.documents(request.id, opts)
    |> Enum.reduce_while(:ok, fn document, :ok ->
      input = %{
        document: document,
        version_id: document.current_version_id || document.source_version_id,
        signer: signer,
        signature: signature,
        request: request,
        actor: opts[:actor],
        tenant: opts[:tenant]
      }

      case module.stamp(input) do
        {:ok, %{version_id: version_id, sha256: sha256}} ->
          document
          |> Ash.Changeset.for_update(
            :record_progress,
            %{current_version_id: version_id, current_sha256: sha256},
            opts
          )
          |> Ash.update!()

          {:cont, :ok}

        :unchanged ->
          {:cont, :ok}

        {:error, reason} ->
          {:halt,
           {:error,
            Ash.Error.Changes.InvalidChanges.exception(
              message: "the signature could not be stamped: #{inspect(reason)}"
            )}}
      end
    end)
  end

  defp argument(changeset, name) do
    if Ash.Resource.Info.action_input?(changeset.resource, changeset.action.name, name),
      do: Ash.Changeset.get_argument(changeset, name)
  end

  defp move_request(request_resource, signer, action, opts) do
    request_resource
    |> Internal.get_request!(signer.request_id, opts)
    |> Ash.Changeset.for_update(action, %{}, opts)
    |> Ash.update!()

    {:ok, signer}
  end

  defp remind(request_resource, signer, opts) do
    request = Internal.get_request!(request_resource, signer.request_id, opts)

    with ref when is_binary(ref) <- request.provider_ref,
         provider when not is_nil(provider) <- Info.provider(request_resource, request.provider) do
      case provider.remind(ref, signer, Internal.provider_context(request, opts)) do
        :ok ->
          {:ok, signer}

        {:error, reason} ->
          {:error, "the provider could not send the reminder: #{inspect(reason)}"}
      end
    else
      _ -> {:ok, signer}
    end
  end

  defp stamp(changeset, attribute),
    do: Ash.Changeset.force_change_attribute(changeset, attribute, Internal.now())

  defp invalid(changeset, message),
    do:
      Ash.Changeset.add_error(
        changeset,
        Ash.Error.Changes.InvalidChanges.exception(message: message)
      )
end
