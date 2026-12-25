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

    embeds_many :routes, Route, primary_key: false do
      field :path, :string
      field :public, :boolean, default: false
      field :methods, {:array, :string}, default: ["GET"]
    end
  end

  def parse(result, identifier) do
    {depends_on, result} = Map.pop(result, "dependsOn", [])

    %__MODULE__{identifier: identifier}
    |> cast(Map.put(result, "depends_on", depends_on), [:hooks, :events, :depends_on, :title])
    |> cast_embed(:ui, with: &cast(&1, &2, [:settings]))
    |> cast_embed(:routes, with: &route_changeset/2)
    |> validate_required([:hooks, :events, :depends_on])
    |> apply_action(:initialize)
    |> case do
      {:ok, said} ->
        {:ok, %{said | title: said.title || identifier, ui: said.ui || %__MODULE__.Ui{}}}

      {:error, _changeset} ->
        {:error, :malformed}
    end
  end

  def route(%__MODULE__{routes: routes}, path),
    do: Enum.find(routes, %__MODULE__.Route{}, &covers?(&1.path, path))

  defp covers?(route, path) do
    case String.split(route, "*") do
      [exact] -> path == exact
      [prefix, ""] -> String.starts_with?(path, prefix)
    end
  end

  defp route_changeset(route, attrs) do
    route
    |> cast(attrs, [:path, :public, :methods])
    |> validate_required([:path, :public])
    |> validate_subset(:methods, ["GET", "POST"])
    |> validate_format(:path, ~r{\A/[^*]*\*?\z})
  end
end
