defmodule Matara.Extensions.Timer do
  @moduledoc "When an Extension asked to be called, and what it wants given back."

  @max_payload_bytes 16_384

  @enforce_keys [:at, :due_at, :payload]
  defstruct @enforce_keys

  def new(%{"at" => at, "payload" => payload}) when is_binary(at) and is_map(payload) do
    with {:ok, due_at, 0} <- DateTime.from_iso8601(at),
         encoded when byte_size(encoded) <= @max_payload_bytes <- JSON.encode!(payload) do
      {:ok, %__MODULE__{at: at, due_at: due_at, payload: encoded}}
    else
      _invalid -> :error
    end
  end

  def new(_params), do: :error
end
