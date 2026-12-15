defmodule Matara.Runtime.EventHandlers.ApprovalClosing do
  @moduledoc false

  alias EventSourcing.EventHandler
  alias Matara.Runtime.UseCases
  alias Matara.Work

  def event_handler do
    %EventHandler{
      name: "work_item_approval_closing",
      partition: Work.partition_name(),
      decode: &Work.decode_event/1,
      handle: &UseCases.Approvals.close_ended/1
    }
  end
end
