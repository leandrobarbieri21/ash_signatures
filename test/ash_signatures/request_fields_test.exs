# SPDX-FileCopyrightText: 2026 Luke Galea
# SPDX-License-Identifier: MIT

defmodule AshSignatures.RequestFieldsTest do
  @moduledoc """
  A request's message to its signers and its reminders switch: fields the host reads (an
  invitation, its own reminder trigger). The package only keeps them.
  """

  use AshSignatures.DataCase, async: true

  import AshSignatures.Test.Fixtures

  alias AshSignatures.Test.{Domain, Request, SealedRequest}

  defp draft_with(attrs) do
    Domain.draft_request(
      Map.merge(%{subject_type: "visit", subject_id: subject(), purpose: :execute}, attrs),
      authorize?: false
    )
  end

  defp set_message(request, message),
    do:
      request
      |> Ash.Changeset.for_update(:set_message, %{message: message}, authorize?: false)
      |> Ash.update()

  defp set_reminders(request, enabled),
    do:
      request
      |> Ash.Changeset.for_update(:set_reminders, %{reminders_enabled: enabled},
        authorize?: false
      )
      |> Ash.update()

  describe "message" do
    test "is optional, and kept when the request is drafted" do
      assert {:ok, %{message: nil}} = draft_with(%{})

      assert {:ok, %{message: "SYNTHETIC please sign before Friday"}} =
               draft_with(%{message: "SYNTHETIC please sign before Friday"})
    end

    test "is at most message_max_length characters, 2000 by default" do
      assert AshSignatures.Request.Info.message_max_length(Request) == 2000
      assert {:ok, _} = draft_with(%{message: String.duplicate("é", 2000)})
      assert {:error, error} = draft_with(%{message: String.duplicate("a", 2001)})
      assert Exception.message(error) =~ "at most 2000"
    end

    test "can change while the request is a draft, and not once it is sent" do
      %{request: request} = draft()

      assert {:ok, request} = set_message(request, "SYNTHETIC first")

      assert {:ok, %{message: "SYNTHETIC second"} = request} =
               set_message(request, "SYNTHETIC second")

      assert {:error, _} = set_message(request, String.duplicate("a", 2001))

      sent = Domain.send_request!(request, authorize?: false)
      assert sent.message == "SYNTHETIC second"
      assert {:error, error} = set_message(sent, "SYNTHETIC too late")
      assert Exception.message(error) =~ "has been sent"
    end

    test "reaches the provider with the request" do
      %{request: request} = draft()
      {:ok, request} = set_message(request, "SYNTHETIC from the clinic")

      Domain.send_request!(request, %{provider: :recording}, authorize?: false)

      assert_received {:provider, :create_context,
                       %{request: %{message: "SYNTHETIC from the clinic"}}}
    end

    test "is listed for the host to seal, and is sensitive" do
      assert AshSignatures.payload_fields(:request) == [:message]
      assert Ash.Resource.Info.attribute(Request, :message).sensitive?
    end

    test "is checked against the host's limit when the host seals it" do
      # AshCloak replaces the attribute with an encrypted one and a `message` argument.
      refute Ash.Resource.Info.attribute(SealedRequest, :message)
      assert Ash.Resource.Info.action_input?(SealedRequest, :draft, :message)

      draft = fn message ->
        SealedRequest
        |> Ash.Changeset.for_create(
          :draft,
          %{subject_type: "visit", subject_id: subject(), purpose: :execute, message: message},
          authorize?: false
        )
        |> Ash.create()
      end

      assert {:ok, request} = draft.(String.duplicate("a", 500))
      assert is_binary(request.encrypted_message)
      assert {:error, error} = draft.(String.duplicate("a", 501))
      assert Exception.message(error) =~ "at most 500"
    end
  end

  describe "reminders_enabled" do
    test "is on unless the request is drafted with it off" do
      assert {:ok, %{reminders_enabled: true}} = draft_with(%{})
      assert {:ok, %{reminders_enabled: false}} = draft_with(%{reminders_enabled: false})
    end

    test "switches on and off while the request is out for signature, not once it has ended" do
      %{request: request, signers: [patient, _]} = sent()

      assert {:ok, request} = set_reminders(request, false)
      refute request.reminders_enabled

      # The switch is for the host's automatic reminders: a reminder by hand still works.
      assert %{status: :notified} = Domain.remind!(signer(patient.id), authorize?: false)

      assert {:ok, %{reminders_enabled: true} = request} = set_reminders(request, true)

      request = Domain.recall_request!(request, authorize?: false)
      assert {:error, error} = set_reminders(request, false)
      assert Exception.message(error) =~ "has ended"
    end
  end
end
