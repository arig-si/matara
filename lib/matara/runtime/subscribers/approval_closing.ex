defmodule Matara.Runtime.Subscribers.ApprovalClosing do
  @moduledoc false

  alias EventSourcing.EventHandler
  alias Matara.Runtime.UseCases
  alias Matara.Work

  def subscriber do
    %EventHandler{
      name: "work_item_approval_closing",
      partition: Work.partition_name(),
      decode: &Work.decode_event/1,
      handle: &UseCases.Approvals.close_ended/1
    }
  end
end
