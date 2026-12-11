defmodule Matara.Work.Projections.RunnerBlockers do
  @moduledoc false

  alias Ecto.Multi
  alias Matara.Access.Principal
  alias Matara.Access.Scope
  alias Matara.EventStore.Projection
  alias Matara.Work.Codec
  alias Matara.Work.Events.BlockerCleared
  alias Matara.Work.Events.RunnerBlocked
  alias Matara.Work.Partition
  alias Matara.Work.Queries
  alias Matara.Work.RunnerPrincipal
  alias Matara.Work.UseCases

  def projection do
    %Projection{
      name: "runner_blockers",
      partition: Partition.name(),
      decode: &Codec.decode/1,
      handle: &handle/2
    }
  end

  defp handle(multi, %RunnerBlocked{} = event),
    do: Multi.run(multi, :raised, fn _repo, _changes -> {:ok, raise_blocker(event)} end)

  defp handle(multi, %BlockerCleared{} = event),
    do: Multi.run(multi, :unblocked, fn _repo, _changes -> UseCases.Runners.unblock(event) end)

  defp handle(multi, _event), do: multi

  defp raise_blocker(event) do
    id = to_string(event.work_item_id)
    {:ok, item} = Queries.WorkItems.find_item(id)

    with {:ok, worker} <- worker(item, event.run) do
      UseCases.WorkItems.raise_blocker(%Scope{kind: :runner, principal: worker}, id, %{
        id: to_string(event.blocker_id),
        reason: to_string(event.reason),
        detail: event.detail
      })
    end
  end

  defp worker(%{worker: worker}, _run) when is_binary(worker), do: Principal.load(worker)

  defp worker(item, run) do
    principal =
      RunnerPrincipal.to_principal(%RunnerPrincipal{item_id: item.id, run_id: max(run || 1, 1)})

    {:ok, worker} = Principal.dump(principal)

    with {:ok, _work_order} <- UseCases.WorkItems.assign_worker(Scope.system(), item.id, worker),
         do: {:ok, principal}
  end
end
