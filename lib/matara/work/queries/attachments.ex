defmodule Matara.Work.Queries.Attachments do
  @moduledoc false

  import Ecto.Query

  alias Matara.Access.Scope
  alias Matara.Repo
  alias Matara.Work.Views
  alias Matara.Work.Worker

  @doc """
  Selects `1` for the File named `:file` when it is attached to a Work Item of
  its Floor that the scope can read through: any Work Item for a user, its
  the Work Items it is the Worker of for anyone else.
  """
  def all, do: from(attachment in Views.WorkItemAttachment)

  def attached_files(scope) do
    from attachment in visible(scope),
      join: work_order in Views.WorkOrder,
      on: work_order.id == attachment.work_order_id,
      where: attachment.file_sha256 == parent_as(:file).sha256,
      where: work_order.floor_id == parent_as(:file).floor_id,
      select: 1
  end

  def input_attached?(work_item_id, sha256) do
    Views.WorkItemAttachment
    |> where([a], a.work_item_id == ^work_item_id and a.kind == "input")
    |> where([a], a.file_sha256 == ^sha256)
    |> Repo.exists?()
  end

  defp visible(%Scope{kind: :user}), do: Views.WorkItemAttachment

  defp visible(scope) do
    from attachment in Views.WorkItemAttachment,
      where: attachment.work_item_id in subquery(Worker.work_item_ids(scope))
  end
end
