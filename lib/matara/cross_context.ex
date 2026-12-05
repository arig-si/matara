defmodule Matara.CrossContext do
  alias Matara.{Accounts, Floors, Repo, Revisions, Work}
  alias Matara.Access.{AccessToken, Scope, Tokens}
  alias Matara.CrossContext.OrdersScreen
  alias Matara.Work.{Approvals, RunnerTokens}

  import Matara.Floors, only: [floor_projection: 2]

  def list_floors(scope, page) do
    with {:ok, page} <- Floors.list_floors(scope, page, Revisions.visible_floor_ids(scope)) do
      {:ok, %{page | data: add_revisions(scope, page.data)}}
    end
  end

  defp add_revisions(scope, floors) do
    numbers = floors |> Enum.map(& &1.default_revision_id) |> Revisions.revision_numbers()

    floors
    |> Enum.map(&Map.put(&1, :default_revision_number, numbers[&1.default_revision_id]))
    |> add_visible_revisions(scope)
  end

  defp add_visible_revisions(floors, %Scope{kind: :runner} = scope) do
    visible = Revisions.visible_revision_ids(scope, Enum.map(floors, & &1.id))

    Enum.map(floors, fn floor ->
      floor |> Map.put(:revision_id, visible[floor.id]) |> drop_hidden_default()
    end)
  end

  defp add_visible_revisions(floors, _scope), do: floors

  defp drop_hidden_default(%{default_revision_id: default, revision_id: visible} = floor)
       when default != visible,
       do: Map.drop(floor, [:default_revision_id, :default_revision_number])

  defp drop_hidden_default(floor), do: floor

  def create_floor(scope, attrs) do
    transact_change(fn ->
      with {:ok, floor} <- Floors.create_floor(scope, attrs),
           {:ok, revision} <- Revisions.create_first_revision(scope, floor),
           {:ok, floor} <- Floors.set_default_revision(scope, floor, revision.id) do
        {:ok, floor_projection(floor, revision.number)}
      end
    end)
  end

  def rename_floor(scope, id, attrs) do
    transact_change(fn ->
      with {:ok, floor} <- Floors.rename_floor(scope, id, attrs),
           {:ok, revision} <- Revisions.fetch_floor_revision(floor.id, floor.default_revision_id),
           :ok <- check_default_selection(attrs, revision) do
        {:ok, floor_projection(floor, revision.number)}
      end
    end)
  end

  defp check_default_selection(attrs, revision) do
    if Map.has_key?(attrs, "default_revision_id") or Map.has_key?(attrs, :default_revision_id) do
      with {:ok, _station_id} <- Revisions.find_top_root_station_id(revision.id), do: :ok
    else
      :ok
    end
  end

  def delete_floor(scope, id) do
    transact_change(fn ->
      with {:ok, floor} <- Floors.mark_floor_deleted(scope, id),
           {:ok, revision} <- Revisions.fetch_floor_revision(floor.id, floor.default_revision_id) do
        if Work.floor_has_orders?(floor.id),
          do: {:error, :conflict},
          else: {:ok, floor_projection(floor, revision.number)}
      end
    end)
  end

  def hard_delete_floor(scope, id) do
    with {:ok, _floor} <- Floors.fetch_deleted_floor(scope, id),
         :ok <- Revisions.delete_floor_skills(scope, id) do
      Floors.hard_delete_floor(scope, id)
    end
  end

  def list_floor_files(scope, floor_id, page) do
    with {:ok, _floor} <- Revisions.fetch_visible_floor(scope, floor_id),
         do: Floors.list_files(scope, floor_id, page, Work.attached_files(scope))
  end

  def get_floor_file(scope, floor_id, sha256) do
    with {:ok, _floor} <- Revisions.fetch_visible_floor(scope, floor_id),
         do: Floors.get_file(scope, floor_id, sha256, Work.attached_files(scope))
  end

  defdelegate list_screen_orders(scope, limit), to: OrdersScreen

  def get_order(scope, order_id) do
    with {:ok, order} <- Work.get_order(scope, order_id),
         do: {:ok, Map.merge(order, %{approval_waiting: Approvals.order_waiting?(order.id)})}
  end

  def list_items(scope, order_id, page) do
    with {:ok, page} <- Work.list_items(scope, order_id, page) do
      waiting = page.data |> Enum.map(& &1.id) |> Approvals.waiting_item_ids()
      {:ok, %{page | data: Enum.map(page.data, &add_approval_waiting(&1, waiting))}}
    end
  end

  def get_item(scope, item_id) do
    with {:ok, item} <- Work.get_item(scope, item_id),
         do: {:ok, add_approval_waiting(item, Approvals.waiting_item_ids([item.id]))}
  end

  defp add_approval_waiting(item, waiting),
    do: Map.merge(item, %{approval_waiting: MapSet.member?(waiting, item.id)})

  def authenticate_token(raw) do
    case Tokens.get_by_raw(raw) do
      %AccessToken{kind: :runner} = token -> RunnerTokens.authenticate(token)
      token -> Accounts.authenticate_token(token)
    end
  end

  def refresh_scope(%Scope{kind: :runner} = scope), do: RunnerTokens.refresh_scope(scope)
  def refresh_scope(scope), do: Accounts.refresh_scope(scope)

  def revoke_token(scope, id) do
    case Tokens.get(id) do
      %AccessToken{kind: :runner} = token -> RunnerTokens.revoke(scope, token)
      _ -> Accounts.revoke_token(scope, id)
    end
  end

  defp transact_change(fun) do
    result = Repo.transact(fun)
    if match?({:ok, _}, result), do: Floors.notify_change()
    result
  end
end
