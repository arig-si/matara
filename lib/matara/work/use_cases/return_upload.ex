defmodule Matara.Work.UseCases.ReturnUpload do
  @moduledoc false

  use Matara.Schema, :view

  @primary_key false
  schema "work_return_uploads" do
    field :work_order_id, TypeID, prefix: Ids.work_order_prefix(), type: :uuid, primary_key: true
    field :work_item_id, TypeID, prefix: Ids.work_item_prefix(), type: :uuid, primary_key: true
    field :attempt, :integer, primary_key: true
    field :sha256, :string, primary_key: true
    field :file_id, Ecto.UUID
    field :status, Ecto.Enum, values: [:staged, :retained], default: :staged
  end
end
