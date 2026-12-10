defmodule Matara.CrossContext do
  alias Matara.{Accounts, Floors, Repo, Repositories, Revisions}
  alias Matara.Access.{AccessToken, Principal, Scope, Tokens}
  alias Matara.Work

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

  def list_floor_rows(scope, limit) do
    with {:ok, %{data: floors, more?: more?}} <- Floors.list_floors_by_name(scope, limit),
         floor_ids = Enum.map(floors, & &1.id),
         {:ok, stats} <- Work.floor_work_order_stats(scope, floor_ids) do
      default_ids = default_revision_ids(floors)
      revision_counts = Revisions.revision_counts(floor_ids)
      numbers = Revisions.revision_numbers(default_ids)
      stations = Revisions.station_counts(default_ids)
      no_stats = %{open: 0, needs_you: 0, last_submitted_at: nil}

      rows =
        for floor <- floors do
          floor
          |> Map.merge(Map.get(stats, floor.id, no_stats))
          |> Map.merge(%{
            default_revision_number: numbers[floor.default_revision_id],
            revision_count: Map.get(revision_counts, floor.id, 0),
            station_count: Map.get(stations, floor.default_revision_id, 0)
          })
        end

      {:ok, %{data: rows, more?: more?}}
    end
  end

  def get_floor(scope, id) do
    with {:ok, floor} <- Floors.get_floor(scope, id) do
      numbers = Revisions.revision_numbers(default_revision_ids([floor]))
      {:ok, Map.put(floor, :default_revision_number, numbers[floor.default_revision_id])}
    end
  end

  def get_floor_overview(scope, id) do
    with {:ok, floor} <- get_floor(scope, id),
         {:ok, stats} <- Work.floor_work_order_stats(scope, [floor.id]) do
      default_ids = default_revision_ids([floor])

      {:ok,
       Map.merge(floor, %{
         open: get_in(stats, [floor.id, :open]) || 0,
         needs_you: get_in(stats, [floor.id, :needs_you]) || 0,
         revision_count: Map.get(Revisions.revision_counts([floor.id]), floor.id, 0),
         station_count:
           Map.get(Revisions.station_counts(default_ids), floor.default_revision_id, 0)
       })}
    end
  end

  defp default_revision_ids(floors),
    do: for(%{default_revision_id: id} when not is_nil(id) <- floors, do: id)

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
        if Work.floor_has_work_orders?(floor.id),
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

  def create_repository(scope, work_item_id, attrs) do
    with {:ok, work_order} <- Work.authorize_repository_creation(scope, work_item_id),
         {:ok, repository} <-
           Repositories.create_repository(
             work_order,
             attrs,
             &Work.record_repository_created(work_order, &1)
           ) do
      Work.notify_repository_created(work_order)
      {:ok, repository}
    end
  end

  def list_repositories(scope, work_order_id, page) do
    with {:ok, work_order} <-
           Work.authorize_repository_access(scope, :list_repositories, work_order_id),
         do: Repositories.list_repositories(work_order.work_order_id, page)
  end

  def access_repository(scope, work_order_id, name, service) do
    action = if service == "upload-pack", do: :fetch_repository, else: :push_repository

    with {:ok, work_order} <- Work.authorize_repository_access(scope, action, work_order_id),
         do: Repositories.fetch_repository(work_order.work_order_id, name)
  end

  defdelegate list_screen_orders(scope, limit), to: Work, as: :list_screen_work_orders

  def get_order(scope, order_id) do
    with {:ok, order} <- Work.get_work_order(scope, order_id),
         do: {:ok, {order, Work.work_order_approval_waiting?(order.id)}}
  end

  def list_items(scope, order_id, page) do
    with {:ok, page} <- Work.list_work_items(scope, order_id, page) do
      waiting = page.data |> Enum.map(& &1.id) |> Work.approval_waiting_work_item_ids()
      {:ok, %{page | data: Enum.map(page.data, &{&1, MapSet.member?(waiting, &1.id)})}}
    end
  end

  def get_item(scope, item_id) do
    with {:ok, item} <- Work.get_work_item(scope, item_id),
         do:
           {:ok, {item, MapSet.member?(Work.approval_waiting_work_item_ids([item.id]), item.id)}}
  end

  def authenticate_token(raw) do
    with {:token, {:ok, token}} <- {:token, Tokens.fetch_by_raw(raw)} do
      to_owner(token, &Accounts.authenticate_token/1, &Work.authenticate_runner_token/1)
    else
      {:token, {:error, :not_found}} -> {:error, :token_not_found}
    end
  end

  def refresh_scope(%Scope{token_id: nil} = scope), do: Accounts.refresh_scope(scope)

  def refresh_scope(%Scope{token_id: token_id} = scope) do
    with {:ok, token} <- fetch_token(token_id),
         do:
           to_owner(
             token,
             &Accounts.refresh_scope(scope, &1),
             &Work.refresh_runner_scope(scope, &1)
           )
  end

  def revoke_token(scope, id) do
    with {:ok, token} <- fetch_token(id),
         do:
           to_owner(
             token,
             &Accounts.revoke_token(scope, &1),
             &Work.revoke_runner_token(scope, &1)
           )
  end

  defp fetch_token(id) do
    case Tokens.fetch(id) do
      {:ok, token} -> {:ok, token}
      {:error, :not_found} -> {:error, :token_not_found}
    end
  end

  defp to_owner(%AccessToken{principal: %Principal{kind: kind}} = token, accounts, _work)
       when kind in ["user", "runtime"],
       do: accounts.(token)

  defp to_owner(%AccessToken{principal: %Principal{kind: "runner"}} = token, _accounts, work),
    do: work.(token)

  defp to_owner(%AccessToken{}, _accounts, _work), do: {:error, :unknown_principal_kind}

  defp transact_change(fun) do
    result = Repo.transact(fun)
    if match?({:ok, _}, result), do: Floors.notify_change()
    result
  end
end
