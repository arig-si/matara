defmodule ACP2.StateUpdate do
  @moduledoc false
  use Ecto.Schema

  import Ecto.Changeset

  alias ACP2.Background
  alias ACP2.Error
  alias ACP2.OpenEnum

  @primary_key false
  embedded_schema do
    field :state, OpenEnum, values: [:running, :idle, :requires_action, :unknown]

    field :stop_reason, OpenEnum,
      values: [:end_turn, :max_tokens, :max_turn_requests, :refusal, :cancelled, :error]

    embeds_one :background, Background
    embeds_one :error, Error
  end

  def changeset(update, attrs) do
    update
    |> cast(attrs, [:state, :stop_reason])
    |> validate_required([:state])
    |> cast_embed(:error)
    |> put_background(attrs)
  end

  defp put_background(changeset, %{"background" => work}) when is_list(work) do
    case %Background{} |> Background.changeset(%{"work" => work}) |> apply_action(:parse) do
      {:ok, background} -> put_embed(changeset, :background, background)
      {:error, _unreadable} -> changeset
    end
  end

  defp put_background(changeset, _not_reported), do: changeset
end
