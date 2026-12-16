defmodule Matara.Runtime.EventHandlers.RaisedBlockers do
  @moduledoc false

  alias EventSourcing.EventHandler
  alias Matara.Access.Principal
  alias Matara.Access.Scope
  alias Matara.Runtime.Codec
  alias Matara.Runtime.Events.RunsBlocked
  alias Matara.Runtime.Partition
  alias Matara.Runtime.RunnerPrincipal
  alias Matara.Runtime.UseCases
  alias Matara.Work

  def event_handler do
    %EventHandler{
      name: "runtime_raised_blockers",
      partition: Partition.name(),
      decode: &Codec.decode/1,
      handle: &handle/1
    }
  end

  defp handle(%RunsBlocked{} = event) do
    id = to_string(event.work_item_id)

    with {:ok, item} <- Work.find_work_item(id) do
      cond do
        Work.blocker_raised?(event.blocker_id) ->
          :ok

        Work.work_item_ended?(item) ->
          UseCases.Runs.unblock(event)

        true ->
          raise_blocker(item, event)
      end
    end
  end

  defp handle(_event), do: :ok

  defp raise_blocker(item, event) do
    attrs = %{
      id: to_string(event.blocker_id),
      reason: to_string(event.reason),
      detail: event.detail
    }

    with {:ok, _work_order, _version} <-
           Work.raise_blocker(raiser(item), to_string(item.id), attrs),
         do: :ok
  end

  defp raiser(%{worker: worker} = item) when is_binary(worker) do
    case Principal.load(worker) do
      {:ok, principal} -> %Scope{kind: :runner, principal: principal}
      _ -> raiser(%{item | worker: nil})
    end
  end

  defp raiser(item) do
    principal = RunnerPrincipal.to_principal(%RunnerPrincipal{item_id: item.id})
    %{Scope.system() | principal: principal}
  end
end
