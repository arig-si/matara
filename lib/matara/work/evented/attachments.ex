defmodule Matara.Work.Evented.Attachments do
  @moduledoc """
  The attachments of Work Items on the event-sourced side, with the rules of
  `Matara.Work.Attachments` for what may be attached.

  A member attaches any File of the Floor when submitting a Work Order. A
  runner attaches what it can read through its Work Item: the Files attached to
  it and the Files it returned. The Work Order aggregate decides that rule, so
  `references/1` only checks the shape of a runner's entries.
  """

  import Ecto.Query

  alias Matara.Access.Scope
  alias Matara.{Floors, Repo}
  alias Matara.Work.{Attachments, Ids, Views}
  alias Matara.Work.Events.Attachment

  def references(entries) do
    with :ok <- Attachments.validate_input(entries), do: {:ok, Enum.map(entries, &reference/1)}
  end

  def floor_references(scope, floor_id, entries) do
    with {:ok, attachments} <-
           Attachments.validate(entries, &file_attachable?(scope, floor_id, &1)),
         do: {:ok, Enum.map(attachments, &reference/1)}
  end

  def file_attachable?(%Scope{kind: :runner} = scope, floor_id, sha256),
    do: Floors.file_readable?(scope, floor_id, sha256, attached_files(scope))

  def file_attachable?(_scope, floor_id, sha256), do: Floors.file_exists?(floor_id, sha256)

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

  defp reference(entry),
    do: %Attachment{label: entry["label"], url: entry["url"], file_sha256: entry["file_sha256"]}
end
