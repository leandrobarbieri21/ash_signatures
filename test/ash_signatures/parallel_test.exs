# SPDX-FileCopyrightText: 2026 Luke Galea
# SPDX-License-Identifier: MIT

defmodule AshSignatures.ParallelTest do
  @moduledoc """
  Parallel routing: every signer is asked when the request is sent, signs in any order, and
  the first decline ends the request. On a stamping host, a signature is over what the
  signer last viewed.
  """

  use AshSignatures.DataCase, async: true

  import AshSignatures.Test.Fixtures

  alias AshSignatures.Errors.ViewAgain
  alias AshSignatures.Test.Domain

  defp request(id), do: Domain.get_request!(id, authorize?: false)

  defp types(request_id), do: Enum.map(events(request_id), &{&1.type, &1.signer_id})

  defp documents(request_id),
    do: Domain.list_documents!(query: [filter: [request_id: request_id]], authorize?: false)

  describe "send" do
    test "notifies every signer at once, once each" do
      %{request: request, source: source, signers: [patient, clinician]} =
        sent(routing: :parallel, provider: :recording)

      assert request.routing == :parallel
      assert request.status == :sent
      assert signer(patient.id).status == :notified
      assert signer(clinician.id).status == :notified
      assert types(request.id) == [{:notified, patient.id}, {:notified, clinician.id}]

      # The digest is taken the same way as for a sequential request: order is display order.
      assert request.documents_digest ==
               AshSignatures.Digest.sha256_hex(%{
                 documents: [source.sha256],
                 signers: [%{role: :patient, order: 1}, %{role: :clinician, order: 2}]
               })
    end

    test "still needs signers numbered 1, 2, 3 … with no gap" do
      %{request: request} = draft(routing: :parallel, roles: [:patient])
      Domain.add_signer!(%{request_id: request.id, role: :clinician, order: 3}, authorize?: false)

      assert {:error, error} = Domain.send_request(request, authorize?: false)
      assert Exception.message(error) =~ "no gaps"
    end

    test "a routing the package does not know is refused when drafting" do
      assert {:error, _} =
               Domain.draft_request(
                 %{
                   subject_type: "visit",
                   subject_id: subject(),
                   purpose: :execute,
                   routing: :shuffled
                 },
                 authorize?: false
               )
    end

    test "a provider that tells no one notifies no one, as with sequential routing" do
      %{request: request, signers: signers} = sent(routing: :parallel, provider: :upload)

      assert Enum.all?(signers, &(signer(&1.id).status == :pending))
      assert events(request.id) == []
    end
  end

  describe "signing in any order" do
    test "the last signer in order may sign first; the request completes when all have signed" do
      %{request: request, signers: [patient, clinician]} = sent(routing: :parallel)

      sign_through(signer(clinician.id))

      assert request(request.id).status == :partially_signed
      assert signer(patient.id).status == :notified

      sign_through(signer(patient.id))

      completed = request(request.id)
      assert completed.status == :completed
      assert completed.ended_at

      assert [completion] =
               Domain.list_completions!(
                 query: [filter: [request_id: request.id]],
                 authorize?: false
               )

      assert completion.record["request"]["routing"] == "parallel"
      assert Enum.map(completion.record["signers"], & &1["status"]) == ["signed", "signed"]

      # Nobody is notified a second time when another signer signs.
      assert Enum.count(events(request.id), &(&1.type == :notified)) == 2
    end

    test "any notified signer can be reminded, and can record a send, before anyone acts" do
      %{request: request, signers: [patient, clinician]} =
        sent(routing: :parallel, provider: :recording)

      Domain.remind!(signer(clinician.id), authorize?: false)
      assert_received {:provider, :remind, _ref, id} when id == clinician.id
      Domain.record_send!(signer(patient.id), authorize?: false)

      assert Enum.map(events(request.id), & &1.type) == [:notified, :notified, :reminded, :sent]
    end
  end

  describe "the first decline ends the request" do
    test "a decline returns the request and withdraws the signers who have not acted" do
      %{request: request, signers: [patient, clinician, witness]} =
        sent(routing: :parallel, provider: :recording, roles: [:patient, :clinician, :witness])

      sign_through(signer(patient.id))

      signer(witness.id)
      |> Domain.view!(authorize?: false)
      |> Domain.decline!("SYNTHETIC: wrong clinic", authorize?: false)

      assert request(request.id).status == :returned
      assert_received {:provider, :void, _ref, :returned}
      assert signer(patient.id).status == :signed
      assert signer(witness.id).status == :declined
      assert signer(clinician.id).status == :withdrawn

      # The withdrawn signer cannot act any more.
      assert {:error, _} = Domain.view(signer(clinician.id), authorize?: false)

      assert Domain.list_completions!(
               query: [filter: [request_id: request.id]],
               authorize?: false
             ) == []
    end

    test "a request for changes returns it too" do
      %{request: request, signers: [patient, clinician]} = sent(routing: :parallel)

      signer(clinician.id)
      |> Domain.view!(authorize?: false)
      |> Domain.request_changes!("SYNTHETIC: add the allergy line", authorize?: false)

      assert request(request.id).status == :returned
      assert signer(patient.id).status == :withdrawn
    end

    test "a signer who viewed before the decline cannot sign after it" do
      %{request: request, signers: [patient, clinician]} = sent(routing: :parallel)

      viewed =
        signer(patient.id)
        |> Domain.view!(authorize?: false)
        |> Domain.consent!(authorize?: false)

      signer(clinician.id)
      |> Domain.view!(authorize?: false)
      |> Domain.decline!("SYNTHETIC: not my patient", authorize?: false)

      assert {:error, _} = Domain.sign(viewed, authorize?: false)
      assert signer(patient.id).status == :withdrawn
      assert request(request.id).status == :returned
    end
  end

  describe "what a signer was shown, on a stamping host" do
    test "a signature stamped in after a signer viewed makes them view again before signing" do
      %{request: request, source: source, signers: [patient, clinician]} =
        sent(routing: :parallel, subject_type: "stamped-visit")

      # Both open the unsigned document.
      patient_viewed =
        signer(patient.id)
        |> Domain.view!(authorize?: false)
        |> Domain.consent!(authorize?: false)

      assert patient_viewed.viewed_sha256 == source.sha256

      sign_through(signer(clinician.id), %{signed_name: "SYNTHETIC Dr Lee"})

      [%{current_sha256: after_clinician, current_version_id: clinician_version}] =
        documents(request.id)

      assert after_clinician != source.sha256

      # The patient was shown the unsigned document; it no longer stands that way.
      assert {:error, error} =
               Domain.sign(patient_viewed, %{signed_name: "SYNTHETIC Pat"}, authorize?: false)

      assert %Ash.Error.Invalid{errors: [%ViewAgain{reason: :documents_changed} = refusal]} =
               error

      assert refusal.signer_id == patient.id
      assert Exception.message(error) =~ "view them again"
      assert signer(patient.id).status == :viewed
      assert request(request.id).status == :partially_signed

      # Viewing again shows the document with the clinician's signature, and the patient signs
      # over exactly that.
      viewed_again = Domain.view!(signer(patient.id), authorize?: false)
      assert viewed_again.viewed_sha256 == after_clinician

      signed = Domain.sign!(viewed_again, %{signed_name: "SYNTHETIC Pat"}, authorize?: false)
      assert signed.shown_sha256 == after_clinician

      patient_event =
        Enum.find(events(request.id), &(&1.type == :signed and &1.signer_id == patient.id))

      assert patient_event.sha256 == after_clinician

      # The result carries both signatures: the patient's stamp went on the clinician's version.
      assert request(request.id).status == :completed
      [%{result_sha256: result_sha256}] = documents(request.id)

      assert result_sha256 ==
               :crypto.hash(:sha256, "#{clinician_version}+signer1:SYNTHETIC Pat")
               |> Base.encode16(case: :lower)
    end

    test "a signer who viewed before viewed_sha256 was recorded views again, with either routing" do
      for routing <- [:sequential, :parallel] do
        %{request: request, signers: [patient | _]} = sent(routing: routing)

        viewed =
          signer(patient.id)
          |> Domain.view!(authorize?: false)
          |> Domain.consent!(authorize?: false)

        # As a row viewed before the package recorded the hash: in flight at the upgrade.
        Repo.query!("UPDATE signature_signers SET viewed_sha256 = NULL WHERE id = $1", [
          Ecto.UUID.dump!(patient.id)
        ])

        assert {:error, error} = Domain.sign(signer(patient.id), authorize?: false)

        assert %Ash.Error.Invalid{errors: [%ViewAgain{reason: :view_not_recorded} = refusal]} =
                 error

        assert refusal.signer_id == patient.id
        assert Exception.message(error) =~ "must view the documents again"
        refute Exception.message(error) =~ "stamped in"

        assert %{status: :signed} =
                 patient.id
                 |> signer()
                 |> Domain.view!(authorize?: false)
                 |> Domain.sign!(authorize?: false)

        assert viewed.request_id == request.id
      end
    end

    test "the version stamped part way through is still never a signed copy" do
      subject = subject()

      %{request: request, signers: [patient, clinician]} =
        sent(routing: :parallel, subject: subject, subject_type: "stamped-visit")

      sign_through(signer(clinician.id), %{signed_name: "SYNTHETIC Dr Lee"})
      [%{current_version_id: partial_id}] = documents(request.id)

      sign_through(signer(patient.id), %{signed_name: "SYNTHETIC Pat"})
      assert request(request.id).status == :completed

      %{request: other} = sent(subject: subject, subject_type: "stamped-visit")

      assert {:error, error} = Domain.receive_signed_copy(other, partial_id, authorize?: false)
      assert Exception.message(error) =~ "partly signed"
    end

    test "with sequential routing the documents never change between a view and a signature" do
      %{request: request, signers: [patient, clinician]} =
        sent(subject_type: "stamped-visit")

      sign_through(signer(patient.id), %{signed_name: "SYNTHETIC Pat"})
      [%{current_sha256: after_patient}] = documents(request.id)

      signed = sign_through(signer(clinician.id), %{signed_name: "SYNTHETIC Dr Lee"})
      assert signed.viewed_sha256 == after_patient
      assert signed.shown_sha256 == after_patient
      assert request(request.id).status == :completed
    end
  end
end
