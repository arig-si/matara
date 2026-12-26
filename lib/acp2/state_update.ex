defmodule ACP2.StateUpdate do
  @moduledoc false
  use Ecto.Schema

  import Ecto.Changeset

  alias ACP2.Error
  alias ACP2.OpenEnum
  alias ACP2.Wire

  @primary_key false
  embedded_schema do
    field :state, OpenEnum, values: [:running, :idle, :requires_action, :unknown]

    field :stop_reason, OpenEnum,
      values: [:end_turn, :max_tokens, :max_turn_requests, :refusal, :cancelled, :error]

    embeds_one :error, Error
  end

  def parse(wire) do
    %__MODULE__{}
    |> Wire.cast(wire, [:state, :stop_reason])
    |> validate_required([:state])
    |> put_error(wire)
    |> apply_action(:parse)
  end

  defp put_error(changeset, wire) do
    with :error <- get_field(changeset, :stop_reason),
         {:ok, error} <- Error.parse(wire["error"]) do
      put_embed(changeset, :error, error)
    else
      _no_error -> changeset
    end
  end
end
