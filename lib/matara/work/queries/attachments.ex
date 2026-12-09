defmodule Matara.Work.Queries.Attachments do
  @moduledoc """
  Queries of the attachments of Work Items.

  A person reads every File attached to a Work Item of its Floor; a runner,
  the Files attached to its own Work Item.
  """

  import Ecto.Query

  alias Matara.Access.Scope
  alias Matara.Repo
  alias Matara.Work.{Ids, Views}

  @doc """
  Selects `1` for the File named `:file` when it is attached to a Work Item of
  its Floor that the scope can read through: any Work Item for a person, its
  own Work Item for a runner.
  """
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

  defp visible(%Scope{kind: :person}), do: Views.WorkItemAttachment

  defp visible(%Scope{kind: :runner, subject_id: item_id}) do
    case Ids.parse_work_item_id(item_id) do
      {:ok, id} ->
        from attachment in Views.WorkItemAttachment, where: attachment.work_item_id == ^id

      :error ->
        none()
    end
  end

  defp visible(_scope), do: none()

  defp none, do: from(attachment in Views.WorkItemAttachment, where: false)
end
