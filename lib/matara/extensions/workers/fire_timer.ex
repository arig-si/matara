defmodule Matara.Extensions.Workers.FireTimer do
  @moduledoc false

  use Oban.Worker, queue: :default

  alias Matara.Extensions
  alias Matara.Extensions.Timers

  require Logger

  @deliveries 61
  @seconds_between_deliveries 60
  @answer_timeout to_timeout(minute: 1)

  @impl Oban.Worker
  def perform(%Oban.Job{args: %{"identifier" => identifier} = args, meta: meta}) do
    if Extensions.registered([identifier]) == [],
      do: Logger.warning("A timer fired for Extension #{identifier}, which is not registered"),
      else: send_or_drop(identifier, args, meta)
  end

  defp send_or_drop(identifier, args, meta) do
    %{"timer_id" => timer_id, "at" => at, "payload" => payload} = args

    if Map.get(meta, "snoozed", 0) < @deliveries do
      params = %{timerId: timer_id, at: at, payload: JSON.decode!(payload)}
      deliver(identifier, timer_id, params)
      {:snooze, @seconds_between_deliveries}
    else
      Logger.warning(
        "Dropped timer #{timer_id} of Extension #{identifier}: it was not answered in an hour"
      )
    end
  end

  defp deliver(identifier, timer_id, params) do
    Extensions.request_in_background(identifier, "timer/fired", params, @answer_timeout, fn
      {:ok, _result} -> Timers.cancel(identifier, timer_id)
      {:error, _reason} -> :ok
    end)
  end
end
