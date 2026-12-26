defmodule ACP2.UsageUpdate do
  @moduledoc false
  use Ecto.Schema

  alias ACP2.Cost

  @primary_key false
  embedded_schema do
    embeds_one :cost, Cost
  end

  def parse(wire) do
    case Cost.parse(wire["cost"]) do
      {:ok, cost} -> {:ok, %__MODULE__{cost: cost}}
      {:error, _changeset} -> {:ok, %__MODULE__{}}
    end
  end
end
