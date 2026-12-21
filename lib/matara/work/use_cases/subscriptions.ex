defmodule Matara.Work.UseCases.Subscriptions do
  @moduledoc false

  alias Matara.Environment
  alias Matara.EventStore
  alias Matara.Work.Projections

  def await_asks(work_order_id, version),
    do: await(Projections.Asks.projection(), work_order_id, version)

  def await_attachments(work_order_id, version),
    do: await(Projections.Attachments.projection(), work_order_id, version)

  def await_blockers(work_order_id, version),
    do: await(Projections.Blockers.projection(), work_order_id, version)

  defp await(projection, work_order_id, version) do
    case EventStore.await_subscriber(projection, to_string(work_order_id), version) do
      {:error, :subscriber_not_running} = error ->
        if Environment.sandbox?() or Environment.iex?(), do: :ok, else: error

      result ->
        result
    end
  end
end
