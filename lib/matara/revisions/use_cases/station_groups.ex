defmodule Matara.Revisions.UseCases.StationGroups do
  @moduledoc false
  import Ecto.Changeset
  import Ecto.Query
  import Matara.Repo, only: [fetch: 2]
  import Matara.Revisions.Queries.Revisions, only: [in_revision: 2, visible_revisions: 1]

  alias Matara.Input
  alias Matara.Page
  alias Matara.Repo
  alias Matara.Revisions
  alias Matara.Revisions.Station
  alias Matara.Revisions.StationGroup
  alias Matara.Revisions.UseCases

  def list_groups(scope, revision_id, page) do
    with :ok <- Bodyguard.permit(Revisions, :list_groups, scope),
         {:ok, revision} <- fetch(visible_revisions(scope), revision_id) do
      StationGroup
      |> in_revision(revision.id)
      |> Page.paginate_siblings(:parent_group_id, page, &Function.identity/1)
      |> Page.map_page(&{:ok, group_projection(&1)})
    end
  end

  def get_group!(scope, id) do
    groups = visible_groups(scope)

    visible =
      if Bodyguard.permit?(Revisions, :get_group, scope), do: groups, else: where(groups, false)

    Repo.get_uuid!(visible, id)
  end

  def create_group(scope, attrs) do
    with :ok <- Bodyguard.permit(Revisions, :create_group, scope) do
      revision_id = Map.get(attrs, "revision_id", attrs[:revision_id])

      record = %StationGroup{revision_id: revision_id}

      with {:ok, _revision} <- UseCases.Revisions.mutable_revision(record) do
        UseCases.Revisions.mutate_revision(record, fn revision ->
          %StationGroup{revision_id: revision.id}
          |> StationGroup.create_changeset(attrs)
          |> save_group(&Repo.insert/1)
        end)
      end
    end
  end

  def update_group(scope, %StationGroup{} = group, attrs) do
    with :ok <- Bodyguard.permit(Revisions, :update_group, scope, group) do
      UseCases.Revisions.mutate_revision(group, fn _revision ->
        group |> StationGroup.update_changeset(attrs) |> save_group(&Repo.update/1)
      end)
    end
  end

  def delete_group(scope, %StationGroup{} = group) do
    with :ok <- Bodyguard.permit(Revisions, :delete_group, scope, group) do
      UseCases.Revisions.mutate_revision(group, fn _revision ->
        with :ok <- group_deletable(group), do: Repo.delete(group)
      end)
    end
  end

  defp visible_groups(scope) do
    revisions = from rev in visible_revisions(scope), select: rev.id
    from group in StationGroup, where: group.revision_id in subquery(revisions)
  end

  defp group_deletable(%StationGroup{parent_group_id: nil} = group),
    do: Input.refuse(group, :base, "top group cannot be deleted")

  defp group_deletable(group) do
    cond do
      Repo.exists?(from row in StationGroup, where: row.parent_group_id == ^group.id) ->
        Input.refuse(group, :child_groups, "are still associated with this entry")

      Repo.exists?(from row in Station, where: row.group_id == ^group.id) ->
        Input.refuse(group, :stations, "are still associated with this entry")

      true ->
        :ok
    end
  end

  defp save_group(changeset, save) do
    with {:ok, candidate} <- apply_action(changeset, :validate),
         :ok <- check_parent(changeset, candidate.parent_group_id),
         :ok <- check_root_change(changeset, candidate) do
      save.(changeset)
    end
  end

  # The struct can be older than the rows, so only a changed Root Station is checked.
  defp check_root_change(changeset, candidate) do
    if is_nil(candidate.id) or Map.has_key?(changeset.changes, :root_station_id),
      do: check_root(changeset, candidate),
      else: :ok
  end

  defp check_parent(%{data: %StationGroup{parent_group_id: id, id: group_id}}, id)
       when not is_nil(group_id), do: :ok

  defp check_parent(%{data: %StationGroup{id: id, parent_group_id: nil}} = changeset, _parent_id)
       when not is_nil(id),
       do: Input.refuse(changeset, :parent_group_id, "must be blank for the top group")

  defp check_parent(%{data: %StationGroup{id: id}} = changeset, nil) when not is_nil(id),
    do: Input.refuse(changeset, :parent_group_id, "can't be blank")

  defp check_parent(%{data: group} = changeset, parent_id) do
    groups = in_revision(StationGroup, group.revision_id)

    case fetch(groups, parent_id) do
      {:ok, parent} ->
        if ancestor?(groups, parent, group.id),
          do:
            Input.refuse(
              changeset,
              :parent_group_id,
              "creates a cycle"
            ),
          else: :ok

      {:error, :not_found} ->
        Input.refuse(changeset, :parent_group_id, "does not exist")
    end
  end

  defp ancestor?(_groups, %{id: id}, id), do: true
  defp ancestor?(_groups, %{parent_group_id: nil}, _id), do: false

  defp ancestor?(groups, %{parent_group_id: parent_id}, id),
    do: ancestor?(groups, Repo.get!(groups, parent_id), id)

  defp check_root(_changeset, %StationGroup{id: nil, root_station_id: nil}), do: :ok

  defp check_root(changeset, %StationGroup{root_station_id: nil} = group) do
    if Repo.exists?(from row in Station, where: row.group_id == ^group.id),
      do:
        Input.refuse(
          changeset,
          :root_station_id,
          "can't be blank"
        ),
      else: :ok
  end

  defp check_root(changeset, group) do
    case fetch(in_revision(Station, group.revision_id), group.root_station_id) do
      {:ok, station} ->
        if station.group_id == group.id,
          do: :ok,
          else: Input.refuse(changeset, :root_station_id, "belongs to another group")

      {:error, :not_found} ->
        Input.refuse(changeset, :root_station_id, "does not exist")
    end
  end

  defp group_projection(group),
    do: Map.take(group, [:id, :revision_id, :name, :parent_group_id, :root_station_id, :position])
end
