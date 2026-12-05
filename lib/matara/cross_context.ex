defmodule Matara.CrossContext do
  alias Matara.{Accounts, Floors, Repo, Revisions, Work}
  alias Matara.Access.Scope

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

  def authenticate_token(raw), do: Accounts.authenticate_token(raw, &Work.runner_station_id/1)

  def refresh_scope(scope), do: Accounts.refresh_scope(scope, &Work.runner_station_id/1)

  def mint_runner_token(scope, item_id, attrs) do
    Repo.transact(fn ->
      with {:ok, item} <- Work.lock_open_item(scope, item_id),
           do: Accounts.mint_runner_token(scope, item.id, attrs)
    end)
  end

  def revoke_token(scope, id) do
    with {:ok, token} <- Accounts.revocable_token(scope, id) do
      case token do
        %{kind: :runner, subject_id: item_id} ->
          Work.revoke_runner_token(scope, item_id, token.id)

        _ ->
          Accounts.revoke_token(scope, token.id)
      end
    end
  end

  defp transact_change(fun) do
    result = Repo.transact(fun)
    if match?({:ok, _}, result), do: Floors.notify_change()
    result
  end
end
