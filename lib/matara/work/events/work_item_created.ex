defmodule Matara.Work.Events.WorkItemCreated do
  use Ecto.Schema

  @primary_key false
  embedded_schema do
    field :work_item_id, TypeID, prefix: "wi"
    field :work_order_id, TypeID, prefix: "wo"
    field :station_id, Ecto.UUID
    field :title, :string
    field :request, :string
    field :acceptance, :string
    field :profile, :string
    field :budget_nano, :integer
  end
end
