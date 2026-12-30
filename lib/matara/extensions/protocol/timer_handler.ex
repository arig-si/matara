defmodule Matara.Extensions.Protocol.TimerHandler do
  @moduledoc false
  @behaviour Matara.Extensions.RequestHandler

  alias Matara.Extensions.Timers

  @invalid_params {:error, -32_602, "Invalid params"}

  def handlers, do: %{"timer/create" => __MODULE__, "timer/cancel" => __MODULE__}

  @impl true
  def handle_request(identifier, "timer/create", params),
    do: reply(Timers.create(identifier, params))

  def handle_request(identifier, "timer/cancel", %{"timerId" => timer_id})
      when is_binary(timer_id), do: reply(Timers.cancel(identifier, timer_id))

  def handle_request(_identifier, _method, _params), do: @invalid_params

  defp reply({:ok, timer_id}), do: {:ok, %{"timerId" => timer_id}}
  defp reply(:ok), do: {:ok, %{}}
  defp reply({:error, :invalid_timer}), do: @invalid_params
  defp reply({:error, :unknown_timer}), do: {:error, -32_013, "Unknown timer"}
  defp reply({:error, :unregistered}), do: {:error, -32_603, "Internal error"}
end
