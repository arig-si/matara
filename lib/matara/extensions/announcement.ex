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

    embeds_one :ui, Ui, primary_key: false do
      field :settings, :string
    end

    embeds_many :routes, Route, primary_key: false do
      field :path, :string
      field :public, :boolean, default: false
    end

    embeds_many :models, Model, primary_key: false do
      field :name, :string
      field :output, :string
      field :parameters, {:map, {:array, :string}}, default: %{}
    end
  end

  def parse(result, identifier) do
    {depends_on, result} = Map.pop(result, "dependsOn", [])

    %__MODULE__{identifier: identifier}
    |> cast(Map.put(result, "depends_on", depends_on), [:hooks, :events, :depends_on])
    |> cast_embed(:ui, with: &cast(&1, &2, [:settings]))
    |> cast_embed(:routes, with: &route_changeset/2)
    |> cast_embed(:models, with: &model_changeset/2)
    |> validate_required([:hooks, :events, :depends_on])
    |> apply_action(:initialize)
    |> case do
      {:ok, said} ->
        {:ok, %{said | ui: said.ui || %__MODULE__.Ui{}}}

      {:error, _changeset} ->
        {:error, :malformed}
    end
  end

  def public_route?(%__MODULE__{routes: routes}, path),
    do: Enum.any?(routes, &(&1.public and covers?(&1.path, path)))

  defp covers?(route, path) do
    case String.split(route, "*") do
      [exact] -> path == exact
      [prefix, ""] -> String.starts_with?(path, prefix)
    end
  end

  defp route_changeset(route, attrs) do
    route
    |> cast(attrs, [:path, :public])
    |> validate_required([:path, :public])
    |> validate_format(:path, ~r{\A/[^*]*\*?\z})
  end

  defp model_changeset(model, attrs) do
    model
    |> cast(attrs, [:name, :output, :parameters])
    |> validate_required([:name, :output, :parameters])
  end
end
