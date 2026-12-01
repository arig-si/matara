defmodule Matara.Accounts.AccessToken do
  use Matara.Schema
  import Ecto.Changeset

  alias Matara.Work.Input

  schema "access_tokens" do
    field :digest, :binary, redact: true
    field :kind, Ecto.Enum, values: [:person, :runtime, :runner]
    field :subject_id, Ecto.UUID
    field :run, :integer
  end

  def person_subject(attrs) do
    %__MODULE__{}
    |> cast(attrs, [:kind, :subject_id])
    |> validate_required([:kind, :subject_id])
    |> validate_inclusion(:kind, [:person])
    |> validate_change(:subject_id, fn :subject_id, _id ->
      case Input.parse_id(Map.get(attrs, "subject_id", Map.get(attrs, :subject_id))) do
        {:ok, _id} -> []
        :error -> [subject_id: "is invalid"]
      end
    end)
    |> apply_action(:insert)
  end
end
