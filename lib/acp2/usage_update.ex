defmodule ACP2.UsageUpdate do
  @moduledoc false
  use Ecto.Schema

  import Ecto.Changeset

  alias ACP2.Cost

  @primary_key false
  embedded_schema do
    embeds_one :cost, Cost
  end

  def changeset(update, attrs) do
    update
    |> cast(attrs, [])
    |> cast_embed(:cost)
  end
end
