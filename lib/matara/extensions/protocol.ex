defmodule Matara.Extensions.Protocol do
  @moduledoc "The messages of the Extension protocol."

  alias Matara.Extensions.Announcement

  @version 1

  def version, do: @version

  def initialize_params(identifier),
    do: %{protocolVersion: @version, extension: %{identifier: identifier}}

  def announced(%{"protocolVersion" => @version} = result, identifier),
    do: Announcement.parse(result, identifier)

  def announced(%{"protocolVersion" => version}, _identifier)
      when is_integer(version) and version != @version, do: {:error, :unsupported_version}

  def announced(_result, _identifier), do: {:error, :malformed}
end
