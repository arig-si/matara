defmodule Matara.Work.Rejection do
  @moduledoc false
  use Matara.Schema

  schema "work_rejections" do
    field :item_id, :binary_id
    field :attempt, :integer
    field :reason, :string
    field :person_id, :binary_id
    field :station_id, :binary_id
  end
end
