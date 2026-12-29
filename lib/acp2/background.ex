defmodule ACP2.Background do
  @moduledoc false
  use Ecto.Schema

  import Ecto.Changeset

  alias ACP2.BackgroundWork

  @primary_key false
  embedded_schema do
    embeds_many :work, BackgroundWork
  end

  def changeset(background, attrs) do
    background
    |> cast(attrs, [])
    |> cast_embed(:work)
  end
end
