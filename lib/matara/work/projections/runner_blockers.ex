defmodule Matara.Work.Projections.RunnerBlockers do
  @moduledoc false

  alias Ecto.Multi
  alias Matara.Access.Principal
  alias Matara.Access.Scope
  alias Matara.EventStore.Subscriber
  alias Matara.Work.Codec
  alias Matara.Work.Events.BlockerCleared
  alias Matara.Work.Events.RunnerBlocked
  alias Matara.Work.Partition
  alias Matara.Work.Queries
  alias Matara.Work.RunnerPrincipal
  alias Matara.Work.UseCases
  alias Matara.Work.WorkItemState

  def projection do
    %Subscriber{
      name: "runner_blockers",
      partition: Partition.name(),
      decode: &Codec.decode/1,
      handle: &handle/2
    }
  end

  defp handle(multi, %RunnerBlocked{} = event),
    do: Multi.run(multi, :raised, fn _repo, _changes -> raise_blocker(event) end)

  defp handle(multi, %BlockerCleared{} = event),
    do: Multi.run(multi, :unblocked, fn _repo, _changes -> UseCases.Runners.unblock(event) end)

  defp handle(multi, _event), do: multi

  defp raise_blocker(event) do
    id = to_string(event.work_item_id)

    with {:ok, item} <- Queries.WorkItems.find_item(id) do
      if item.state in WorkItemState.ended_strings(),
        do: UseCases.Runners.unblock(event),
        else:
          UseCases.WorkItems.raise_blocker(raiser(item, event.run), id, %{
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
