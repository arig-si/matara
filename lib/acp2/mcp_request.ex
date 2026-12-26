defmodule ACP2.McpRequest do
  @moduledoc false
  use Ecto.Schema

  import Ecto.Changeset

  alias ACP2.Wire

  @primary_key false
  embedded_schema do
    field :id, ACP2.JsonValue
    field :server_id, :string
    field :request_id, :string
    field :method, :string
    field :params, :map, default: %{}
    field :session_id, :string
  end

  def parse(id, wire) do
    %__MODULE__{id: id}
    |> Wire.cast(wire, [:server_id, :request_id, :method, :params, :session_id])
    |> validate_required([:server_id, :request_id, :method])
    |> apply_action(:parse)
  end
end
