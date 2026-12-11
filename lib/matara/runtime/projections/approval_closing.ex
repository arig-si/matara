defmodule Matara.Runtime.Projections.ApprovalClosing do
  @moduledoc false

  alias Ecto.Multi
  alias Matara.EventStore.Projection
  alias Matara.Runtime.UseCases
  alias Matara.Work.Codec
  alias Matara.Work.History
  alias Matara.Work.Partition

  def projection do
    %Projection{
      name: "work_item_approval_closing",
      partition: Partition.name(),
      decode: &Codec.decode/1,
      handle: &handle/2,
      after_commit: &after_commit/1
    }
  end

  defp handle(multi, event),
    do:
      Multi.run(multi, :closed, fn _repo, _changes ->
        {:ok, UseCases.Approvals.close_ended(event)}
      end)

  defp after_commit(%{closed: closed}) do
    closed
    |> Enum.map(& &1.work_order_id)
    |> Enum.uniq()
    |> Enum.each(&History.notify/1)
  end
end
