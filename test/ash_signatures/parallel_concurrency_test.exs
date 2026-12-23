# SPDX-FileCopyrightText: 2026 Luke Galea
# SPDX-License-Identifier: MIT

defmodule AshSignatures.ParallelConcurrencyTest do
  @moduledoc """
  Signers of a parallel request acting at the same moment, each in their own committed
  transaction.

  Two signatures at once: the request row lock takes them one after the other. Without it,
  each sees the other unsigned and the request stays `partially_signed`, and on a stamping
  host one stamp is lost.

  A view racing a decline or a completing copy: the test host's events have a foreign key to
  the request, so recording the view takes `FOR KEY SHARE` on the request row while the
  decline holds the request lock and waits on the viewing signer's row. The lock must not
  block that (`FOR UPDATE` deadlocked), and the withdraw or sign-on-copy must still take the
  signer once they have viewed.

  The rows committed here are deleted when each test ends: every primary key is a UUIDv7, so
  rows from this test are those with an id after the one taken when it started.
  """

  # The Ecto sandbox mode is global to the repo: the signers need their own connections and
  # committed transactions, so the mode is :auto for the length of this file.
  use ExUnit.Case, async: false

  import AshSignatures.Test.Fixtures

  alias AshSignatures.Test.{Domain, Repo}

  # Children before parents, for the foreign key from events to requests.
  @tables ~w(signature_signer_events signature_completions signature_request_documents
             signature_signers signature_requests document_versions)

  setup do
    Ecto.Adapters.SQL.Sandbox.mode(Repo, :auto)
    floor = Ecto.UUID.dump!(Ash.UUIDv7.generate())

    on_exit(fn ->
      for table <- @tables, do: Repo.query!("DELETE FROM #{table} WHERE id >= $1", [floor])
      Ecto.Adapters.SQL.Sandbox.mode(Repo, :manual)
    end)
  end

  # Holds `signer`'s row locked in a transaction of its own, as a signer act does between
  # updating the row and recording its event; on `:go`, views (recording the event) and
  # commits.
  defp view_holding_row(signer) do
    parent = self()

    Task.async(fn ->
      Repo.transaction(fn ->
        Repo.query!("SELECT 1 FROM signature_signers WHERE id = $1 FOR UPDATE", [
          Ecto.UUID.dump!(signer.id)
        ])

        send(parent, :row_held)

        receive do
          :go -> Domain.view(signer, authorize?: false)
        end
      end)
    end)
  end

  # Waits until some session of this database is waiting on a lock.
  defp await_lock_wait(tries \\ 200)
  defp await_lock_wait(0), do: flunk("no session waited on a lock")

  defp await_lock_wait(tries) do
    %{rows: [[waiting]]} =
      Repo.query!(
        "SELECT count(*) FROM pg_stat_activity " <>
          "WHERE datname = current_database() AND wait_event_type = 'Lock'"
      )

    if waiting > 0 do
      :ok
    else
      Process.sleep(10)
      await_lock_wait(tries - 1)
    end
  end

  # Runs `act` while `held`'s row is locked by a view in flight, then lets the view finish.
  defp race_view(held, act) do
    viewing = view_holding_row(held)
    assert_receive :row_held, 5_000

    acting = Task.async(act)
    await_lock_wait()
    send(viewing.pid, :go)

    {Task.await(viewing, 15_000), Task.await(acting, 15_000)}
  end

  # Every signer has viewed and consented; then all sign at once.
  defp sign_at_once(signers) do
    ready =
      for signer <- signers do
        signer.id
        |> signer()
        |> Domain.view!(authorize?: false)
        |> Domain.consent!(authorize?: false)
      end

    parent = self()

    tasks =
      for {signer, i} <- Enum.with_index(ready, 1) do
        Task.async(fn ->
          send(parent, {:ready, self()})

          receive do
            :go -> Domain.sign(signer, %{signed_name: "SYNTHETIC signer #{i}"}, authorize?: false)
          end
        end)
      end

    for _ <- tasks, do: receive(do: ({:ready, pid} -> send(pid, :go)))
    Enum.map(tasks, &Task.await(&1, 15_000))
  end

  test "both signatures count, and the request completes" do
    for _ <- 1..5 do
      %{request: request, signers: signers} = sent(routing: :parallel)

      assert [{:ok, _}, {:ok, _}] = sign_at_once(signers)
      assert Domain.get_request!(request.id, authorize?: false).status == :completed
    end
  end

  test "on a stamping host, the second signer is refused until they view the first signature" do
    for _ <- 1..5 do
      %{request: request, signers: signers} =
        sent(routing: :parallel, subject_type: "stamped-visit")

      results = sign_at_once(signers)

      assert Enum.count(results, &match?({:ok, _}, &1)) == 1
      assert {:error, error} = Enum.find(results, &match?({:error, _}, &1))

      assert %Ash.Error.Invalid{
               errors: [%AshSignatures.Errors.ViewAgain{reason: :documents_changed}]
             } =
               error

      assert Domain.get_request!(request.id, authorize?: false).status == :partially_signed

      [waiting] = Enum.filter(signers, &(signer(&1.id).status == :viewed))

      waiting.id
      |> signer()
      |> Domain.view!(authorize?: false)
      |> Domain.sign!(%{signed_name: "SYNTHETIC signer"}, authorize?: false)

      assert Domain.get_request!(request.id, authorize?: false).status == :completed
    end
  end

  test "a view racing another signer's decline: neither deadlocks, and the viewer is withdrawn" do
    %{request: request, signers: [patient, clinician]} = sent(routing: :parallel)
    declining = clinician.id |> signer() |> Domain.view!(authorize?: false)

    {viewed, declined} =
      race_view(signer(patient.id), fn ->
        Domain.decline(declining, "SYNTHETIC: wrong patient", authorize?: false)
      end)

    assert {:ok, {:ok, _}} = viewed
    assert {:ok, %{status: :declined}} = declined
    assert Domain.get_request!(request.id, authorize?: false).status == :returned
    assert signer(patient.id).status == :withdrawn

    assert events(request.id)
           |> Enum.filter(&(&1.signer_id == patient.id))
           |> Enum.map(& &1.type) == [:notified, :viewed, :withdrawn]
  end

  test "a view racing a completing signed copy: the viewer is signed on the copy" do
    %{request: request, signers: [patient, clinician]} = sent(routing: :parallel)
    copy = version("SYNTHETIC signed on paper #{System.unique_integer([:positive])}")

    {viewed, received} =
      race_view(signer(patient.id), fn ->
        Domain.receive_signed_copy(request, copy.id, authorize?: false)
      end)

    assert {:ok, {:ok, _}} = viewed
    assert {:ok, %{status: :completed}} = received
    assert signer(patient.id).status == :signed
    assert signer(clinician.id).status == :signed
  end
end
