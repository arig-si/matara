defmodule Matara.Runtime.EventHandlers.ApprovalClosing do
  @moduledoc false

  alias EventSourcing.EventHandler
  alias Matara.Runtime.UseCases
  alias Matara.Work
  alias Matara.Work.Events.WorkItemAccepted
  alias Matara.Work.Events.WorkItemCancelled

  def event_handler do
    %EventHandler{
      name: "work_item_approval_closing",
      partition: Work.partition_name(),
      decode: &Work.decode_event/1,
      handle: &handle/1
    }
  end

  defp handle(%type{} = event) when type in [WorkItemAccepted, WorkItemCancelled],
    do: UseCases.Approvals.close_ended(event)

  defp handle(_event), do: :ok
end
