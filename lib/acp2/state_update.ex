defmodule ACP2.StateUpdate do
  @moduledoc false
  use Ecto.Schema

  import ACP2.LenientEmbed
  import Ecto.Changeset

  alias ACP2.Error
  alias ACP2.OpenEnum

  @primary_key false
  embedded_schema do
    field :state, OpenEnum, values: [:running, :idle, :requires_action, :unknown]

    field :stop_reason, OpenEnum,
      values: [:end_turn, :max_tokens, :max_turn_requests, :refusal, :cancelled, :error]

    embeds_one :error, Error
  end

  def changeset(update, attrs) do
    update
    |> cast(attrs, [:state, :stop_reason])
    |> validate_required([:state])
    |> cast_valid_embed(:error)
  end
end
