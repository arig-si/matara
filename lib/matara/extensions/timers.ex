defmodule Matara.Extensions.Timers do
  @moduledoc "The timers Extensions create. Each one is an Oban job."

  import Ecto.Query

  alias Matara.Extensions.Extension
  alias Matara.Extensions.Timer
  alias Matara.Extensions.Workers.FireTimer
  alias Matara.Ids
  alias Matara.Repo

  def create(identifier, params) do
    received_at = DateTime.utc_now()

    with {:ok, timer} <- Timer.new(params),
         true <- registered_since_before?(identifier, received_at) do
      {:ok, schedule(identifier, timer)}
    else
      :error -> {:error, :invalid_timer}
      false -> {:error, :unregistered}
    end
  end

  def cancel(identifier, timer_id) do
    with {:ok, _timer_id} <- Ids.parse_timer_id(timer_id),
         cancelled when cancelled > 0 <-
           cancel_jobs(%{identifier: identifier, timer_id: timer_id}) do
      :ok
    else
      _unknown -> {:error, :unknown_timer}
    end
  end

  def cancel_all(identifier), do: cancel_jobs(%{identifier: identifier})

  defp registered_since_before?(identifier, time) do
    Repo.exists?(
      from extension in Extension,
        where: extension.identifier == ^identifier and extension.registered_at <= ^time
    )
  end

  defp schedule(identifier, timer) do
    timer_id = to_string(Ids.new_timer_id())

    %{identifier: identifier, timer_id: timer_id, at: timer.at, payload: timer.payload}
    |> FireTimer.new(scheduled_at: not_past(timer.due_at))
    |> Oban.insert!()

    timer_id
  end

  defp not_past(due_at),
    do: Enum.max([DateTime.add(due_at, 0, :microsecond), DateTime.utc_now()], DateTime)

  defp cancel_jobs(args) do
    worker = Oban.Worker.to_string(FireTimer)

    {:ok, cancelled} =
      Oban.cancel_all_jobs(
        from job in Oban.Job,
          where: job.worker == ^worker and fragment("? @> ?", job.args, ^args)
      )

    cancelled
  end
end
