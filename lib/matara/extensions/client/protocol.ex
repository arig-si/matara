defmodule Matara.Extensions.Client.Protocol do
  @moduledoc "The messages of the Extension protocol."

  alias JSONRPC.Request
  alias Matara.Extensions.Announcement

  @version 1

  def initialize(id, identifier) do
    %Request{
      id: id,
      method: "initialize",
      params: %{protocolVersion: @version, extension: %{identifier: identifier}}
    }
  end

  def unsupported_version?(error), do: error.code == -32_000

  def announced(%{"protocolVersion" => @version} = result, identifier) do
    result =
      Map.merge(result, %{
        "depends_on" => Map.get(result, "dependsOn", []),
        "media_models" => Map.get(result, "mediaModels", false),
        "web_providers" => Map.get(result, "webProviders", false),
        "decision_providers" => Map.get(result, "decisionProviders", false)
      })

    Announcement.parse(result, identifier)
  end

  def announced(%{"protocolVersion" => version}, _identifier)
      when is_integer(version) and version != @version, do: {:error, :unsupported_version}

  def announced(_result, _identifier), do: {:error, :malformed}
end
