defmodule MataraWeb.ExtensionAPI.TimerHandler do
  @moduledoc false
  @behaviour MataraWeb.ExtensionAPI.RequestHandler

  alias Matara.Extensions
  alias MataraWeb.ExtensionAPI.Errors

  @impl true
  def methods, do: ~w(timer/create timer/cancel)

  @impl true
  def handle_request(identifier, "timer/create", params),
    do: reply(Extensions.create_timer(identifier, params))

  def handle_request(identifier, "timer/cancel", %{"timerId" => timer_id})
      when is_binary(timer_id), do: reply(Extensions.cancel_timer(identifier, timer_id))

  def handle_request(_identifier, _method, _params), do: Errors.invalid_params()

  defp reply({:ok, timer_id}), do: {:ok, %{"timerId" => timer_id}}
  defp reply(:ok), do: {:ok, %{}}
  defp reply({:error, :invalid_timer}), do: Errors.invalid_params()
  defp reply({:error, reason}), do: Errors.reply(reason)
end
