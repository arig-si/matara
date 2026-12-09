defmodule Matara.Work.UseCases.Attachments do
  @moduledoc """
  The attachments of Work Items, with the rules of `Matara.Work.AttachmentInput`
  for what may be attached, and the input Files a runner reads.

  A member attaches any File of the Floor when submitting a Work Order. A
  runner attaches what it can read through its Work Item: the Files attached to
  it and the Files it returned. The Work Order aggregate decides that rule, so
  `references/1` only checks the shape of a runner's entries.

  The supplier of a Work Item reads its input Files.
  """

  import Ecto.Query

  alias Matara.{Floors, Repo}
  alias Matara.Work.{AttachmentInput, Queries, UseCases, Views}
  alias Matara.Work.Events.Attachment

  def get_input_file(scope, work_item_id, sha256) when is_binary(sha256) do
    sha256 = String.downcase(sha256)

    with {:ok, item} <- Queries.WorkItems.find_runner_item(work_item_id),
         :ok <- authorize(scope, :read_input, item),
         true <- Queries.Attachments.input_attached?(item.id, sha256) || {:error, :not_found} do
      Floors.get_file(
        scope,
        floor_id(item.work_order_id),
        sha256,
        Queries.Attachments.attached_files(scope)
      )
    end
  end

  def get_input_file(_scope, _work_item_id, _sha256), do: {:error, :not_found}

  def references(entries) do
    with :ok <- AttachmentInput.validate_input(entries),
         do: {:ok, Enum.map(entries, &reference/1)}
  end

  def floor_references(floor_id, entries) do
    with {:ok, attachments} <-
           AttachmentInput.validate(entries, &Floors.file_exists?(floor_id, &1)),
         do: {:ok, Enum.map(attachments, &reference/1)}
  end

  defp floor_id(work_order_id),
    do: Repo.one!(from o in Views.WorkOrder, where: o.id == ^work_order_id, select: o.floor_id)

  defp reference(entry),
    do: %Attachment{label: entry["label"], url: entry["url"], file_sha256: entry["file_sha256"]}

  defp authorize(scope, :read_input, item) do
    if UseCases.WorkItems.supplier?(item, scope),
      do: :ok,
      else:
        {:error,
         {:forbidden, "Only the supplier of Work Item #{item.id} can read the input Files of it."}}
  end
end
