defmodule ACP2.PromptResponse do
  @moduledoc false
  use Ecto.Schema

  import Ecto.Changeset

  alias ACP2.Wire

  @primary_key false
  embedded_schema do
    field :message_id, :string
  end

  def parse(wire) do
    %__MODULE__{}
    |> Wire.cast(wire, [:message_id])
    |> validate_required([:message_id])
    |> apply_action(:parse)
  end
end
