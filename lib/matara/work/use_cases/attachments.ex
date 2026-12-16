defmodule Matara.Work.UseCases.Attachments do
  @moduledoc false

  import Ecto.Query

  alias Matara.Environment
  alias Matara.EventStore
  alias Matara.Floors
  alias Matara.Repo
  alias Matara.Work
  alias Matara.Work.AttachmentInput
  alias Matara.Work.Events.Attachment
  alias Matara.Work.Projections
  alias Matara.Work.Queries
  alias Matara.Work.Views

  def get_input_file(scope, work_item_id, sha256) when is_binary(sha256) do
    sha256 = String.downcase(sha256)

    with {:ok, item} <- Queries.WorkItems.find_item(work_item_id),
         :ok <- Bodyguard.permit(Work, :read_input, scope, item),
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

  def await_attachments(work_order_id, version) do
    projection = Projections.Attachments.projection()

    case EventStore.await_subscriber(projection, to_string(work_order_id), version) do
      {:error, :subscriber_not_running} = error ->
        if Environment.sandbox?() or Environment.iex?(), do: :ok, else: error

      result ->
        result
    end
  end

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
end
