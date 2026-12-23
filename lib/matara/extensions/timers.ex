defmodule Matara.Extensions.Timers do
  @moduledoc "The timers Extensions create. Each one is an Oban job."

  @behaviour Matara.Extensions.RequestHandler

  import Ecto.Query

  alias Matara.Extensions.Extension
  alias Matara.Extensions.Timer
  alias Matara.Extensions.Workers.FireTimer
  alias Matara.Ids
  alias Matara.Repo

  @invalid_params -32_602
  @internal_error -32_603
  @unknown_timer -32_013

  def handlers, do: %{"timer/create" => __MODULE__, "timer/cancel" => __MODULE__}

  @impl true
  def handle_request(identifier, "timer/create", params) do
    received_at = DateTime.utc_now()

    case Timer.new(params) do
      {:ok, timer} -> create(identifier, timer, received_at)
      :error -> invalid_params()
    end
  end

  def handle_request(identifier, "timer/cancel", %{"timerId" => timer_id})
      when is_binary(timer_id) do
    with {:ok, _timer_id} <- Ids.parse_timer_id(timer_id),
         cancelled when cancelled > 0 <- cancel(identifier, timer_id) do
      {:ok, %{}}
    else
      _unknown -> {:error, @unknown_timer, "Unknown timer"}
    end
  end

  def handle_request(_identifier, "timer/cancel", _params), do: invalid_params()

  def cancel(identifier, timer_id), do: cancel_jobs(%{identifier: identifier, timer_id: timer_id})

  def cancel_all(identifier), do: cancel_jobs(%{identifier: identifier})

  defp create(identifier, %Timer{} = timer, received_at) do
    fn ->
      if registered_since_before?(identifier, received_at),
        do: {:ok, schedule(identifier, timer)},
        else: {:error, :not_registered}
    end
    |> Repo.transact()
    |> case do
      {:ok, timer_id} -> {:ok, %{"timerId" => timer_id}}
      {:error, :not_registered} -> {:error, @internal_error, "Internal error"}
    end
  end

  defp registered_since_before?(identifier, time) do
    Repo.exists?(
      from extension in Extension,
        where: extension.identifier == ^identifier and extension.registered_at <= ^time,
        lock: "FOR SHARE"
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

  defp invalid_params, do: {:error, @invalid_params, "Invalid params"}
end
