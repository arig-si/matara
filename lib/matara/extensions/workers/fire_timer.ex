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
  def perform(%Oban.Job{args: %{"identifier" => identifier}} = job) do
    case Extensions.enabled_by_identifier([identifier]) do
      %{^identifier => enabled} ->
        send_or_drop(job, enabled)

      _not_registered ->
        Logger.warning("A timer fired for Extension #{identifier}, which is not registered")
    end
  end

  defp send_or_drop(%Oban.Job{args: args, meta: meta} = job, enabled) do
    %{"identifier" => identifier, "timer_id" => timer_id, "at" => at, "payload" => payload} = args
    held = Map.get(meta, "held", 0)

    cond do
      Map.get(meta, "snoozed", 0) - held >= @deliveries ->
        Logger.warning(
          "Dropped timer #{timer_id} of Extension #{identifier}: it was not answered in an hour"
        )

      enabled ->
        params = %{timerId: timer_id, at: at, payload: JSON.decode!(payload)}
        deliver(identifier, timer_id, params)
        {:snooze, @seconds_between_deliveries}

      true ->
        hold(job, held)
    end
  end

  defp hold(job, held) do
    {:ok, _job} = Oban.update_job(job, %{meta: Map.put(job.meta, "held", held + 1)})
    {:snooze, @seconds_between_deliveries}
  end

  defp deliver(identifier, timer_id, params) do
    Extensions.request_in_background(identifier, "timer/fired", params, @answer_timeout, fn
      {:ok, _result} -> Timers.cancel(identifier, timer_id)
      {:error, _reason} -> :ok
    end)
  end
end
