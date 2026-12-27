defmodule ACP2.PermissionOption do
  @moduledoc false
  use Ecto.Schema

  import Ecto.Changeset

  alias ACP2.OpenEnum

  @primary_key false
  embedded_schema do
    field :option_id, :string
    field :name, :string
    field :kind, OpenEnum, values: [:allow_once, :allow_always, :reject_once, :reject_always]
  end

  def changeset(option, attrs) do
    option
    |> cast(attrs, [:option_id, :name, :kind])
    |> validate_required([:option_id, :name, :kind])
  end
end
