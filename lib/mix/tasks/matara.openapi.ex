if Code.ensure_loaded?(YAML) do
  defmodule Mix.Tasks.Matara.Openapi do
    @shortdoc "Writes the OpenAPI document to docs/"

    @moduledoc """
    Writes the OpenAPI document of `MataraWeb.Rest.ApiSpec`, the user API, to `docs/openapi.yaml`:

        mix matara.openapi
        mix matara.openapi --check

    The top-level keys keep the order OpenAPI documents usually have; every other mapping is
    sorted by key, so the file changes only where the API does.

    With `--check` nothing is written: the task fails when the file differs from what it would
    write.
    """

    use Mix.Task

    alias OpenApiSpex.OpenApi
    alias YAML.AST.Document
    alias YAML.AST.List
    alias YAML.AST.Mapping
    alias YAML.AST.Scalar

    @path "docs/openapi.yaml"
    @top_level ~w(openapi info servers security tags paths components externalDocs)

    @impl Mix.Task
    def run(args) do
      Mix.Task.run("app.config", ["--preload-modules"])

      yaml =
        MataraWeb.Rest.ApiSpec.spec()
        |> OpenApi.to_map()
        |> document()
        |> YAML.encode!()

      cond do
        "--check" not in args -> File.write!(@path, yaml)
        File.read(@path) == {:ok, yaml} -> :ok
        true -> Mix.raise("#{@path} is out of date, run `mix matara.openapi`")
      end
    end

    defp document(spec), do: %Document{root: mapping(spec, &top_level_order/1)}

    defp mapping(map, order \\ & &1) do
      pairs =
        map
        |> Enum.sort_by(fn {key, _value} -> order.(key) end)
        |> Enum.map(fn {key, value} -> {%Scalar{value: key}, yaml_node(value)} end)

      %Mapping{pairs: pairs}
    end

    defp yaml_node(map) when is_map(map), do: mapping(map)
    defp yaml_node(list) when is_list(list), do: %List{items: Enum.map(list, &yaml_node/1)}
    defp yaml_node(value), do: %Scalar{value: value}

    defp top_level_order(key),
      do: {Enum.find_index(@top_level, &(&1 == key)) || length(@top_level), key}
  end
end
