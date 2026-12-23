# SPDX-FileCopyrightText: 2026 Luke Galea
# SPDX-License-Identifier: MIT

defmodule AshSignatures.Internal do
  @moduledoc false
  # Reads and writes a request's sibling rows on behalf of the fragments' actions.
  #
  # These are the consequences of an act the host has already authorized (a signer
  # signing, a person recalling a request): the request moving on, an event being
  # recorded, the completion being written. They run with the acting actor and tenant
  # and with `authorize?: false`, so the host's policies decide who may act, not who
  # may cause the bookkeeping that follows.

  require Ash.Query

  alias AshSignatures.Request.Info

  @open_request [:sent, :partially_signed]
  @open_signer [:pending, :notified, :viewed]

  def open_request_states, do: @open_request
  def open_signer_states, do: @open_signer

  def opts(changeset, context) do
    [actor: context.actor, tenant: changeset.tenant, authorize?: false]
  end

  def get_request!(request_resource, id, opts) do
    case get_request(request_resource, id, opts) do
      nil -> raise Ash.Error.Query.NotFound, primary_key: %{id: id}, resource: request_resource
      request -> request
    end
  end

  # The request, or nil when it cannot be read with these options (another tenant's).
  def get_request(request_resource, id, opts) do
    request_resource
    |> Ash.Query.for_read(:read, %{}, opts)
    |> Ash.Query.filter(id == ^id)
    |> Ash.read_one!()
  end

  # The request, read with its row locked for the rest of the transaction when the data layer
  # can lock, so acts that move a request on are taken one at a time. Without that capability
  # it is a plain read: only a sequential request, which has one signer acting at a time, can
  # be sent on such a data layer.
  #
  # The lock is `FOR NO KEY UPDATE`, not `FOR UPDATE`: no act changes the request's key, and a
  # host with a foreign key to the request (from its signer events, say) takes `FOR KEY SHARE`
  # on the request row each time it inserts one. `FOR UPDATE` blocks that, so a signer's view
  # racing another signer's decline deadlocked; `FOR NO KEY UPDATE` does not block it.
  @request_lock "FOR NO KEY UPDATE"

  def lock_request(request_resource, id, opts) do
    query =
      request_resource
      |> Ash.Query.for_read(:read, %{}, opts)
      |> Ash.Query.filter(id == ^id)

    query =
      if can_lock?(request_resource), do: Ash.Query.lock(query, @request_lock), else: query

    Ash.read_one!(query)
  end

  def can_lock?(request_resource),
    do: Ash.DataLayer.data_layer_can?(request_resource, {:lock, @request_lock})

  # One hash for the documents as they stand: each one's last stamped version, or its source.
  def standing_sha256(request_resource, request_id, opts) do
    request_resource
    |> documents(request_id, opts)
    |> Enum.map(&(&1.current_sha256 || &1.source_sha256))
    |> AshSignatures.Digest.shown()
  end

  def documents(request_resource, request_id, opts) do
    request_resource
    |> Info.request_document()
    |> Ash.Query.for_read(:read, %{}, opts)
    |> Ash.Query.filter(request_id == ^request_id)
    |> Ash.Query.sort(position: :asc)
    |> Ash.read!()
  end

  def signers(request_resource, request_id, opts) do
    request_resource
    |> Info.signer()
    |> Ash.Query.for_read(:read, %{}, opts)
    |> Ash.Query.filter(request_id == ^request_id)
    |> Ash.Query.sort(order: :asc)
    |> Ash.read!()
  end

  def events(request_resource, request_id, opts) do
    request_resource
    |> Info.signer_event()
    |> Ash.Query.for_read(:read, %{}, opts)
    |> Ash.Query.filter(request_id == ^request_id)
    |> Ash.Query.sort(occurred_at: :asc, id: :asc)
    |> Ash.read!()
  end

  def record_event(request_resource, attrs, opts) do
    request_resource
    |> Info.signer_event()
    |> Ash.Changeset.for_create(:record, attrs, opts)
    |> Ash.create!()
  end

  def version_sha256(request_resource, version_id, opts) do
    request_resource
    |> Info.document_version()
    |> Ash.Query.for_read(:read, %{}, opts)
    |> Ash.Query.filter(id == ^version_id)
    |> Ash.read_one!()
    |> case do
      %{sha256: sha256} when is_binary(sha256) -> {:ok, sha256}
      _ -> {:error, "no document version #{version_id} with a sha256"}
    end
  end

  def provider_context(request, opts),
    do: %{request: request, actor: opts[:actor], tenant: opts[:tenant]}

  # Withdraws every signer of the request who has not acted, recording a `withdrawn`
  # event for each.
  def withdraw_open_signers(request_resource, request_id, opts) do
    for signer <- signers(request_resource, request_id, opts),
        signer.status in @open_signer do
      signer
      |> Ash.Changeset.for_update(:withdraw, %{}, opts)
      |> Ash.update!()
    end

    :ok
  end

  # A signed copy completed the request: every signer who had not acted signed on it.
  def sign_open_signers_on_copy(request_resource, request_id, sha256, opts) do
    for signer <- signers(request_resource, request_id, opts),
        signer.status in @open_signer do
      signer
      |> Ash.Changeset.for_update(:sign_on_copy, %{sha256: sha256}, opts)
      |> Ash.update!()
    end

    :ok
  end

  # Whether the provider tells signers it is their turn (`notifies_signers?/0`, true when the
  # provider does not say).
  def notifies_signers?(provider) do
    Code.ensure_loaded(provider)

    if function_exported?(provider, :notifies_signers?, 0),
      do: provider.notifies_signers?(),
      else: true
  end

  # Tells the provider a sent request ended without completing.
  def void(request_resource, request, reason, opts) do
    with ref when is_binary(ref) <- request.provider_ref,
         provider when not is_nil(provider) <- Info.provider(request_resource, request.provider) do
      provider.void(ref, reason, provider_context(request, opts))
    else
      _ -> :ok
    end
  end

  def now, do: DateTime.utc_now()
end
