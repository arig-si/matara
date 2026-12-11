defmodule Matara.Runtime.Projections.RaisedBlockers do
  @moduledoc false

  alias Ecto.Multi
  alias Matara.Access.Principal
  alias Matara.Access.Scope
  alias Matara.EventStore.Projection
  alias Matara.Runtime.Codec
  alias Matara.Runtime.Events.RunsBlocked
  alias Matara.Runtime.Partition
  alias Matara.Runtime.RunnerPrincipal
  alias Matara.Runtime.UseCases
  alias Matara.Work
  alias Matara.Work.WorkItemState

  def projection do
    %Projection{
      name: "runtime_raised_blockers",
      partition: Partition.name(),
      decode: &Codec.decode/1,
      handle: &handle/2
    }
  end

  defp handle(multi, %RunsBlocked{} = event),
    do: Multi.run(multi, :raised, fn _repo, _changes -> raise_blocker(event) end)

  defp handle(multi, _event), do: multi

  defp raise_blocker(event) do
    id = to_string(event.work_item_id)

    with {:ok, item} <- Work.Queries.WorkItems.find_item(id) do
      if WorkItemState.ended?(item),
        do: UseCases.Runs.unblock(event),
        else:
          Work.raise_blocker(raiser(item, event.run), id, %{
            id: to_string(event.blocker_id),
            reason: to_string(event.reason),
            detail: event.detail
          })
    end
  end

  defp raiser(%{worker: worker} = item, run) when is_binary(worker) do
    case Principal.load(worker) do
      {:ok, principal} -> %Scope{kind: :runner, principal: principal}
      _ -> raiser(%{item | worker: nil}, run)
    end
  end

  defp raiser(item, run) do
    principal =
      RunnerPrincipal.to_principal(%RunnerPrincipal{item_id: item.id, run_id: max(run || 1, 1)})

    %{Scope.system() | principal: principal}
  end
end
