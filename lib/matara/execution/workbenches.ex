defmodule Matara.Execution.Workbenches do
  @moduledoc false

  import Ecto.Query, except: [update: 2]

  alias Matara.Access
  alias Matara.Access.AccessToken
  alias Matara.Access.Scope
  alias Matara.Execution.Acp
  alias Matara.Execution.AcpLinks
  alias Matara.Execution.Session
  alias Matara.Execution.Sessions
  alias Matara.Execution.Workbench
  alias Matara.Extensions
  alias Matara.Repo

  def insert(attrs), do: %Workbench{} |> Workbench.changeset(Map.new(attrs)) |> Repo.insert()

  def fetch(workbench_id), do: fetch_by(id: workbench_id)

  def fetch_for_session(session_id), do: fetch_by(session_id: session_id)

  defp fetch_by(clauses) do
    case Repo.get_by(Workbench, clauses) do
      nil -> {:error, :not_found}
      workbench -> {:ok, workbench}
    end
  end

  def fetch_for_caller(%Scope{principal: principal}) do
    query =
      from workbench in Workbench,
        join: session in Session,
        on: session.id == workbench.session_id,
        where: session.principal == ^principal

    case Repo.one(query) do
      nil -> {:error, :not_found}
      workbench -> {:ok, workbench}
    end
  end

  def update(workbench_id, changes) do
    query = from(workbench in Workbench, where: workbench.id == ^workbench_id, select: workbench)

    case Repo.update_all(query, set: changes) do
      {1, [workbench]} -> {:ok, workbench}
      {0, []} -> :none
    end
  end

  def create_token(workbench_id, principal) do
    Repo.transact(fn ->
      with {:ok, token} <- Access.create_token(%{principal: principal}) do
        case update(workbench_id, access_token_id: token.id) do
          {:ok, _workbench} -> {:ok, token}
          :none -> {:error, :workbench_gone}
        end
      end
    end)
  end

  def delete(session_id, connection_manager) do
    {:ok, workbench} = Repo.transact(fn -> {:ok, remove(session_id)} end)
    if workbench, do: tell_destroyed(workbench, connection_manager)
    workbench
  end

  def remove(session_id) do
    query =
      from(workbench in Workbench, where: workbench.session_id == ^session_id, select: workbench)

    with {:ok, %{id: workbench_id}} <- fetch_for_session(session_id),
         link = AcpLinks.fetch(workbench_id),
         {1, [workbench]} <- Repo.delete_all(query) do
      revoke_token(workbench)

      Sessions.record(session_id, Acp.interruption(link, session_id, DateTime.utc_now()),
        prompt: nil
      )

      workbench
    else
      _gone -> nil
    end
  end

  defp revoke_token(%Workbench{access_token_id: nil}), do: :ok

  defp revoke_token(%Workbench{access_token_id: id}),
    do: Access.revoke_token(%AccessToken{id: id})

  def setup_started?(workbench_id) do
    query =
      from workbench in Workbench,
        where: workbench.id == ^workbench_id and not is_nil(workbench.setup_started_at)

    Repo.exists?(query)
  end

  def list_for_provider(provider_id),
    do: Repo.all(from workbench in Workbench, where: workbench.provider_id == ^provider_id)

  def tell_destroyed(workbench, connection_manager) do
    for %{identifier: identifier, events: events} <- Extensions.connected(connection_manager),
        "workbench/destroyed" in events do
      params = %{workbenchId: to_string(workbench.id)}
      Extensions.notify(identifier, "workbench/destroyed", params, connection_manager)
    end

    :ok
  end

  def used do
    from(workbench in Workbench,
      group_by: [workbench.provider_id, workbench.offer],
      select: {{workbench.provider_id, workbench.offer}, count(workbench.id)}
    )
    |> Repo.all()
    |> Map.new()
  end
end
