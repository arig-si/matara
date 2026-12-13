defmodule MataraWeb.Rest.ApiSpec do
  @moduledoc false
  @behaviour OpenApiSpex.OpenApi

  alias MataraWeb.Rest.Schemas
  alias OpenApiSpex.Components
  alias OpenApiSpex.Info
  alias OpenApiSpex.OpenApi
  alias OpenApiSpex.Paths
  alias OpenApiSpex.Reference
  alias OpenApiSpex.SecurityScheme

  @impl true
  def spec, do: build("Matara REST API", "/rest/v1/")

  def build(title, prefix) do
    paths =
      MataraWeb.Router.__routes__()
      |> Enum.filter(&String.starts_with?(&1.path, prefix))
      |> Paths.from_routes()

    %OpenApi{
      info: %Info{title: title, version: "1.0.0"},
      paths: paths,
      components: %Components{
        schemas: used_schemas(paths, Schemas.components(), %{}),
        securitySchemes: %{"bearer" => %SecurityScheme{type: "http", scheme: "bearer"}}
      },
      security: [%{"bearer" => []}]
    }
  end

  defp used_schemas(%Reference{"$ref": "#/components/schemas/" <> name}, all, used) do
    if Map.has_key?(used, name) do
      used
    else
      schema = Map.fetch!(all, name)
      used_schemas(schema, all, Map.put(used, name, schema))
    end
  end

  defp used_schemas(%_{} = struct, all, used),
    do: used_schemas(Map.from_struct(struct), all, used)

  defp used_schemas(map, all, used) when is_map(map), do: used_schemas(Map.values(map), all, used)

  defp used_schemas(list, all, used) when is_list(list),
    do: Enum.reduce(list, used, &used_schemas(&1, all, &2))

  defp used_schemas(_value, _all, used), do: used
end
