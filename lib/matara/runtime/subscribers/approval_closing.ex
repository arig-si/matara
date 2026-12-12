defmodule Matara.Runtime.Subscribers.ApprovalClosing do
  @moduledoc false

  alias Ecto.Multi
  alias Matara.EventStore.Subscriber
  alias Matara.Runtime.ApprovalHistory
  alias Matara.Runtime.UseCases
  alias Matara.Work

  def subscriber do
    %Subscriber{
      name: "work_item_approval_closing",
      partition: Work.partition_name(),
      decode: &Work.decode_event/1,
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
    |> Enum.each(&ApprovalHistory.notify/1)
  end
end
