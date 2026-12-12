defmodule Matara.Runtime.Queries.Runs do
  @moduledoc false

  import Ecto.Query

  alias Matara.Access.AccessToken
  alias Matara.Access.Scope
  alias Matara.Extensions
  alias Matara.Extensions.Extension
  alias Matara.Floors
  alias Matara.Repo
  alias Matara.Revisions
  alias Matara.Runtime.RunnerPrincipal
  alias Matara.Runtime.Views.CurrentRun
  alias Matara.Work

  def with_run(view) do
    run = Repo.get(CurrentRun, view.work_item_id)
    Map.put(view, :run, run && %{number: run.run, state: run.state, session: run.session})
  end

  def unsettled_ids do
    Repo.all(
      from run in CurrentRun,
        where: is_nil(run.state) or fragment("?->>'value' != 'stopped'", run.state),
        select: run.id
    )
  end

  def current_run_for(item),
    do:
      Repo.get(CurrentRun, item.id) || %CurrentRun{id: item.id, work_order_id: item.work_order_id}

  def troubled_work_item_ids do
    from run in CurrentRun,
      where: run.not_responding_count > 0 or run.state["value"] in ^["crashed", "waiting"],
      select: run.id
  end

  def current_run(work_item_id), do: Repo.get(CurrentRun, work_item_id)

  def current_runs(work_item_ids) do
    from(run in CurrentRun, where: run.id in ^work_item_ids)
    |> Repo.all()
    |> Map.new(&{&1.id, &1})
  end

  def authenticate_runner_token(%AccessToken{} = token) do
    with {:ok, runner} <- RunnerPrincipal.from_principal(token.principal),
         {:item, {:ok, item}} <- {:item, Work.fetch_work_item(runner.item_id)},
         :ok <- check_lifetime(item) do
      {:ok, runner_scope(token, runner, item)}
    else
      {:item, {:error, :not_found}} -> {:error, :work_item_not_found}
      error -> error
    end
  end

  def refresh_runner_scope(%Scope{kind: :runner, subject_id: subject_id}, token) do
    case authenticate_runner_token(token) do
      {:ok, %Scope{subject_id: ^subject_id} = scope} -> {:ok, scope}
      {:ok, %Scope{}} -> {:error, :principal_mismatch}
      error -> error
    end
  end

  def refresh_runner_scope(%Scope{}, _token), do: {:error, :principal_mismatch}

  defp check_lifetime(item) do
    if within_lifetime?(item), do: :ok, else: {:error, :work_item_ended}
  end

  defp within_lifetime?(item) do
    case Map.values(Work.ended_work_items([item.id])) do
      [] -> true
      [nil] -> false
      [at] -> DateTime.before?(DateTime.utc_now(), DateTime.shift(at, hour: 1))
    end
  end

  defp runner_scope(token, runner, item) do
    %Scope{
      kind: :runner,
      subject_id: to_string(runner.item_id),
      station_id: item.station_id,
      token_id: token.id,
      run: runner.run_id,
      principal: token.principal
    }
  end

  def extension(scope, item, identifier) do
    with true <- Extension.identifier?(identifier),
         {:ok, station} <- extension_station(item, scope.station_id),
         {:ok, station_data} <- extension_declaration(station, identifier),
         {:ok, context} <- extension_context(item, station, scope.run),
         {:ok, registration} <- Extensions.resolve(identifier) do
      {:ok, Map.merge(registration, %{context: context, station_data: station_data})}
    else
      {:error, _} = error -> error
      _ -> {:error, :not_found}
    end
  end

  defp extension_station(%{station_id: station_id} = item, station_id) do
    case Revisions.station_launch_details([station_id]) do
      %{^station_id => station} ->
        if Work.work_item_ended?(item), do: {:error, :item_ended}, else: {:ok, station}

      _ ->
        {:error, :not_found}
    end
  end

  defp extension_station(_item, _station_id), do: {:error, :not_found}

  defp extension_declaration(station, identifier) do
    case Map.fetch(station.extensions, identifier) do
      :error -> {:error, :undeclared_extension}
      {:ok, _} = declared -> declared
    end
  end

  defp extension_context(item, station, run) when is_integer(run) do
    {:ok,
     %{
       "floor_id" => station.floor_id,
       "floor_name" => Map.fetch!(Floors.floor_names([station.floor_id]), station.floor_id),
       "revision_id" => station.revision_id,
       "revision_number" => station.revision_number,
       "station_id" => item.station_id,
       "station_name" => station.name,
       "work_order_id" => TypeID.uuid(item.work_order_id),
       "work_item_id" => TypeID.uuid(item.id),
       "run" => run
     }}
  end

  defp extension_context(_item, _station, nil),
    do:
      {:error,
       {:rule, "The runner token has no assigned launch generation. No request was sent."}}
end
