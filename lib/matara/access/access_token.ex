defmodule Matara.Access.AccessToken do
  @moduledoc false
  use Matara.Schema
  use Matara.OpenApi

  import Ecto.Changeset

  alias Matara.Access.Principal
  alias OpenApiSpex.Schema

  schema "access_tokens" do
    field :digest, :binary, redact: true
    field :token, :string, virtual: true, redact: true
    field :principal, Principal
    field :name, :string
    field :kind, :string, virtual: true
    field :subject_id, :string, virtual: true
  end

  open_api_property(key: :id, schema: uuid())
  open_api_property(key: :kind, schema: enum(~w(user runtime runner workbench_provider)))

  open_api_property(
    key: :subject_id,
    schema: %{
      nullable(text())
      | description: "User, Work Item or Workbench Provider identifier. Null for Runtime."
    }
  )

  open_api_property(
    key: :token,
    schema: %Schema{type: :string, description: "Bearer credential returned only on issue."}
  )

  open_api_schema(
    title: "Token",
    description: "A bearer credential and whom it names.",
    properties: [:id, :kind, :subject_id],
    required: [:id, :kind, :subject_id]
  )

  open_api_schema(
    title: "IssuedToken",
    description: "A bearer credential as its issue returns it.",
    properties: [:id, :token],
    required: [:id, :token]
  )

  def derive(%__MODULE__{principal: %{kind: kind, id: id}} = token) do
    %{token | kind: kind, subject_id: if(id == "", do: nil, else: id)}
  end

  def issued_at(%__MODULE__{id: id}) do
    {:ok, <<milliseconds::48, _::80>>} = Ecto.UUID.dump(id)
    DateTime.from_unix!(milliseconds, :millisecond)
  end

  def changeset(token, attrs) do
    token
    |> cast(attrs, [:principal, :token, :digest])
    |> validate_required([:principal, :token, :digest])
    |> unique_constraint(:digest)
  end
end
