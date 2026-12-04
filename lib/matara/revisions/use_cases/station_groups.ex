defmodule Matara.Revisions.UseCases.StationGroups do
  import Ecto.Changeset
  import Ecto.Query

  alias Matara.{Accounts, Repo}
  alias Matara.Access.Scope
  alias Matara.Revisions.{Station, StationGroup, UseCases}
  alias Matara.Work.{Input, Page}

  def list_groups(scope, revision_id, page) do
    with {:ok, scope} <- Accounts.refresh_scope(scope),
         :ok <- authorize(scope, :list_groups),
         {:ok, revision} <- fetch(UseCases.Revisions.visible_revisions(scope), revision_id) do
      StationGroup
      |> in_revision(revision.id)
      |> Page.list_siblings(:parent_group_id, page, &Function.identity/1)
      |> Page.map(&{:ok, group_projection(&1)})
    end
  end

  def create_group(scope, revision_id, attrs) do
    UseCases.Revisions.mutate_revision(scope, revision_id, fn revision ->
      %StationGroup{revision_id: revision.id}
      |> StationGroup.create_changeset(attrs)
      |> save_group(&Repo.insert/1)
    end)
  end

  def update_group(scope, id, attrs) do
    mutate_group(scope, id, fn group ->
      group |> StationGroup.update_changeset(attrs) |> save_group(&Repo.update/1)
    end)
  end

  def delete_group(scope, id) do
    mutate_group(scope, id, fn group ->
      with :ok <- group_deletable(group),
           {:ok, deleted} <- Repo.delete(group) do
        {:ok, group_projection(deleted)}
      end
    end)
  end

  defp mutate_group(scope, id, fun) do
    with {:ok, scope} <- Accounts.refresh_scope(scope),
         {:ok, group} <- fetch(visible_groups(scope), id) do
      UseCases.Revisions.mutate_revision(scope, group.revision_id, fn revision ->
        with {:ok, current_group} <- fetch(in_revision(StationGroup, revision.id), id),
             do: fun.(current_group)
      end)
    end
  end

  defp visible_groups(scope) do
    revisions = from rev in UseCases.Revisions.visible_revisions(scope), select: rev.id
    from group in StationGroup, where: group.revision_id in subquery(revisions)
  end

  defp group_deletable(%StationGroup{parent_group_id: nil}), do: {:error, :conflict}

  defp group_deletable(group) do
    if Repo.exists?(from row in StationGroup, where: row.parent_group_id == ^group.id) or
         Repo.exists?(from row in Station, where: row.group_id == ^group.id) do
      {:error, :conflict}
    else
      :ok
    end
  end

  defp save_group(changeset, save) do
    with {:ok, candidate} <- apply_action(changeset, :validate),
         :ok <- check_parent(changeset.data, candidate.parent_group_id),
         :ok <- check_root(candidate),
         {:ok, saved} <- save.(changeset) do
      {:ok, group_projection(saved)}
    end
  end

  defp check_parent(%StationGroup{parent_group_id: id, id: group_id}, id)
       when not is_nil(group_id), do: :ok

  defp check_parent(%StationGroup{id: group_id, parent_group_id: old_parent}, parent_id)
       when not is_nil(group_id) and (is_nil(old_parent) or is_nil(parent_id)),
       do: {:error, :conflict}

  defp check_parent(group, parent_id) do
    groups = in_revision(StationGroup, group.revision_id)

    with {:ok, parent} <- fetch(groups, parent_id) do
      if ancestor?(groups, parent, group.id), do: {:error, :conflict}, else: :ok
    end
  end

  defp ancestor?(_groups, %{id: id}, id), do: true
  defp ancestor?(_groups, %{parent_group_id: nil}, _id), do: false

  defp ancestor?(groups, %{parent_group_id: parent_id}, id),
    do: ancestor?(groups, Repo.get!(groups, parent_id), id)

  defp check_root(%StationGroup{id: nil, root_station_id: nil}), do: :ok

  defp check_root(%StationGroup{root_station_id: nil} = group) do
    if Repo.exists?(from row in Station, where: row.group_id == ^group.id),
      do: {:error, :conflict},
      else: :ok
  end

  defp check_root(group) do
    with {:ok, station} <- fetch(in_revision(Station, group.revision_id), group.root_station_id) do
      if station.group_id == group.id, do: :ok, else: {:error, :conflict}
    end
  end

  defp authorize(%Scope{kind: :system}, _action), do: :ok
  defp authorize(%Scope{kind: :person}, :list_groups), do: :ok
  defp authorize(%Scope{kind: :runner}, :list_groups), do: :ok
  defp authorize(_scope, _action), do: {:error, :forbidden}

  defp in_revision(schema, revision_id) do
    from row in schema, where: row.revision_id == ^revision_id
  end

  defp fetch(query, id) do
    with {:ok, id} <- Input.parse_id(id),
         record when not is_nil(record) <- Repo.get(query, id) do
      {:ok, record}
    else
      _ -> {:error, :not_found}
    end
  end

  defp group_projection(group),
    do: Map.take(group, [:id, :revision_id, :name, :parent_group_id, :root_station_id, :position])
end
