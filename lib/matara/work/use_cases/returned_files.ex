defmodule Matara.Work.UseCases.ReturnedFiles do
  @moduledoc false

  import Ecto.Query

  alias Matara.Access.Scope
  alias Matara.Files
  alias Matara.Floors
  alias Matara.Ids
  alias Matara.Repo
  alias Matara.Work.Policy
  alias Matara.Work.UseCases.ReturnUpload
  alias Matara.Work.UseCases.WorkOrders
  alias Matara.Work.Views
  alias Matara.Work.WorkOrder.WorkItem

  def root_files(scope, order_id, attempt) do
    with {:ok, order, root} <- recipient_root(scope, order_id),
         true <- WorkItem.current_return?(root) and root.attempt == attempt do
      deliveries = root |> deliveries() |> order_by(:position) |> Repo.all()
      files = backing_files(order, Enum.map(deliveries, & &1.file_sha256))

      for delivery <- deliveries, %{size: size} <- [files[delivery.file_sha256]] do
        %{label: delivery.label, size: size, attempt: attempt, position: delivery.position}
      end
    else
      _ -> []
    end
  end

  def fetch_root_file(scope, order_id, attempt, position) do
    with {:ok, order, root} <- recipient_root(scope, order_id),
         do: fetch_delivery(order, root, attempt, position)
  end

  defp recipient_root(%Scope{kind: :user, subject_id: user} = scope, order_id) do
    with {:ok, id} <- Ids.parse_work_order_id(order_id),
         {:ok, %{submitted_by_user_id: ^user}} <-
           WorkOrders.authorize_work_order(scope, :list_work_items, id),
         {%{submitted_by_user_id: ^user} = order, _} <- WorkOrders.rebuild(id),
         %WorkItem{} = root <- order.work_items[order.root_work_item_id] do
      {:ok, order, root}
    else
      _ -> {:error, :not_found}
    end
  end

  defp recipient_root(_scope, _id), do: {:error, :not_found}

  def fetch_child_file(%Scope{kind: :worker} = scope, child_id, attempt, position) do
    with {:ok, id} <- Ids.parse_work_item_id(child_id),
         {:ok, view} <- Repo.fetch(Views.WorkItem, id),
         {order, _} <- WorkOrders.rebuild(view.work_order_id),
         %WorkItem{} = child <- order.work_items[id],
         true <- Policy.worker?(order.work_items[child.parent_id], scope) do
      fetch_delivery(order, child, attempt, position)
    else
      _ -> {:error, :not_found}
    end
  end

  def fetch_child_file(_scope, _id, _attempt, _position), do: {:error, :not_found}

  def child_returns(%Scope{kind: :worker} = scope, parent, entries) do
    if Enum.any?(entries, &(&1.kind == :returned)) do
      {order, _} = WorkOrders.rebuild(parent.work_order_id)

      if Policy.worker?(order.work_items[parent.id], scope) do
        Map.new(entries, &{&1.position, child_return(order, parent.id, &1)})
      else
        %{}
      end
    else
      %{}
    end
  end

  def child_returns(_scope, _parent, _entries), do: %{}

  defp child_return(order, parent_id, %{kind: :returned, detail: detail}) do
    with {:ok, id} <- Ids.parse_work_item_id(detail["work_item_id"]),
         %WorkItem{parent_id: ^parent_id, attempt: attempt} = child <- order.work_items[id],
         true <- WorkItem.current_return?(child) and attempt == detail["attempt"] do
      child |> deliveries() |> order_by(:position) |> Repo.all()
    else
      _ -> []
    end
  end

  defp child_return(_order, _parent, _entry), do: []

  defp fetch_delivery(order, item, attempt, position) do
    with true <- WorkItem.current_return?(item) and item.attempt == attempt,
         %{} = delivery <- Repo.one(where(deliveries(item), position: ^position)),
         %{} = file <- backing_files(order, [delivery.file_sha256])[delivery.file_sha256] do
      {:ok, delivery.label, file}
    else
      _ -> {:error, :not_found}
    end
  end

  defp deliveries(item) do
    from attachment in Views.WorkItemAttachment,
      where: attachment.work_item_id == ^item.id and attachment.attempt == ^item.attempt,
      where: attachment.kind == "returned" and not attachment.bundle,
      where: attachment.file_sha256 in ^item.returned_file_sha256s
  end

  defp backing_files(_order, []), do: %{}

  defp backing_files(order, digests) do
    file_ids =
      Repo.all(
        from upload in ReturnUpload,
          where:
            upload.work_order_id == ^order.id and upload.sha256 in ^digests and
              upload.status == :retained,
          distinct: upload.sha256,
          order_by: upload.file_id,
          select: upload.file_id
      )

    {:ok, stored} = Files.get_files(Scope.system(), file_ids)
    stored = Map.new(stored, fn {_id, file} -> {file.sha256, file} end)
    missing = Enum.reject(digests, &Map.has_key?(stored, &1))
    Map.merge(stored, Floors.file_metadata_by_digest(order.floor_id, missing))
  end
end
