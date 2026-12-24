defmodule Matara.Extensions.Workers.FireTimer do
  @moduledoc false

  use Oban.Worker, queue: :extension_timers, max_attempts: 64

  alias JSONRPC.Error
  alias Matara.Extensions

  require Logger

  @first_waits [5, 10, 20, 40]
  @later_wait 60
  @answer_timeout to_timeout(second: 10)
  @job_timeout to_timeout(second: 12)

  @impl Oban.Worker
  def perform(%Oban.Job{args: %{"identifier" => identifier}} = job) do
    case Extensions.enabled_by_identifier([identifier]) do
      %{^identifier => true} ->
        deliver(job)

      %{^identifier => false} ->
        {:snooze, @later_wait}

      _not_registered ->
        Logger.warning("A timer fired for Extension #{identifier}, which is not registered")
    end
  end

  @impl Oban.Worker
  def backoff(%Oban.Job{attempt: attempt}), do: Enum.at(@first_waits, attempt - 1, @later_wait)

  @impl Oban.Worker
  def timeout(_job), do: @job_timeout

  defp deliver(%Oban.Job{args: args} = job) do
    %{"identifier" => identifier, "timer_id" => timer_id, "at" => at, "payload" => payload} = args
    params = %{timerId: timer_id, at: at, payload: JSON.decode!(payload)}

    case Extensions.request(identifier, "timer/fired", params, @answer_timeout) do
      {:ok, _result} -> :ok
      {:error, reason} -> not_delivered(job, reason)
    end
  end

  defp not_delivered(%Oban.Job{args: args} = job, reason) do
    if job.attempt >= job.max_attempts do
      Logger.warning(
        "Dropped timer #{args["timer_id"]} of Extension #{args["identifier"]}: it was not answered in an hour"
      )
    end

    {:error, cause(reason)}
  end

  defp cause(%Error{code: code}), do: {:answered_with_error, code}
  defp cause(reason), do: reason
end
