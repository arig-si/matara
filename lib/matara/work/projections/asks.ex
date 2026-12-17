defmodule Matara.Work.Projections.Asks do
  @moduledoc false

  alias Ecto.Multi
  alias EventSourcing.Projection
  alias Matara.Work.Codec
  alias Matara.Work.Events.AskAnswered
  alias Matara.Work.Events.AskAsked
  alias Matara.Work.Events.AskClosed
  alias Matara.Work.History
  alias Matara.Work.Partition
  alias Matara.Work.Views.Ask

  def projection do
    %Projection{
      name: "asks",
      partition: Partition.name(),
      decode: &Codec.decode/1,
      project: &project/2,
      after_commit: &after_commit/1
    }
  end

  defp project(multi, %type{} = event) when type in [AskAsked, AskAnswered, AskClosed],
    do: multi |> Ask.project(event) |> Multi.put(:work_order_id, event.work_order_id)

  defp project(multi, _event), do: multi

  defp after_commit(%{work_order_id: id}), do: History.notify(id)
  defp after_commit(_changes), do: :ok
end
