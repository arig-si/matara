defmodule Matara.Extensions.Protocol do
  @moduledoc "The messages of the Extension protocol."

  @version 1

  def version, do: @version

  def initialize_params(identifier),
    do: %{protocolVersion: @version, extension: %{identifier: identifier}}

  def announced(%{"protocolVersion" => @version, "hooks" => hooks} = result) do
    events = Map.get(result, "events", [])
    depends_on = Map.get(result, "dependsOn", [])

    if Enum.all?([hooks, events, depends_on], &names?/1),
      do: {:ok, %{hooks: hooks, events: events, depends_on: depends_on}},
      else: {:error, :malformed}
  end

  def announced(%{"protocolVersion" => version}) when is_integer(version) and version != @version,
    do: {:error, :unsupported_version}

  def announced(_result), do: {:error, :malformed}

  defp names?(names), do: is_list(names) and Enum.all?(names, &is_binary/1)
end
