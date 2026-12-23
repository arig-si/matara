defmodule Matara.Extensions.Workers.FireTimer do
  @moduledoc false

  use Oban.Worker, queue: :extension_timers, max_attempts: 61

  alias Matara.Extensions

  require Logger

  @answer_timeout to_timeout(second: 10)

  @impl Oban.Worker
  def perform(%Oban.Job{args: args} = job) do
    %{"identifier" => identifier, "timer_id" => timer_id, "at" => at, "payload" => payload} = args
    params = %{timerId: timer_id, at: at, payload: JSON.decode!(payload)}

    case Extensions.request(identifier, "timer/fired", params, @answer_timeout) do
      {:ok, _result} ->
        :ok

      {:error, reason} ->
        if job.attempt >= job.max_attempts do
          Logger.warning(
            "Dropped timer #{timer_id} of Extension #{identifier}: it was not answered in an hour"
          )
        end

        {:error, reason}
    end
  end

  @impl Oban.Worker
  def backoff(_job), do: 60
end
