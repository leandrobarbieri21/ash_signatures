# SPDX-FileCopyrightText: 2026 Luke Galea
# SPDX-License-Identifier: MIT

defmodule AshSignatures.ParallelConcurrencyTest do
  @moduledoc """
  Two signers of a parallel request signing at the same moment, each in their own committed
  transaction. The request row lock takes them one after the other: without it, each sees the
  other unsigned and the request stays `partially_signed`, and on a stamping host one stamp
  is lost.
  """

  # The Ecto sandbox mode is global to the repo: the signers need their own connections and
  # committed transactions, so the mode is :auto for the length of this file.
  use ExUnit.Case, async: false

  import AshSignatures.Test.Fixtures

  alias AshSignatures.Test.{Domain, Repo}

  setup do
    Ecto.Adapters.SQL.Sandbox.mode(Repo, :auto)
    on_exit(fn -> Ecto.Adapters.SQL.Sandbox.mode(Repo, :manual) end)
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
      assert Exception.message(error) =~ "view them again"
      assert Domain.get_request!(request.id, authorize?: false).status == :partially_signed

      [waiting] = Enum.filter(signers, &(signer(&1.id).status == :viewed))

      waiting.id
      |> signer()
      |> Domain.view!(authorize?: false)
      |> Domain.sign!(%{signed_name: "SYNTHETIC signer"}, authorize?: false)

      assert Domain.get_request!(request.id, authorize?: false).status == :completed
    end
  end
end
