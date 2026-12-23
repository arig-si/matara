defmodule Matara.Extensions.Timers do
  @moduledoc "The timers Extensions create. Each one is an Oban job."

  @behaviour Matara.Extensions.RequestHandler

  import Ecto.Query

  alias Matara.Extensions.Timer
  alias Matara.Extensions.Workers.FireTimer
  alias Matara.Ids

  @invalid_params -32_602
  @unknown_timer -32_013

  def handlers, do: %{"timer/create" => __MODULE__, "timer/cancel" => __MODULE__}

  @impl true
  def handle_request(identifier, "timer/create", params) do
    case Timer.new(params) do
      {:ok, timer} -> {:ok, %{"timerId" => create(identifier, timer)}}
      :error -> invalid_params()
    end
  end

  def handle_request(identifier, "timer/cancel", %{"timerId" => timer_id})
      when is_binary(timer_id) do
    case cancel(%{identifier: identifier, timer_id: timer_id}) do
      0 -> {:error, @unknown_timer, "Unknown timer"}
      _cancelled -> {:ok, %{}}
    end
  end

  def handle_request(_identifier, "timer/cancel", _params), do: invalid_params()

  def cancel_all(identifier), do: cancel(%{identifier: identifier})

  defp create(identifier, %Timer{} = timer) do
    timer_id = to_string(Ids.new_timer_id())

    %{identifier: identifier, timer_id: timer_id, at: timer.at, payload: timer.payload}
    |> FireTimer.new(scheduled_at: not_past(timer.due_at))
    |> Oban.insert!()

    timer_id
  end

  defp not_past(due_at),
    do: Enum.max([DateTime.add(due_at, 0, :microsecond), DateTime.utc_now()], DateTime)

  defp cancel(args) do
    worker = Oban.Worker.to_string(FireTimer)

    {:ok, cancelled} =
      Oban.cancel_all_jobs(
        from job in Oban.Job,
          where: job.worker == ^worker and fragment("? @> ?", job.args, ^args)
      )

    cancelled
  end

  defp invalid_params, do: {:error, @invalid_params, "Invalid params"}
end
