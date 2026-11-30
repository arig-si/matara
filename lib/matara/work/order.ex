defmodule Matara.Work.Order do
  @moduledoc false
  use Matara.Schema
  import Ecto.Changeset

  schema "work_orders" do
    field :revision_id, :binary_id
    field :submitted_by_user_id, :binary_id
    field :customer_id, :binary_id
    field :due_on, :date
    field :root_item_id, :binary_id
  end

  def owner_changeset(order, attrs) do
    order
    |> cast(attrs, [:customer_id, :due_on], empty_values: [])
    |> foreign_key_constraint(:customer_id, message: "must identify an existing person")
  end
end
