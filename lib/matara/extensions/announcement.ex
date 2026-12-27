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
    field :media_models, :boolean, default: false
    field :web_providers, :boolean, default: false
    field :decision_providers, :boolean, default: false
    field :tools, :boolean, default: false

    embeds_one :ui, Ui, primary_key: false do
      field :settings, :string
    end

    embeds_many :routes, Route, primary_key: false do
      field :path, :string
      field :public, :boolean, default: false
    end
  end

  def parse(result, identifier) do
    {depends_on, result} = Map.pop(result, "dependsOn", [])
    {media_models, result} = Map.pop(result, "mediaModels", false)
    {web_providers, result} = Map.pop(result, "webProviders", false)
    {decision_providers, result} = Map.pop(result, "decisionProviders", false)

    result =
      Map.merge(result, %{
        "depends_on" => depends_on,
        "media_models" => media_models,
        "web_providers" => web_providers,
        "decision_providers" => decision_providers
      })

    %__MODULE__{identifier: identifier}
    |> cast(result, [
      :hooks,
      :events,
      :depends_on,
      :media_models,
      :web_providers,
      :decision_providers,
      :tools
    ])
    |> cast_embed(:ui, with: &cast(&1, &2, [:settings]))
    |> cast_embed(:routes, with: &route_changeset/2)
    |> validate_required([
      :hooks,
      :events,
      :depends_on,
      :media_models,
      :web_providers,
      :decision_providers,
      :tools
    ])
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
end
