defmodule Matara.Work.UseCases.ReturnUploads do
  @moduledoc false

  import Ecto.Query

  alias Ecto.Multi
  alias Matara.Access.Scope
  alias Matara.Files
  alias Matara.Files.Release
  alias Matara.Repo
  alias Matara.Work.Events.WorkItemCancelled
  alias Matara.Work.Events.WorkItemReturned
  alias Matara.Work.Policy
  alias Matara.Work.UseCases.ReturnUpload
  alias Matara.Work.UseCases.WorkOrders
  alias Matara.Work.Views
  alias Matara.Work.WorkOrder.WorkItem

  @limit 100

  def stage(%Scope{kind: :worker, subject_id: id} = scope, upload) do
    with {:ok, view} <- Repo.fetch(Views.WorkItem, id),
         :ok <- Bodyguard.permit(Matara.Work, :return, scope, view),
         {:ok, path} <- Files.upload_path(upload),
         :ok <- Files.validate_upload_size(path) do
      Files.with_deferred_upload(Scope.system(), path, fn {[prepared], _publish} = uploads ->
        lock_order(Repo, view.work_order_id)
        {order, _} = WorkOrders.rebuild(view.work_order_id)
        item = order.work_items[view.id]

        with true <- Policy.worker?(item, scope) || {:error, :forbidden},
             true <- item.attempt == view.attempt || {:error, :conflict},
             :ok <- WorkItem.check(item, :return) do
          record(view.work_order_id, item, prepared.metadata.sha256, uploads)
        end
      end)
    end
  end

  def stage(_scope, _upload), do: {:error, :forbidden}

  defp record(order_id, item, sha256, uploads) do
    staged = for_attempt(order_id, item.id, item.attempt)

    cond do
      Repo.exists?(where(staged, sha256: ^sha256)) ->
        {:ok, sha256}

      Repo.aggregate(staged, :count) >= @limit ->
        {:error, {:rule, "An Attempt can hold at most #{@limit} distinct return uploads."}}

      true ->
        with {:ok, [{_, file}]} <- Files.register_uploads(Scope.system(), uploads) do
          Repo.insert!(%ReturnUpload{
            work_order_id: order_id,
            work_item_id: item.id,
            attempt: item.attempt,
            sha256: sha256,
            file_id: file.id
          })

          {:ok, sha256}
        end
    end
  end

  def digests(order_id, item_id, attempt) do
    order_id
    |> for_attempt(item_id, attempt)
    |> where(status: :staged)
    |> select([upload], upload.sha256)
    |> Repo.all()
  end

  defp for_attempt(order_id, item_id, attempt),
    do: where(ReturnUpload, work_order_id: ^order_id, work_item_id: ^item_id, attempt: ^attempt)

  def record_close(multi, event) do
    multi =
      if Keyword.has_key?(Multi.to_list(multi), :lock_return_uploads),
        do: multi,
        else:
          Multi.run(multi, :lock_return_uploads, fn repo, _ ->
            {:ok, lock_order(repo, event.work_order_id)}
          end)

    close_uploads(multi, event)
  end

  defp close_uploads(multi, %WorkItemReturned{} = event) do
    digests =
      for attachment <- event.attachments, attachment.file_sha256, do: attachment.file_sha256

    staged =
      where(for_attempt(event.work_order_id, event.work_item_id, event.attempt), status: :staged)

    multi
    |> Multi.update_all(
      {:retain_return_uploads, event.work_item_id},
      where(staged, [upload], upload.sha256 in ^digests),
      set: [status: :retained]
    )
    |> discard(staged, event.work_item_id)
  end

  defp close_uploads(multi, %WorkItemCancelled{} = event) do
    staged =
      where(ReturnUpload,
        work_order_id: ^event.work_order_id,
        work_item_id: ^event.work_item_id,
        status: :staged
      )

    discard(multi, staged, event.work_item_id)
  end

  defp close_uploads(multi, _event), do: multi

  defp discard(multi, staged, id) do
    files = from upload in staged, select: %{id: upload.file_id, sha256: upload.sha256}

    Multi.run(multi, {:discard_return_uploads, id}, fn repo, _ ->
      case repo.delete_all(files) do
        {0, []} -> {:ok, nil}
        {_, refs} -> Oban.insert(Release.new(%{files: refs}))
      end
    end)
  end

  defp lock_order(repo, order_id) do
    repo.query!("SELECT pg_advisory_xact_lock(hashtextextended($1, 0))", [
      "return_uploads:#{order_id}"
    ])

    :locked
  end
end
