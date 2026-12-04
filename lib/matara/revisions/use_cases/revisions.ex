defmodule Matara.Revisions.UseCases.Revisions do
  import Ecto.Query

  alias Matara.{Accounts, Floors, Repo}
  alias Matara.Access.Scope
  alias Matara.Revisions.{Revision, Station}
  alias Matara.Work.{Input, Page}

  def get_revision(scope, id) do
    with {:ok, scope} <- Accounts.refresh_scope(scope),
         :ok <- authorize(scope, :get_revision),
         {:ok, revision} <- fetch(visible_revisions(scope), id) do
      {:ok, revision_projection(revision)}
    end
  end

  def list_revisions(scope, floor_id, page) do
    with {:ok, scope} <- Accounts.refresh_scope(scope),
         :ok <- authorize(scope, :list_revisions),
         {:ok, _floor} <- Floors.fetch_visible_floor(scope, floor_id) do
      query = from rev in visible_revisions(scope), where: rev.floor_id == ^floor_id
      Page.list(query, :id, page, &revision_projection/1)
    end
  end

  def update_revision(scope, id, attrs) do
    change_revision(scope, :update_revision, id, fn revision ->
      with {:ok, revision} <- revision |> Revision.changeset(attrs) |> Repo.update() do
        {:ok, revision_projection(revision)}
      end
    end)
  end

  def mutate_revision(scope, id, fun), do: change_revision(scope, :mutate_revision, id, fun)

  def mutable_revision(scope, id) do
    with {:ok, {_scope, revision}} <- revision_for_admin(scope, :mutable_revision, id),
         do: require_mutable(revision)
  end

  defp change_revision(scope, action, id, fun) do
    with_locked_revision(scope, action, id, fn revision ->
      with {:ok, revision} <- require_mutable(revision), do: fun.(revision)
    end)
  end

  defp require_mutable(%Revision{frozen: true}), do: {:error, :conflict}
  defp require_mutable(%Revision{} = revision), do: {:ok, revision}

  defp revision_for_admin(scope, action, id) do
    with {:ok, scope} <- Accounts.refresh_scope(scope),
         {:ok, revision} <- fetch(visible_revisions(scope), id),
         :ok <- authorize(scope, action) do
      {:ok, {scope, revision}}
    end
  end

  defp with_locked_revision(scope, action, id, fun) do
    transact_change(fn ->
      with {:ok, {scope, revision}} <- revision_for_admin(scope, action, id),
           {:ok, _floor} <- Floors.lock_floor(revision.floor_id, :update),
           {:ok, revision} <- fetch(lock(Revision, "FOR UPDATE"), id),
           {:ok, scope} <- Accounts.refresh_scope(scope),
           :ok <- authorize(scope, action) do
        fun.(revision)
      end
    end)
  end

  defp visible_revisions(%Scope{kind: kind}) when kind in [:person, :runtime, :system],
    do: Revision

  defp visible_revisions(%Scope{kind: :runner, station_id: id}) do
    revisions = from station in Station, where: station.id == ^id, select: station.revision_id
    from rev in Revision, where: rev.id in subquery(revisions)
  end

  @reads [:get_revision, :list_revisions]

  @admin_actions [:update_revision, :mutate_revision, :mutable_revision]

  defp authorize(%Scope{kind: :system}, _action), do: :ok
  defp authorize(%Scope{kind: :person}, action) when action in @reads, do: :ok
  defp authorize(%Scope{kind: :runner}, action) when action in @reads, do: :ok

  defp authorize(%Scope{kind: :person} = scope, action) when action in @admin_actions,
    do: require_admin(scope)

  defp authorize(_scope, _action), do: {:error, :forbidden}

  defp require_admin(scope) do
    if Scope.admin?(scope), do: :ok, else: {:error, :forbidden}
  end

  defp fetch(query, id) do
    with {:ok, id} <- Input.parse_id(id),
         record when not is_nil(record) <- Repo.get(query, id) do
      {:ok, record}
    else
      _ -> {:error, :not_found}
    end
  end

  defp transact_change(fun) do
    outermost? = not Repo.in_transaction?()
    result = Repo.transact(fun)

    if outermost? and match?({:ok, _}, result), do: Floors.notify_change()
    result
  end

  defp revision_projection(revision),
    do:
      Map.take(revision, [
        :id,
        :floor_id,
        :number,
        :frozen,
        :runtime,
        :handoff_rounds,
        :load_on_start
      ])
end
