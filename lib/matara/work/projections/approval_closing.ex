defmodule Matara.Work.Projections.ApprovalClosing do
  @moduledoc """
  The background projection of the `work` partition that closes the waiting
  ApprovalRequests of a Work Item when it ends, and of every Work Item of a
  Work Order when its root ends, with
  `Matara.Work.UseCases.Approvals.close_ended/1`. A request stays waiting until
  the projection handles the event; an answer in the meantime is refused,
  because answering checks that the Work Item and its Work Order are open.

  After a batch commits, it notifies the History of every Work Order whose
  requests it closed.
  """

  alias Ecto.Multi
  alias Matara.EventStore.Projection
  alias Matara.Work.{Codec, History, Partition, UseCases}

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
