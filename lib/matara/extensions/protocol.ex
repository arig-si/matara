defmodule Matara.Extensions.Protocol do
  @moduledoc "The messages of the Extension protocol."

  @version 1

  def version, do: @version

  def initialize_params(identifier),
    do: %{protocolVersion: @version, extension: %{identifier: identifier}}

  def announced(%{"protocolVersion" => @version, "hooks" => hooks} = result) do
    events = Map.get(result, "events", [])
    depends_on = Map.get(result, "dependsOn", [])
    title = Map.get(result, "title")
    ui = Map.get(result, "ui", %{})

    if Enum.all?([hooks, events, depends_on], &names?/1) and optional_string?(title) and
         is_map(ui) and optional_string?(ui["settings"]) do
      {:ok,
       %{
         hooks: hooks,
         events: events,
         depends_on: depends_on,
         title: title,
         settings_path: ui["settings"]
       }}
    else
      {:error, :malformed}
    end
  end

  def announced(%{"protocolVersion" => version}) when is_integer(version) and version != @version,
    do: {:error, :unsupported_version}

  def announced(_result), do: {:error, :malformed}

  defp optional_string?(value), do: is_nil(value) or is_binary(value)

  defp names?(names), do: is_list(names) and Enum.all?(names, &is_binary/1)
end
