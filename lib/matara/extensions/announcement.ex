defmodule Matara.Extensions.Announcement do
  @moduledoc "What an Extension says about itself in its answer to `initialize`."

  use Ecto.Schema

  import Ecto.Changeset

  @primary_key false
  embedded_schema do
    field :identifier, :string
    field :hooks, {:array, :string}
    field :events, {:array, :string}, default: []
    field :depends_on, {:array, :string}, default: []
    field :title, :string

    embeds_one :ui, Ui, primary_key: false do
      field :settings, :string
    end
  end

  def parse(result, identifier) do
    {depends_on, result} = Map.pop(result, "dependsOn", [])

    %__MODULE__{identifier: identifier}
    |> cast(Map.put(result, "depends_on", depends_on), [:hooks, :events, :depends_on, :title])
    |> cast_embed(:ui, with: &cast(&1, &2, [:settings]))
    |> validate_required([:hooks, :events, :depends_on])
    |> apply_action(:initialize)
    |> case do
      {:ok, said} ->
        {:ok, %{said | title: said.title || identifier, ui: said.ui || %__MODULE__.Ui{}}}

      {:error, _changeset} ->
        {:error, :malformed}
    end
  end
end
